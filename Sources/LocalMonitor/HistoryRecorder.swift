import Foundation
import Combine
import SystemCore

// The system sampler: one timer on the system queue for every system read the app takes. It
// records the System, Memory and battery power charts (`RecordedHistory`, in memory only) while
// Record in Background is on or the panel is open, drives the panel's reads while the panel
// shows System or Memory, feeds the menu bar styles that sample, and gives the tab strip its
// CPU and memory on the other tabs. With none of these to do it stops.

/// What the recorder does now; sent from the main actor on every change (`MonitorModel`,
/// `SamplingPolicy.recorderPlan`).
struct RecorderPlan: Equatable, Sendable {
    /// Seconds between reads; nil stops the recorder.
    var interval: TimeInterval?
    /// What a read the recorder takes on its own reads.
    var parts: SystemReadParts = .background
    /// Reads go into the history (Record in Background on, or the panel open); otherwise they
    /// only feed the menu bar.
    var records = true
    /// A recorded read also reads the battery's power (a Mac with a battery).
    var battery = false
    /// The panel shows System or Memory: each tick goes to the main actor, which reads what
    /// the tab shows (`SystemReadParts.all`, the process list, the Wi-Fi link).
    var panelSampling = false
    /// The panel is open: the recorder's own reads go to the main actor too (the tab strip).
    var panelOpen = false
    /// Nothing on screen can be seen (display asleep, screen locked, another login session in
    /// front) while the Mac is awake: the recorder goes on and the menu bar gets nothing.
    var away = false
    var lowPower = false

    static let stopped = RecorderPlan(interval: nil)
}

/// Where a read stands in the recorder's cadence; decides what the menu bar does with it.
enum RecorderRead: Equatable, Sendable {
    /// The first read of a session (after launch, sleep, a locked screen, nothing to read): it
    /// has no deltas. The menu bar takes it at once.
    case first
    /// An early read (`SamplingPolicy.earlyReadDelays`): taken at once while the menu bar
    /// warms up (`MenuBarFeed`).
    case early
    /// A regular tick: the menu bar takes one in `SamplingPolicy.menuBarTickDivisor`.
    case tick
    /// Anything else (the panel's opening read, ⌘R, a read for parts the previous one left
    /// out): counted, never delivered on its own.
    case extra
}

/// One read the recorder took: the snapshot, the history as of it (nil: not recorded), and
/// whether it started a baseline over (its deltas come with the next read).
struct RecorderReadResult {
    let snapshot: SystemSnapshot
    let history: RecordedHistory?
    let reset: Bool
}

/// The recorder itself. Everything but the lock-protected history and counters lives on
/// `queue` (the system queue, shared with the panel's reads so reads never overlap).
final class SystemRecorder: @unchecked Sendable {
    let queue: DispatchQueue
    private let read: (SystemReadParts) -> SystemSnapshot
    private let resetBaselines: (SystemReadParts) -> Void
    private let readBattery: () -> Double?

    // Queue only.
    private var plan = RecorderPlan.stopped
    private var timer: DispatchSourceTimer?
    private var earlyReads: [DispatchWorkItem] = []
    /// The next read starts a session: it resets every baseline first, and the history gets
    /// gap markers for the time nothing was measured.
    private var needsSession = true
    private var session = 0
    /// What the previous read of the session read: a part it left out has a stale baseline.
    private var lastParts: SystemReadParts = []
    /// Whether the previous read went into the history; the next recorded one starts after a gap.
    private var lastRecorded = false
    private var feed: MenuBarFeed?
    private var deliver: (@Sendable ([MenuBarReading], Int) -> Void)?
    private var panelTick: (@Sendable () -> Void)?
    private var panelSample: (@Sendable (SystemSnapshot) -> Void)?
    /// When the timer last fired (system uptime), to keep its phase when the panel closes.
    private var lastTick: TimeInterval?

    // Any thread, under `lock`.
    private let lock = NSLock()
    private var history: RecordedHistory
    private var lastRead: TimeInterval?
    private var latest: SystemSnapshot?
    private var hiddenReads = 0
    private var hiddenParts: SystemReadParts = []
    private var panelReads = 0
    private var menuReads = 0
    private var menuReadNanoseconds: UInt64 = 0

    /// `read`, `resetBaselines` and `readBattery` are called on `queue` only.
    init(queue: DispatchQueue, history: RecordedHistory = RecordedHistory(),
         read: @escaping (SystemReadParts) -> SystemSnapshot, resetBaselines: @escaping (SystemReadParts) -> Void,
         readBattery: @escaping () -> Double? = { nil }) {
        self.queue = queue
        self.history = history
        self.read = read
        self.resetBaselines = resetBaselines
        self.readBattery = readBattery
    }

    // MARK: Reading from any thread

    private func locked<T>(_ value: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return value()
    }

    /// The recorded history now (a copy; cheap until either side changes it).
    func currentHistory() -> RecordedHistory { locked { history } }

    /// When the latest read of the running session returned (system uptime); nil while the
    /// recorder is stopped: its next read starts a session, which measures no delta.
    var lastReadUptime: TimeInterval? { locked { lastRead } }

    /// The latest read of the running session; nil while the recorder is stopped.
    var latestSnapshot: SystemSnapshot? { locked { latest } }

    /// Reads the recorder took on its own (not for the panel), and the parts of the latest.
    var hiddenReadCount: Int { locked { hiddenReads } }
    var lastHiddenParts: SystemReadParts { locked { hiddenParts } }

    /// Reads taken for the panel through the recorder.
    var panelReadCount: Int { locked { panelReads } }

    /// Reads that fed the menu bar, and the mean time of one on the queue in milliseconds
    /// (nil before the first): the bench's `menu_reads` and `menu_read_ms`.
    var menuReadCount: Int { locked { menuReads } }
    var meanMenuReadMilliseconds: Double? {
        locked { menuReads == 0 ? nil : Double(menuReadNanoseconds) / Double(menuReads) / 1_000_000 }
    }

    // MARK: Control from the main actor

    func apply(_ next: RecorderPlan) {
        // At once, so a read asked for right after a stop does not wait for one before it.
        if next.interval == nil { forgetSession() }
        queue.async { [self] in
            let previous = plan
            plan = next
            guard let interval = next.interval else {
                stopTimer()
                needsSession = true
                forgetSession()
                return
            }
            if previous.away, !next.away { resumeFeed() }
            if timer == nil || needsSession {
                startSession(interval: interval)
            } else if !next.panelSampling, !next.parts.isSubset(of: lastParts) {
                // More to read than the previous read took (the panel opened with the recorder
                // off, another menu bar style): read it now; its deltas come with early reads.
                hiddenRead(.extra)
                schedule(interval)
            } else if previous.interval != interval || next.panelSampling && !previous.panelSampling {
                // A new cadence, or the panel opened (its own read is taken now): the next
                // tick comes one interval from now.
                schedule(interval)
            } else if previous.panelSampling != next.panelSampling {
                // The panel closed: the series goes on at the same phase, with the wider leeway.
                schedule(interval, keepingPhase: true)
            }
        }
    }

    private func forgetSession() {
        lock.lock()
        latest = nil
        lastRead = nil
        lock.unlock()
    }

    /// Called on the queue at each tick while the panel samples (it then reads on its own).
    func setPanelTick(_ tick: @escaping @Sendable () -> Void) {
        queue.async { [self] in panelTick = tick }
    }

    /// Called on the queue with each read the recorder takes on its own while the panel is open.
    func setPanelSample(_ sample: @escaping @Sendable (SystemSnapshot) -> Void) {
        queue.async { [self] in panelSample = sample }
    }

    /// The menu bar styles to feed, left to right (empty: none), and where their readings go.
    /// New styles get the latest read at once.
    func setMenuBarFeed(metrics: [MenuBarMetric], generation: Int,
                        deliver: @escaping @Sendable ([MenuBarReading], Int) -> Void) {
        queue.async { [self] in
            feed = metrics.isEmpty ? nil : MenuBarFeed(metrics: metrics, generation: generation)
            self.deliver = deliver
            feedLatest()
        }
    }

    /// The screen can be seen again: the menu bar takes the latest read at once instead of
    /// showing the value from before until its next tick.
    private func resumeFeed() {
        feed?.resume()
        feedLatest()
    }

    /// Hands the latest read to a feed that has delivered nothing yet.
    private func feedLatest() {
        guard let latest = latestSnapshot, var current = feed else { return }
        if let readings = current.consume(latest, read: .extra, divisor: 1) { deliver?(readings, current.generation) }
        feed = current
    }

    // MARK: Reads on the queue

    /// The panel's read, on the queue (from `MonitorModel.refreshSystem`): everything the tab
    /// shows, recorded like any other sample. Nil, and nothing read, when the panel no longer
    /// samples (a read queued just before it closed or the recorder stopped).
    func readForPanel(_ kind: RecorderRead) -> RecorderReadResult? {
        dispatchPrecondition(condition: .onQueue(queue))
        guard plan.interval != nil, plan.panelSampling else { return nil }
        return record(parts: .all, kind: kind, hidden: false)
    }

    private func hiddenRead(_ kind: RecorderRead) {
        guard plan.interval != nil, !plan.panelSampling else { return }
        // A tick right after another read (the panel's, just before it closed) would measure
        // nothing over that sliver; the next tick reads.
        if kind == .tick, let last = lastReadUptime,
           ProcessInfo.processInfo.systemUptime - last < SamplingPolicy.minimumDeltaWindow { return }
        _ = record(parts: plan.parts, kind: kind, hidden: true)
    }

    private func record(parts: SystemReadParts, kind: RecorderRead, hidden: Bool) -> RecorderReadResult {
        let started = DispatchTime.now().uptimeNanoseconds
        let starts = needsSession
        if starts {
            needsSession = false
            session += 1
        }
        // A part the previous read left out has a baseline as old as its last read.
        let stale = starts ? SystemReadParts.all : parts.subtracting(lastParts)
        if !stale.isEmpty { resetBaselines(stale) }
        lastParts = parts
        let snapshot = read(parts)
        let watts = plan.records && plan.battery ? readBattery() : nil
        let elapsed = DispatchTime.now().uptimeNanoseconds - started
        let returnedAt = ProcessInfo.processInfo.systemUptime
        let records = plan.records
        lock.lock()
        if records {
            history.append(RecordedPoint(snapshot, batteryPower: watts), startsSession: starts || !lastRecorded,
                           interval: plan.interval ?? 2)
        }
        lastRead = returnedAt
        latest = snapshot
        if hidden {
            hiddenReads += 1
            hiddenParts = parts
        } else {
            panelReads += 1
        }
        let feeds = feed != nil && !plan.away
        if feeds {
            menuReads += 1
            menuReadNanoseconds += elapsed
        }
        let copy: RecordedHistory? = records && !hidden ? history : nil
        lock.unlock()
        lastRecorded = records
        if feeds, var current = feed {
            let divisor = SamplingPolicy.menuBarTickDivisor(recorderInterval: plan.interval ?? 2, lowPower: plan.lowPower)
            if let readings = current.consume(snapshot, read: starts ? .first : kind, divisor: divisor) {
                deliver?(readings, current.generation)
            }
            feed = current
        }
        let reset = !stale.intersection(.deltas).isEmpty
        if hidden {
            // The panel takes its own early reads (`MonitorModel`); without it the recorder does.
            if reset { scheduleEarlyReads() }
            if plan.panelOpen { panelSample?(snapshot) }
        }
        return RecorderReadResult(snapshot: snapshot, history: copy, reset: reset)
    }

    private func startSession(interval: TimeInterval) {
        cancelEarlyReads()
        // With the panel sampling, its own first read starts the session.
        if !plan.panelSampling { hiddenRead(.first) }
        schedule(interval)
    }

    private func scheduleEarlyReads() {
        cancelEarlyReads()
        let current = session
        earlyReads = SamplingPolicy.earlyReadDelays(interval: plan.interval).map { delay in
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.session == current else { return }
                self.hiddenRead(.early)
            }
            queue.asyncAfter(deadline: .now() + delay, execute: work)
            return work
        }
    }

    private func cancelEarlyReads() {
        earlyReads.forEach { $0.cancel() }
        earlyReads = []
    }

    /// The one timer: created once, rescheduled when the cadence or its owner changes.
    private func schedule(_ interval: TimeInterval, keepingPhase: Bool = false) {
        let leeway = SamplingPolicy.recorderLeeway(interval: interval, panelSampling: plan.panelSampling)
        let source = timer ?? DispatchSource.makeTimerSource(queue: queue)
        var first = interval
        if keepingPhase, let lastTick {
            first = min(interval, max(0, lastTick + interval - ProcessInfo.processInfo.systemUptime))
        }
        source.schedule(deadline: .now() + first, repeating: interval, leeway: .milliseconds(Int(leeway * 1000)))
        if timer == nil {
            source.setEventHandler { [weak self] in self?.tick() }
            source.resume()
            timer = source
        }
    }

    private func stopTimer() {
        timer?.cancel()
        timer = nil
        cancelEarlyReads()
    }

    private func tick() {
        guard plan.interval != nil else { return }
        lastTick = ProcessInfo.processInfo.systemUptime
        if plan.panelSampling {
            panelTick?()
        } else {
            hiddenRead(.tick)
        }
    }
}

/// The menu bar's share of the recorder's samples, decided on the recorder's queue: while it
/// warms up (new styles, a new session) the first and early reads at once, then one reading
/// per style every `divisor` ticks with the CPU, per-core and network values averaged over the
/// reads since the previous one (the menu bar redraws at about its old cadence, and its numbers
/// cover the whole time since the last one). Readings that would draw the same as the previous
/// ones are not delivered.
struct MenuBarFeed {
    /// The styles, left to right: one, or developer mode's composition.
    let metrics: [MenuBarMetric]
    let generation: Int
    private var builder = MenuBarReadingBuilder()
    private var delivered: [MenuBarReading]?
    /// Until the first regular tick an early read is delivered at once (a placeholder, the
    /// warm-up value, the settled value). Afterwards one (the panel's, after it opened) is
    /// only averaged in: its short window holds the app's own burst.
    private var warming = true
    private var ticks = 0
    private var cpu = Mean()
    private var download = Mean()
    private var upload = Mean()
    private var gpu = Mean()
    private var cores: [Int: Mean] = [:]

    struct Mean: Equatable {
        private(set) var sum = 0.0
        private(set) var count = 0

        mutating func add(_ value: Double?) {
            guard let value, value.isFinite else { return }
            sum += value
            count += 1
        }

        var value: Double? { count > 0 ? sum / Double(count) : nil }
    }

    init(metrics: [MenuBarMetric], generation: Int) {
        self.metrics = metrics
        self.generation = generation
    }

    /// After a time in which it was given nothing: warms up again, and the next read is
    /// delivered even if it draws the same as the last one.
    mutating func resume() {
        delivered = nil
        warming = true
        clearMeans()
    }

    private mutating func clearMeans() {
        cpu = Mean()
        download = Mean()
        upload = Mean()
        gpu = Mean()
        cores = [:]
        ticks = 0
    }

    /// The readings to deliver for this read, one per style, or nil.
    mutating func consume(_ snapshot: SystemSnapshot, read: RecorderRead, divisor: Int) -> [MenuBarReading]? {
        cpu.add(snapshot.cpu?.usagePercent)
        download.add(snapshot.network?.downloadBytesPerSecond)
        upload.add(snapshot.network?.uploadBytesPerSecond)
        gpu.add(snapshot.gpu?.utilizationPercent)
        for core in snapshot.cpu?.cores ?? [] {
            cores[core.index, default: Mean()].add(core.usagePercent)
        }
        let due: Bool
        switch read {
        case .first:
            warming = true
            due = true
        case .early: due = warming
        case .tick:
            warming = false
            ticks += 1
            due = ticks >= max(1, divisor) || delivered == nil
        case .extra: due = delivered == nil
        }
        guard due else { return nil }
        let averaged = snapshot.cpu?.cores.map { list in
            list.map { CPUCoreStats(index: $0.index, kind: $0.kind, usagePercent: cores[$0.index]?.value) }
        }
        let values = MenuBarValues(cpu: cpu.value, memory: snapshot.memory?.usedPercent, cores: averaged,
                                   download: download.value, upload: upload.value, gpu: gpu.value)
        let readings = metrics.map { builder.reading(metric: $0, values) }
        clearMeans()
        guard readings != delivered else { return nil }
        delivered = readings
        return readings
    }
}

/// "Record in Background": on unless the user turned it off. Only an explicit choice is
/// written to UserDefaults (key `RecordInBackground`); `--recorder on|off` applies to one run
/// and is never persisted.
@MainActor
final class RecorderSettings: ObservableObject {
    static let defaultsKey = "RecordInBackground"

    @Published private(set) var enabled: Bool
    private let defaults: UserDefaults
    private let persists: Bool

    init(defaults: UserDefaults = .standard, override: Bool? = nil) {
        self.defaults = defaults
        persists = override == nil
        enabled = override ?? (defaults.object(forKey: Self.defaultsKey) as? Bool ?? true)
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != self.enabled else { return }
        self.enabled = enabled
        if persists { defaults.set(enabled, forKey: Self.defaultsKey) }
    }
}
