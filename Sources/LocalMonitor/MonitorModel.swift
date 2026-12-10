import Foundation
import Combine
import SystemCore
import BatteryCore
import DeviceCore

/// The contained non-Sendable reader is touched only by its owning serial queue.
private final class SerialSystemReader: @unchecked Sendable {
    /// Replaces the system reader in tests; called on the sampling queue.
    private let injected: (() -> SystemSnapshot)?
    /// Created by the first use, on the sampling queue. `SystemReader.init` asks Metal for the
    /// default device, which is too slow for the main thread at launch and is never needed by
    /// a user who does not open the System tab.
    private lazy var system = SystemReader()

    init(read: (() -> SystemSnapshot)?) { injected = read }

    func read() -> SystemSnapshot {
        if let injected { return injected() }
        return system.read()
    }

    func resetBaselines() {
        if injected == nil { system.resetBaselines() }
    }
}

/// Panel lifecycle: which tab is shown and the timers that feed it. Each timer runs only while
/// the panel is visible on its tab and the Mac is awake (intervals in `SamplingPolicy`): system
/// sampling on the System tab, a battery refresh on the Battery tab and a silent device re-read
/// on the Devices tab. A single serial queue owns the system reader and its baselines.
///
/// The model itself publishes only page-level state (`page`, `lowPower`). The data each tab
/// displays lives in its own observable store (`systemStore`, `deviceStore`, and the separate
/// `BatteryModel`), so a new sample re-evaluates the views of that tab only; see
/// `MonitorStores.swift`.
@MainActor
final class MonitorModel: ObservableObject {
    @Published var page: MonitorPage = .system
    /// Low Power Mode as of the last (re)configuration. Page-level state: it changes every
    /// tab's interval and footer caption, and it changes rarely.
    @Published private(set) var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    /// System tab data and history. Written only by this model.
    let systemStore: SystemStore
    /// Devices tab data. Written only by this model.
    let deviceStore: DeviceStore
    /// At most one device read runs at a time, shown or silent.
    private(set) var isReadingDevices = false
    /// Refreshed by the battery timer; set by AppDelegate. Nil in previews, so they never read.
    weak var battery: BatteryModel?
    private let queue = DispatchQueue(label: "local.monitor.system", qos: .utility)
    private let reader: SerialSystemReader
    private let deviceReader = DeviceReader()
    private var timer: Timer?
    /// The current sampling interval; nil while the System tab is not sampled.
    private var systemInterval: TimeInterval?
    /// One-shot timers of the current sampling session: its early reads.
    private var earlyTimers: [Timer] = []
    /// A requested read that is waiting for `SamplingPolicy.minimumDeltaWindow` to pass.
    private var spacingTimer: Timer?
    /// When the latest read of the current session returned (system uptime, taken on the
    /// sampling queue). Nil from a baseline reset until the session's first read is back:
    /// that read has nothing to keep a distance from.
    private var lastReadAt: TimeInterval?
    private var batteryTimer: Timer?
    private var deviceTimer: Timer?
    private var panelVisible = false
    private var sleeping = false
    /// At most one system read runs at a time.
    private var inFlight = false
    /// A refresh was requested while a read was in flight; issue it as soon as that read returns.
    private var refreshPending = false
    private var generation = 0
    private(set) var systemReadCount = 0
    private(set) var deviceReadCount = 0

    /// `initialSystem` and `initialDevices` seed preview renders without starting any reads.
    /// `systemRead` replaces the system reader in tests; it is called on the sampling queue.
    init(initialDevices: DeviceSnapshot? = nil, initialSystem: SystemSnapshot? = nil,
         systemRead: (() -> SystemSnapshot)? = nil) {
        reader = SerialSystemReader(read: systemRead)
        systemStore = SystemStore(initialSnapshot: initialSystem)
        deviceStore = DeviceStore(initialSnapshot: initialDevices)
    }

    // Read-only views of the stores for code that is not a SwiftUI view (harness, bench,
    // tests). They are not published here: views observe the stores directly.
    var system: SystemSnapshot? { systemStore.snapshot }
    var devices: DeviceSnapshot? { deviceStore.snapshot }
    var isSampling: Bool { systemStore.isSampling }
    var showsDeviceProgress: Bool { deviceStore.showsProgress }

    func updateVisibility(_ visible: Bool, sleeping: Bool = false) {
        panelVisible = visible
        self.sleeping = sleeping
        configureSampling()
        if visible && !sleeping && page == .devices { readDevices(showProgress: false) }
    }

    func pageChanged() {
        configureSampling()
        if panelVisible && page == .devices { readDevices(showProgress: false) }
    }

    var isBatteryTimerRunning: Bool { batteryTimer != nil }
    var isDeviceTimerRunning: Bool { deviceTimer != nil }

    private func configureSampling() {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        // Assigning an unchanged value would still re-evaluate the panel chrome.
        if lowPower != self.lowPower { self.lowPower = lowPower }
        configureSystemSampling()
        configureBatteryTimer()
        configureDeviceTimer()
    }

    private func configureSystemSampling() {
        timer?.invalidate()
        timer = nil
        cancelOneShotReads()
        generation += 1
        lastReadAt = nil
        let interval = SamplingPolicy.systemInterval(panelVisible: panelVisible, page: page,
            isSleeping: sleeping, lowPower: lowPower)
        systemInterval = interval
        systemStore.setSampling(interval != nil)
        guard let interval else {
            refreshPending = false
            return
        }
        // Enqueued before the next read. A read already in flight finishes first on the same
        // serial queue; its result carries the old generation and is discarded. The first
        // snapshot after the reset has no CPU usage or network rates of its own; the store
        // shows the previous ones until the first early read arrives. The early reads are
        // scheduled when that first snapshot is back (`scheduleEarlyReads`), not here.
        queue.async { [reader] in reader.resetBaselines() }
        refreshSystem()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.timerTick() }
        }
        timer.tolerance = SamplingPolicy.tolerance(interval: interval)
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func cancelOneShotReads() {
        earlyTimers.forEach { $0.invalidate() }
        earlyTimers = []
        spacingTimer?.invalidate()
        spacingTimer = nil
    }

    /// A one-shot timer on the main run loop whose action runs only in the sampling session
    /// that scheduled it.
    private func oneShotRead(after delay: TimeInterval, _ action: @escaping @MainActor (MonitorModel) -> Void) -> Timer {
        let sessionGeneration = generation
        let timer = Timer(timeInterval: max(0, delay), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == sessionGeneration else { return }
                action(self)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    /// The early reads of a session (`SamplingPolicy.earlyReadDelays`), counted from the moment
    /// its first read returned on the sampling queue. Counting from the start of sampling
    /// instead would let a slow first read (the very first one also creates the reader, and a
    /// busy Mac can starve the utility queue) run back to back with the warm-up read, whose CPU
    /// percentage and network rates would then be measured over a few milliseconds.
    private func scheduleEarlyReads(firstReadAt: TimeInterval) {
        let now = ProcessInfo.processInfo.systemUptime
        earlyTimers = SamplingPolicy.earlyReadDelays(interval: systemInterval).map { delay in
            oneShotRead(after: firstReadAt + delay - now) { $0.timerTick() }
        }
    }

    /// The timer only asks for a refresh; `BatteryModel` reads on its own queue.
    private func configureBatteryTimer() {
        batteryTimer?.invalidate()
        batteryTimer = nil
        let hasBattery = battery.map { $0.snapshot.availability != .absent } ?? false
        guard let interval = SamplingPolicy.batteryInterval(panelVisible: panelVisible, page: page, isSleeping: sleeping,
            lowPower: lowPower, hasBattery: hasBattery) else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.battery?.refresh() }
        }
        timer.tolerance = SamplingPolicy.tolerance(interval: interval)
        RunLoop.main.add(timer, forMode: .common)
        batteryTimer = timer
    }

    /// Re-armed after every device read, so the next silent read starts a full interval after
    /// the previous one finished and stops once a read reports a cleanup failure.
    private func configureDeviceTimer() {
        deviceTimer?.invalidate()
        deviceTimer = nil
        guard let interval = SamplingPolicy.deviceInterval(panelVisible: panelVisible, page: page, isSleeping: sleeping,
            lowPower: lowPower, lastIssue: devices?.issue) else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.readDevices(showProgress: false) }
        }
        timer.tolerance = SamplingPolicy.tolerance(interval: interval)
        RunLoop.main.add(timer, forMode: .common)
        deviceTimer = timer
    }

    /// Regular ticks and early reads skip while a read is still running instead of queueing a
    /// back-to-back read.
    private func timerTick() {
        guard !inFlight else { return }
        refreshSystem()
    }

    /// Manual refresh, sampling (re)start and every timer. Two rules hold for all of them:
    /// reads never overlap, and a read is never taken sooner than
    /// `SamplingPolicy.minimumDeltaWindow` after the previous one of the same session, because
    /// its CPU usage and network rates are measured over exactly that gap.
    ///
    /// If a read is in flight, the request is remembered and issued when that read returns, so
    /// a restart always produces a prompt sample of the new generation. A request that comes
    /// too soon after a read is issued when the window has passed; further requests in the
    /// meantime are folded into that one read.
    func refreshSystem() {
        guard panelVisible, page == .system, !sleeping else { return }
        guard !inFlight else {
            refreshPending = true
            return
        }
        let sinceLastRead = lastReadAt.map { ProcessInfo.processInfo.systemUptime - $0 }
        let wait = SamplingPolicy.delayBeforeRead(sinceLastRead: sinceLastRead)
        guard wait <= 0 else {
            if spacingTimer == nil {
                spacingTimer = oneShotRead(after: wait) { model in
                    model.spacingTimer = nil
                    model.refreshSystem()
                }
            }
            return
        }
        refreshPending = false
        // This read also serves a request that was still waiting for the window.
        spacingTimer?.invalidate()
        spacingTimer = nil
        inFlight = true
        let requestGeneration = generation
        queue.async { [reader, weak self] in
            let sample = reader.read()
            let returnedAt = ProcessInfo.processInfo.systemUptime
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.inFlight = false
                self.systemReadCount += 1
                if self.generation == requestGeneration, self.isSampling {
                    let isFirstOfSession = self.lastReadAt == nil
                    self.lastReadAt = returnedAt
                    self.systemStore.publish(sample)
                    if isFirstOfSession { self.scheduleEarlyReads(firstReadAt: returnedAt) }
                }
                if self.refreshPending {
                    self.refreshPending = false
                    self.refreshSystem()
                }
            }
        }
    }

    /// Manual Refresh: always shows progress.
    func refreshDevices() { readDevices(showProgress: true) }

    /// Never overlaps reads. A shown request during a silent read makes that read show progress
    /// instead of starting another. The very first read (no snapshot yet) always shows progress.
    private func readDevices(showProgress requested: Bool) {
        guard panelVisible, page == .devices, !sleeping else { return }
        let showProgress = requested || devices == nil
        guard !isReadingDevices else {
            if showProgress { deviceStore.setShowsProgress(true) }
            return
        }
        isReadingDevices = true
        deviceStore.setShowsProgress(showProgress)
        deviceReadCount += 1
        Task { [weak self, deviceReader] in
            let result = await deviceReader.read(timeout: 5)
            guard let self else { return }
            self.isReadingDevices = false
            self.deviceStore.publish(result)
            self.configureDeviceTimer()
        }
    }

    func stop() { updateVisibility(false) }
}
