import Foundation
import Combine
import SystemCore

// The background recorder: one timer on the system queue that keeps the System and Memory
// charts going while the panel is closed, in memory only (`RecordedHistory`). While the panel
// shows System or Memory the same timer drives the panel's reads, and the menu bar styles that
// sample take its samples instead of reading on their own.

/// What the recorder does now; sent from the main actor on every change (`MonitorModel`).
struct RecorderPlan: Equatable, Sendable {
    /// Seconds between reads (`SamplingPolicy.recorderInterval`); nil stops the recorder.
    var interval: TimeInterval?
    /// The panel shows System or Memory: each tick goes to the main actor, which reads what
    /// the tab shows (`SystemReadParts.all`, the process list, the Wi-Fi link) as before.
    var panelSampling = false
    var lowPower = false

    static let stopped = RecorderPlan(interval: nil)
}

/// Where a read stands in the recorder's cadence; decides what the menu bar does with it.
enum RecorderRead: Equatable, Sendable {
    /// The first read of a session (after launch, sleep, a locked screen, the recorder off):
    /// it has no deltas. The menu bar takes it at once.
    case first
    /// An early read of a session (`SamplingPolicy.earlyReadDelays`): taken at once too.
    case early
    /// A regular tick: the menu bar takes one in `SamplingPolicy.menuBarTickDivisor`.
    case tick
    /// Anything else (the panel's opening read, ⌘R): counted, never delivered on its own.
    case extra
}

/// The recorder itself. Everything but the lock-protected history and counters lives on
/// `queue` (the system queue, shared with the panel's reads so reads never overlap).
final class SystemRecorder: @unchecked Sendable {
    let queue: DispatchQueue
    private let read: (SystemReadParts) -> SystemSnapshot
    private let resetBaselines: () -> Void

    // Queue only.
    private var plan = RecorderPlan.stopped
    private var timer: DispatchSourceTimer?
    private var earlyReads: [DispatchWorkItem] = []
    /// The next recorded read starts a session: it resets the baselines first, and the
    /// history gets gap markers for the time nothing was measured.
    private var needsSession = true
    private var session = 0
    private var feed: MenuBarFeed?
    private var deliver: (@Sendable (MenuBarReading, Int) -> Void)?
    private var panelTick: (@Sendable () -> Void)?
    /// When the timer last fired (system uptime), to keep its phase when the panel closes.
    private var lastTick: TimeInterval?

    // Any thread, under `lock`.
    private let lock = NSLock()
    private var history: RecordedHistory
    private var lastRead: TimeInterval?
    private var hiddenReads = 0
    private var panelReads = 0

    /// `read` and `resetBaselines` are called on `queue` only.
    init(queue: DispatchQueue, history: RecordedHistory = RecordedHistory(),
         read: @escaping (SystemReadParts) -> SystemSnapshot, resetBaselines: @escaping () -> Void) {
        self.queue = queue
        self.history = history
        self.read = read
        self.resetBaselines = resetBaselines
    }

    // MARK: Reading from any thread

    /// The recorded history now (a copy; cheap until either side changes it).
    func currentHistory() -> RecordedHistory {
        lock.lock()
        defer { lock.unlock() }
        return history
    }

    /// When the latest recorded read returned (system uptime); nil before the first.
    var lastReadUptime: TimeInterval? {
        lock.lock()
        defer { lock.unlock() }
        return lastRead
    }

    /// Reads the recorder took on its own while the panel did not sample.
    var hiddenReadCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return hiddenReads
    }

    /// Reads taken for the panel through the recorder.
    var panelReadCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return panelReads
    }

    // MARK: Control from the main actor

    func apply(_ next: RecorderPlan) {
        queue.async { [self] in
            let previous = plan
            plan = next
            guard let interval = next.interval else {
                stopTimer()
                needsSession = true
                return
            }
            if timer == nil || needsSession {
                startSession(interval: interval)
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

    /// Called on the queue at each tick while the panel samples (it then reads on its own).
    func setPanelTick(_ tick: @escaping @Sendable () -> Void) {
        queue.async { [self] in panelTick = tick }
    }

    /// The menu bar style to feed (nil: none) and where its readings go.
    func setMenuBarFeed(metric: MenuBarMetric?, generation: Int, deliver: @escaping @Sendable (MenuBarReading, Int) -> Void) {
        queue.async { [self] in
            feed = metric.map { MenuBarFeed(metric: $0, generation: generation) }
            self.deliver = deliver
        }
    }

    /// Takes over a history recorded elsewhere (the panel's own reads while the recorder was
    /// off), before the recorder starts again.
    func adopt(_ recorded: RecordedHistory) {
        queue.async { [self] in
            lock.lock()
            history = recorded
            lock.unlock()
            needsSession = true
        }
    }

    /// Stops the recorder and returns everything it recorded (turning it off).
    func stopAndTakeHistory() -> RecordedHistory {
        queue.sync {
            plan = .stopped
            stopTimer()
            needsSession = true
            return currentHistory()
        }
    }

    // MARK: Reads on the queue

    /// The panel's read, on the queue (from `MonitorModel.refreshSystem`): everything the tab
    /// shows, recorded like any other sample. Nil history when the recorder is stopped (a
    /// read that was queued just before it stopped is not recorded).
    func readForPanel(_ kind: RecorderRead) -> (snapshot: SystemSnapshot, history: RecordedHistory?) {
        dispatchPrecondition(condition: .onQueue(queue))
        guard plan.interval != nil else { return (read(.all), nil) }
        let result = record(parts: .all, kind: kind, hidden: false)
        return (result.snapshot, result.history)
    }

    private func hiddenRead(_ kind: RecorderRead) {
        guard plan.interval != nil, !plan.panelSampling else { return }
        // A tick right after another read (the panel's, just before it closed) would measure
        // nothing over that sliver; the next tick reads.
        if kind == .tick, let last = lastReadUptime,
           ProcessInfo.processInfo.systemUptime - last < SamplingPolicy.minimumDeltaWindow { return }
        _ = record(parts: SamplingPolicy.recorderParts(panelSampling: false), kind: kind, hidden: true)
    }

    private func record(parts: SystemReadParts, kind: RecorderRead, hidden: Bool)
        -> (snapshot: SystemSnapshot, history: RecordedHistory?) {
        let starts = needsSession
        if starts {
            resetBaselines()
            needsSession = false
            session += 1
        }
        let snapshot = read(parts)
        let returnedAt = ProcessInfo.processInfo.systemUptime
        let point = RecordedPoint(snapshot)
        lock.lock()
        history.append(point, startsSession: starts, interval: plan.interval ?? 2, padsPause: true)
        lastRead = returnedAt
        if hidden { hiddenReads += 1 } else { panelReads += 1 }
        let copy: RecordedHistory? = hidden ? nil : history
        lock.unlock()
        if var current = feed {
            let divisor = SamplingPolicy.menuBarTickDivisor(recorderInterval: plan.interval ?? 2, lowPower: plan.lowPower)
            if let reading = current.consume(snapshot, read: starts ? .first : kind, divisor: divisor) {
                deliver?(reading, current.generation)
            }
            feed = current
        }
        // The panel takes its own early reads (`MonitorModel`); without it the recorder does.
        if starts && hidden { scheduleEarlyReads() }
        return (snapshot, copy)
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

/// The menu bar's share of the recorder's samples, decided on the recorder's queue: the first
/// and early reads of a session at once, then one reading every `divisor` ticks with the CPU,
/// per-core and network values averaged over those ticks (the menu bar redraws at about its
/// old cadence, and its number covers the whole time since the last one). A reading that would
/// draw the same as the previous one is not delivered.
struct MenuBarFeed {
    let metric: MenuBarMetric
    let generation: Int
    private var builder = MenuBarReadingBuilder()
    private var delivered: MenuBarReading?
    private var ticks = 0
    private var cpu = Mean()
    private var download = Mean()
    private var upload = Mean()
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

    init(metric: MenuBarMetric, generation: Int) {
        self.metric = metric
        self.generation = generation
    }

    /// The reading to deliver for this read, or nil.
    mutating func consume(_ snapshot: SystemSnapshot, read: RecorderRead, divisor: Int) -> MenuBarReading? {
        cpu.add(snapshot.cpu?.usagePercent)
        download.add(snapshot.network?.downloadBytesPerSecond)
        upload.add(snapshot.network?.uploadBytesPerSecond)
        for core in snapshot.cpu?.cores ?? [] {
            cores[core.index, default: Mean()].add(core.usagePercent)
        }
        let due: Bool
        switch read {
        case .first, .early: due = true
        case .tick:
            ticks += 1
            due = ticks >= max(1, divisor) || delivered == nil
        case .extra: due = delivered == nil
        }
        guard due else { return nil }
        let reading = build(latest: snapshot)
        cpu = Mean()
        download = Mean()
        upload = Mean()
        cores = [:]
        ticks = 0
        guard reading != delivered else { return nil }
        delivered = reading
        return reading
    }

    private mutating func build(latest snapshot: SystemSnapshot) -> MenuBarReading {
        switch metric.reader {
        case .load:
            let load = SystemLoadSample(timestamp: snapshot.timestamp, cpuUsagePercent: cpu.value,
                                        memoryUsedBytes: snapshot.memory?.usedBytes, memoryTotalBytes: snapshot.memory?.totalBytes)
            return builder.reading(metric: metric, load: load)
        case .cores:
            let averaged = snapshot.cpu?.cores.map { list in
                list.map { CPUCoreStats(index: $0.index, kind: $0.kind, usagePercent: cores[$0.index]?.value) }
            }
            let sample = PerCoreLoadSample(timestamp: snapshot.timestamp, usagePercent: cpu.value, cores: averaged,
                                           performanceCoreCount: snapshot.cpu?.performanceCoreCount,
                                           efficiencyCoreCount: snapshot.cpu?.efficiencyCoreCount)
            return builder.reading(metric: metric, cores: sample)
        case .network:
            let rates = InterfaceRateSample(timestamp: snapshot.timestamp, downloadBytesPerSecond: download.value,
                                            uploadBytesPerSecond: upload.value, intervalSeconds: nil,
                                            interfaces: snapshot.network?.interfaces)
            return builder.reading(metric: metric, rates: rates)
        case .none:
            return MenuBarReading()
        }
    }
}

/// "Record in background": on unless the user turned it off. Only an explicit choice is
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
