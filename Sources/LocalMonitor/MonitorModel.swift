import Foundation
import Combine
import SystemCore
import BatteryCore
import DeviceCore

/// The contained non-Sendable reader is touched only by its owning serial queue.
private final class SerialSystemReader: @unchecked Sendable {
    /// Replace the system reader in tests; called on the sampling queue. `injectedParts` also
    /// sees which parts were asked for (`SystemReadParts`).
    private let injected: (() -> SystemSnapshot)?
    private let injectedParts: ((SystemReadParts) -> SystemSnapshot)?
    /// Created by the first use, on the sampling queue (its first read does the one-time
    /// lookups), and never by a user who neither opens the System or Memory tab nor records.
    private lazy var system = SystemReader()

    init(read: (() -> SystemSnapshot)?, readParts: ((SystemReadParts) -> SystemSnapshot)? = nil) {
        injected = read
        injectedParts = readParts
    }

    func read(parts: SystemReadParts = .all) -> SystemSnapshot {
        if let injectedParts { return injectedParts(parts) }
        if let injected { return injected() }
        return system.read(parts: parts)
    }

    func resetBaselines() {
        if injected == nil && injectedParts == nil { system.resetBaselines() }
    }
}

/// The light load reader of the tab strip, on the system queue (idle while it is used: it
/// reads only while neither System nor Memory is sampled).
private final class SerialLightLoadReader: @unchecked Sendable {
    private let injected: (() -> SystemLoadSample)?
    private lazy var reader = SystemLoadReader()
    private let lock = NSLock()
    private var liveSession = -1

    init(read: (() -> SystemLoadSample)?) { injected = read }

    /// The strip session whose reads may still run; -1 once the strip stops. A read queued
    /// just before the panel closed is skipped instead of reading after the close.
    func setLiveSession(_ session: Int) {
        lock.lock()
        liveSession = session
        lock.unlock()
    }

    func isLive(_ session: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return liveSession == session
    }

    func read(resetting: Bool) -> SystemLoadSample {
        if let injected { return injected() }
        if resetting { reader.resetBaseline() }
        return reader.read()
    }
}

/// Where device reads come from: `DeviceMonitor` in the app, a fake in the checks.
protocol DeviceSource: AnyObject, Sendable {
    var isRunning: Bool { get }
    func start(onChange: @escaping @MainActor @Sendable () -> Void)
    func stop()
    func read(timeout: TimeInterval, staleFallback: Bool) async -> DeviceSnapshot
}

extension DeviceMonitor: DeviceSource {}

/// Panel lifecycle: which tab is shown and the reads that feed it. Every read runs only while
/// the panel is really visible and its content shows it (`demand`, the visible tab's or the
/// custom layout's; `SamplingPolicy`; `updateVisibility` gets `sleeping: true` whenever
/// `PanelSuspension` says nothing can be seen). For the standard tabs:
/// - System and Memory: the system reader every 2 s on its serial queue, and the process list
///   on the same ticks (every other one on Memory, every third on System), swept right after
///   the system read and published with it in one main-thread turn.
/// - Power: a battery refresh every 5 s, which also feeds the battery power history.
/// - Devices: one `DeviceMonitor` subscription, read on every attach or detach, on ⌘R and on
///   a slow timer for the battery values; the peripherals (`PeripheralSampler`: USB, displays,
///   audio, controllers, the opt-in Bluetooth list) on their event sources, ⌘R and the
///   accessory timer.
/// - Part B (`ExtrasSampler`): host facts once, the first time the panel shows (header chip);
///   the Wi-Fi link and the temperatures on the System tab's ticks every 10 s (Network meta,
///   machine tiles); accessory batteries when the Devices tab appears and every 30 s while it
///   stays. Whole-Mac power needs no read of its own: it comes with each battery snapshot.
///
/// The model itself publishes only page-level state (`page`, `lowPower`). The data each tab
/// displays lives in its own observable store, so a new sample re-evaluates the views of that
/// tab only; see `MonitorStores.swift`.
@MainActor
final class MonitorModel: ObservableObject {
    @Published var page: MonitorPage = .system
    /// What the panel's visible content needs read. nil: the visible tab decides (the standard
    /// panel, `SamplingDemand.page`). A custom layout (developer mode) sets it to what the blocks
    /// on its visible tab need.
    @Published var demandOverride: SamplingDemand? {
        didSet { if demandOverride != oldValue { configureSampling(pageChange: true) } }
    }
    /// The demand in force: the override, or the visible tab's.
    var demand: SamplingDemand { demandOverride ?? .page(page) }
    /// Low Power Mode as of the last (re)configuration. Page-level state: it changes every
    /// tab's interval, and it changes rarely.
    @Published private(set) var lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    let systemStore: SystemStore
    let processStore: ProcessStore
    let deviceStore: DeviceStore
    let powerStore: PowerStore
    let extrasStore: ExtrasStore
    let tabValues: TabValuesStore
    /// Host, Wi-Fi, temperature and accessory reads.
    let extras: ExtrasSampler
    /// USB devices, displays, audio devices, controllers and the Bluetooth list (Devices tab).
    let peripheralStore = PeripheralStore()
    /// Hide device names; show all Bluetooth devices. A preview reads them and never writes.
    private(set) lazy var deviceSettings: DeviceViewSettings = DeviceViewSettings(persists: !isPreview)
    /// The peripheral reads. The real readers only where the real device monitor runs, so
    /// checks and previews read nothing unless they call `usePeripheralSources`.
    private(set) lazy var peripherals: PeripheralSampler = makePeripheralSampler(
        sources: devicesSource is DeviceMonitor && !isPreview ? .live() : .none)
    /// Rows of the Devices tab outside the iPhone section, for the tab strip; updated when
    /// accessories or peripherals are published.
    private var peripheralRowCount: Int?
    /// At most one device read runs at a time, shown or silent.
    private(set) var isReadingDevices = false
    /// Refreshed by the Power tab's timer only; set by AppDelegate and by the previews, whose
    /// model is never visible and so never reads.
    weak var battery: BatteryModel? {
        didSet {
            batteryObserver = battery?.$snapshot.sink { [weak self] snapshot in
                MainActor.assumeIsolated { self?.batteryPublished(snapshot) }
            }
        }
    }
    private var batteryObserver: AnyCancellable?
    private let queue = DispatchQueue(label: "local.monitor.system", qos: .utility)
    private let reader: SerialSystemReader
    private let processes: ProcessSampler
    private let devicesSource: DeviceSource?
    private var timer: Timer?
    /// The current sampling interval; nil while neither System nor Memory is sampled.
    private var systemInterval: TimeInterval?
    /// Regular ticks of the current session, for the process reads that ride on them.
    private var tickCount = 0
    /// One-shot timers of the current sampling session: its early reads.
    private var earlyTimers: [Timer] = []
    /// A requested read that is waiting for `SamplingPolicy.minimumDeltaWindow` to pass.
    private var spacingTimer: Timer?
    /// When the latest read of the current session returned (system uptime, taken on the
    /// sampling queue). Nil from a baseline reset until the session's first read is back.
    private var lastReadAt: TimeInterval?
    private var batteryTimer: Timer?
    /// The tab strip's light load read on the Power tab of a Mac without a battery, where no
    /// battery timer runs for it to ride on.
    private var stripTimer: Timer?
    private let lightReader: SerialLightLoadReader
    /// The latest light read of this session; nil while the system is sampled or the panel is hidden.
    private var lightLoad: LightLoad?
    private var lightSession = 0
    private var lightActive = false
    private(set) var lightReadCount = 0
    /// A device count was read in this panel session: the strip keeps it on the other tabs
    /// until the panel closes.
    private var devicesReadThisSession = false
    private var deviceTimer: Timer?
    private var accessoryTimer: Timer?
    private var deviceRetry: Timer?
    private var deviceReadTask: Task<Void, Never>?
    private var devicesMonitored = false
    private var deviceGeneration = 0
    private var panelVisible = false
    private var sleeping = false
    /// At most one system read runs at a time.
    private var inFlight = false
    /// A refresh was requested while a read was in flight; issue it as soon as that read returns.
    private var refreshPending = false
    private var generation = 0
    private(set) var systemReadCount = 0
    private(set) var deviceReadCount = 0
    /// System sampling sessions started (each resets the reader's baselines and starts the
    /// history's next segment after a gap); a switch between System and Memory starts none.
    private(set) var systemSessionCount = 0
    /// A preview's model is never visible: its tab values show whatever it was seeded with.
    private let isPreview: Bool
    /// The background recorder (`HistoryRecorder.swift`): one timer on `queue` that records
    /// while `recorderEnabled` and nothing suspends it, and drives the System and Memory tabs'
    /// reads while one of them is visible. Created by its first use.
    private(set) lazy var recorder: SystemRecorder = makeRecorder()
    private(set) var recorderEnabled = false
    /// The Mac, its display or the screen is asleep or locked (`PanelSuspension`): the recorder
    /// pauses. Set by `AppDelegate`; `sleeping` covers the same while the panel is shown.
    private var recorderSuspended = false
    /// The user's choice, for the ⋯ menu (`AppDelegate` sets it and applies it).
    weak var recorderSettings: RecorderSettings?

    /// `initial…` values seed preview renders without starting any reads. `systemRead`,
    /// `processRead`, `devices` and `extraSources` replace the readers in tests; the first two
    /// are called on their sampling queues. Without `devices` the model uses a
    /// `DeviceMonitor`, created only when `usesDeviceMonitor` is true (never in previews).
    init(initialDevices: DeviceSnapshot? = nil, initialSystem: SystemSnapshot? = nil,
         initialHistory: SystemHistory? = nil, initialProcesses: ProcessSnapshot? = nil,
         initialPowerHistory: MetricHistory? = nil, extras: ExtraReadings = .none,
         systemRead: (() -> SystemSnapshot)? = nil, processRead: (() -> ProcessSnapshot)? = nil,
         devices: DeviceSource? = nil, extraSources: ExtraSources? = nil, usesDeviceMonitor: Bool = true,
         previewSampling: Bool? = nil, lightRead: (() -> SystemLoadSample)? = nil,
         initialRecorded: RecordedHistory? = nil, systemReadParts: ((SystemReadParts) -> SystemSnapshot)? = nil) {
        reader = SerialSystemReader(read: systemRead, readParts: systemReadParts)
        lightReader = SerialLightLoadReader(read: lightRead)
        systemStore = SystemStore(initialSnapshot: initialSystem, initialHistory: initialHistory, initialRecorded: initialRecorded)
        processStore = ProcessStore(initialSnapshot: initialProcesses)
        deviceStore = DeviceStore(initialSnapshot: initialDevices)
        powerStore = PowerStore(initialHistory: initialPowerHistory)
        extrasStore = ExtrasStore(readings: extras)
        self.extras = ExtrasSampler(store: extrasStore, sources: extraSources ?? .live())
        tabValues = TabValuesStore()
        processes = ProcessSampler(store: processStore, read: processRead)
        devicesSource = devices ?? (usesDeviceMonitor ? DeviceMonitor() : nil)
        // `previewSampling` marks a preview: its header shows that state ("live · 2 s" for a
        // fixture) although the model never reads.
        isPreview = previewSampling != nil
        if let previewSampling { systemStore.setSampling(previewSampling) }
        // The app's own model offers its "Hide Device Names" in the ⋯ menu.
        if devicesSource is DeviceMonitor && !isPreview { DeviceViewSettings.forMenu = deviceSettings }
        updateTabValues()
    }

    // Read-only views of the stores for code that is not a SwiftUI view (harness, bench,
    // tests). They are not published here: views observe the stores directly.
    var system: SystemSnapshot? { systemStore.snapshot }
    var devices: DeviceSnapshot? { deviceStore.snapshot }
    var isSampling: Bool { systemStore.isSampling }
    var showsDeviceProgress: Bool { deviceStore.showsProgress }
    var isSamplingProcesses: Bool { processes.isActive }
    var processReadCount: Int { processes.readCount }
    var isBatteryTimerRunning: Bool { batteryTimer != nil }
    /// The slow device refresh; it runs exactly while the subscription is held.
    var isDeviceTimerRunning: Bool { deviceTimer != nil }
    /// The accessory battery refresh; it runs exactly while the Devices tab is visible.
    var isAccessoryTimerRunning: Bool { accessoryTimer != nil }
    /// The peripheral event sources; held exactly while the Devices tab is visible.
    var isWatchingPeripherals: Bool { peripherals.isWatching }
    var peripheralReadCount: Int { peripherals.readCount }
    /// The device subscription or the peripheral event sources are held (Devices tab visible).
    var isMonitoringDevices: Bool { devicesMonitored || peripherals.isWatching }
    /// The interval of the reads on the visible tab, for the header's "live · 2 s".
    var liveInterval: TimeInterval? {
        systemInterval ?? (batteryTimer?.timeInterval) ?? (deviceTimer?.timeInterval)
    }

    func updateVisibility(_ visible: Bool, sleeping: Bool = false) {
        panelVisible = visible
        self.sleeping = sleeping
        if !visible || sleeping { devicesReadThisSession = false }
        // The header chip is on every tab: the host facts are read the first time it shows.
        if visible && !sleeping { extras.readHostOnce() }
        configureSampling()
    }

    func pageChanged() {
        configureSampling(pageChange: true)
    }

    /// Selects a tab (strip, ⌘1…⌘4, the System tab's memory line).
    func select(_ page: MonitorPage) {
        guard page != self.page else { return }
        self.page = page
        pageChanged()
    }

    private func configureSampling(pageChange: Bool = false) {
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        // Assigning an unchanged value would still re-evaluate the panel chrome.
        if lowPower != self.lowPower { self.lowPower = lowPower }
        configureSystemSampling(pageChange: pageChange)
        configureBatteryTimer()
        configureDevices()
        configureAccessories()
        configurePeripherals()
        configureLightLoad()
        configureTemperatureReset()
        // A tab that stopped being sampled drops its value from the strip.
        updateTabValues()
    }

    // MARK: System and processes

    /// Starts, stops or keeps the system sampling session. A switch between System and Memory
    /// keeps it: both tabs read the same reader at the same interval, so the timer, the
    /// baselines and the history segment carry on, and only the process cadence follows the
    /// tab (every tick on Memory, every third on System). Restarting there would reset the
    /// baselines, add a gap and a sample without rates to every trace, and take the early
    /// reads again, on every ⌘1 / ⌘2.
    private func configureSystemSampling(pageChange: Bool = false) {
        if recorderEnabled { return configureRecordedSampling(pageChange: pageChange) }
        let next = SamplingPolicy.systemInterval(panelVisible: panelVisible, demand: demand,
                                                 isSleeping: sleeping, lowPower: lowPower)
        if pageChange, let next, next == systemInterval, timer != nil {
            if demand.processes != nil {
                if !processes.isActive { processes.read() }
            } else {
                processes.stop()
            }
            readSystemExtrasIfDue(opening: true)
            return
        }
        timer?.invalidate()
        timer = nil
        cancelOneShotReads()
        generation += 1
        lastReadAt = nil
        tickCount = 0
        let interval = next
        systemInterval = interval
        systemStore.setSampling(interval != nil)
        guard let interval else {
            refreshPending = false
            processes.stop()
            return
        }
        systemSessionCount += 1
        // Enqueued before the next read. A read already in flight finishes first on the same
        // serial queue; its result carries the old generation and is discarded. The early
        // reads are scheduled when the session's first snapshot is back (`scheduleEarlyReads`).
        queue.async { [reader] in reader.resetBaselines() }
        refreshSystem()
        if demand.processes != nil {
            // The session's first process read: memory now, CPU from the settled early read on.
            processes.read()
        } else {
            processes.stop()
        }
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
    /// its first read returned on the sampling queue. The settled one also reads the process
    /// list, whose first read of the session was its baseline.
    ///
    /// `systemReads` false: the session's first snapshot already had its deltas (the recorder
    /// kept its baselines), so only the process list's settled read is taken.
    private func scheduleEarlyReads(firstReadAt: TimeInterval, systemReads: Bool = true) {
        let now = ProcessInfo.processInfo.systemUptime
        let delays = SamplingPolicy.earlyReadDelays(interval: systemInterval)
            .filter { systemReads || $0 == SamplingPolicy.settledReadDelay }
        earlyTimers = delays.map { delay in
            let settled = delay == SamplingPolicy.settledReadDelay
            return oneShotRead(after: firstReadAt + delay - now) { model in
                let withProcesses = settled && model.demand.processes != nil
                guard systemReads else {
                    if withProcesses { model.processes.read() }
                    return
                }
                let joined = model.inFlight ? JoinedReads() : model.refreshSystem(withProcesses: withProcesses, kind: .early)
                if withProcesses && !joined.contains(.processes) { model.processes.read() }
            }
        }
    }

    /// Regular ticks skip the system read while one is still running instead of queueing a
    /// back-to-back read. Every other tick (Memory) or every third (System) also reads
    /// processes, joined to the system read so both are published in one main-thread turn.
    ///
    /// The Wi-Fi link and temperature read that falls due on a tick (every 10 s on the System
    /// tab) is joined the same way.
    private func timerTick() {
        tickCount += 1
        let withProcesses = SamplingPolicy.readsProcesses(onTick: tickCount, processes: demand.processes,
                                                          interval: systemInterval ?? 2)
        let link = systemExtrasDue(opening: false)
        let joined = inFlight ? JoinedReads() : refreshSystem(withProcesses: withProcesses, link: link, kind: .tick)
        if withProcesses && !joined.contains(.processes) { processes.read() }
        if let wifi = link, !joined.contains(.link) { readLink(wifi: wifi) }
    }

    /// The Wi-Fi link and the temperatures, while the content shows them (the System tab:
    /// `SamplingPolicy.readsSystemExtras`). The Wi-Fi link only when the interface the Network
    /// section names is Wi-Fi in the latest snapshot.
    private func readSystemExtrasIfDue(opening: Bool) {
        if let wifi = systemExtrasDue(opening: opening) { readLink(wifi: wifi) }
    }

    /// Nil when no link read is due now; otherwise whether it includes the Wi-Fi link. When
    /// Wi-Fi has become the interface the Network section names since the last read (turned
    /// on, or another interface went quiet), the read is due as soon as on opening the tab.
    private func systemExtrasDue(opening: Bool) -> Bool? {
        guard panelVisible, !sleeping, systemInterval != nil else { return nil }
        let primary = systemStore.snapshot?.network.flatMap(SystemPageModel.primaryInterface)
        let wifi = demand.link && SamplingPolicy.readsWiFi(primaryInterface: primary?.kind)
        let since = extras.lastLinkReadAt.map { ProcessInfo.processInfo.systemUptime - $0 }
        let opening = opening || (wifi && !extras.lastLinkHadWiFi)
        guard SamplingPolicy.readsSystemExtras(demand: demand, sinceLastRead: since, lowPower: lowPower, opening: opening) else {
            return nil
        }
        return wifi
    }

    private func readLink(wifi: Bool) {
        extras.readLink(wifi: wifi, temperatures: demand.sensors) { [weak self] in self?.wantsLink ?? false }
    }

    /// Whether a link result that is back now is still shown.
    private var wantsLink: Bool { (demand.link || demand.sensors) && systemInterval != nil }

    /// The sensor connection is let go a while after the temperatures stop being sampled.
    private func configureTemperatureReset() {
        if demand.sensors && systemInterval != nil {
            extras.cancelTemperatureReset()
        } else {
            extras.scheduleTemperatureReset()
        }
    }

    /// Manual refresh, sampling (re)start and every timer. Two rules hold for all of them:
    /// reads never overlap, and a read is never taken sooner than
    /// `SamplingPolicy.minimumDeltaWindow` after the previous one of the same session, because
    /// its CPU usage and network rates are measured over exactly that gap.
    ///
    /// `withProcesses` also sweeps the process list on the sampling queue right after the system
    /// read, and `link` (whether with the Wi-Fi link) reads the link and temperatures there, and
    /// all results are published in the same main-thread turn, so the panel updates once.
    /// Returns which of those were joined; for one that was not (no read now, or that read
    /// still running), the caller reads it on its own if it wants it.
    ///
    /// With the recorder on, the read goes through it (`SystemRecorder.readForPanel`): it is
    /// recorded there, `kind` places it in the recorder's cadence, and the spacing counts
    /// from the recorder's latest read.
    @discardableResult
    func refreshSystem(withProcesses: Bool = false, link: Bool? = nil, kind: RecorderRead = .extra) -> JoinedReads {
        guard panelVisible, demand.system, !sleeping else { return [] }
        guard !inFlight else {
            refreshPending = true
            return []
        }
        let recording: SystemRecorder? = recorderEnabled ? recorder : nil
        let previousRead: TimeInterval? = recording == nil ? lastReadAt : recording?.lastReadUptime
        let sinceLastRead = previousRead.map { ProcessInfo.processInfo.systemUptime - $0 }
        let wait = SamplingPolicy.delayBeforeRead(sinceLastRead: sinceLastRead)
        guard wait <= 0 else {
            if spacingTimer == nil {
                spacingTimer = oneShotRead(after: wait) { model in
                    model.spacingTimer = nil
                    model.refreshSystem()
                }
            }
            return []
        }
        refreshPending = false
        // This read also serves a request that was still waiting for the window.
        spacingTimer?.invalidate()
        spacingTimer = nil
        inFlight = true
        let requestGeneration = generation
        let join = withProcesses ? processes.beginJoinedRead() : nil
        let linkJoin = link.flatMap { extras.beginJoinedLink(wifi: $0, temperatures: demand.sensors) }
        queue.async { [reader, weak self] in
            let sample: SystemSnapshot
            let recorded: RecordedHistory?
            if let recording {
                let result = recording.readForPanel(kind)
                sample = result.snapshot
                recorded = result.history
            } else {
                sample = reader.read()
                recorded = nil
            }
            let returnedAt = ProcessInfo.processInfo.systemUptime
            let swept = join?.run()
            let linked = linkJoin?.run()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.inFlight = false
                self.systemReadCount += 1
                // Published in this same turn as the system snapshot below: one panel update.
                if let join {
                    self.processes.finishJoinedRead(join, result: swept)
                }
                if let linkJoin, let linked {
                    self.extras.finishJoinedLink(linkJoin, result: linked, isWanted: self.wantsLink)
                }
                // A read the recorder did not record (it stopped meanwhile) is not shown either.
                if self.generation == requestGeneration, self.isSampling, recording == nil || recorded != nil {
                    let isFirstOfSession = self.lastReadAt == nil
                    self.lastReadAt = returnedAt
                    if let recorded {
                        self.systemStore.publish(sample, recorded: recorded)
                    } else {
                        self.systemStore.publish(sample)
                    }
                    self.updateTabValues()
                    if isFirstOfSession {
                        self.scheduleEarlyReads(firstReadAt: returnedAt,
                                                systemReads: recording == nil || sample.cpu?.usagePercent == nil)
                        // After the first snapshot: it says whether the Network section shows Wi-Fi.
                        self.readSystemExtrasIfDue(opening: true)
                    }
                }
                if self.refreshPending {
                    self.refreshPending = false
                    self.refreshSystem()
                }
            }
        }
        var joined: JoinedReads = []
        if join != nil { joined.insert(.processes) }
        if linkJoin != nil { joined.insert(.link) }
        return joined
    }

    /// The reads `refreshSystem` took together with the system read.
    struct JoinedReads: OptionSet {
        let rawValue: Int
        static let processes = JoinedReads(rawValue: 1 << 0)
        static let link = JoinedReads(rawValue: 1 << 1)
    }

    /// ⌘R: re-reads what the visible content shows.
    func refreshVisiblePage() {
        let demand = demand
        if demand.system {
            let withProcesses = demand.processes != nil && systemInterval != nil
            let joined = refreshSystem(withProcesses: withProcesses)
            if withProcesses && !joined.contains(.processes) { processes.read() }
        }
        if demand.power { battery?.refresh() }
        if demand.devices { refreshDevices() }
        if demand.accessories && accessoryTimer != nil { readAccessories() }
        if demand.peripherals { peripherals.read() }
    }

    // MARK: Battery

    /// The timer only asks for a refresh; `BatteryModel` reads on its own queue and the
    /// snapshot it publishes is recorded in the power history (`batteryPublished`).
    private func configureBatteryTimer() {
        let hasBattery = battery.map { $0.snapshot.availability != .absent } ?? false
        let interval = SamplingPolicy.batteryInterval(panelVisible: panelVisible, demand: demand, isSleeping: sleeping,
                                                      lowPower: lowPower, hasBattery: hasBattery)
        if let batteryTimer, batteryTimer.timeInterval == interval { return }
        batteryTimer?.invalidate()
        batteryTimer = nil
        guard let interval else { return }
        powerStore.beginSession()
        battery?.refresh()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.battery?.refresh()
                self?.readLightLoad()
            }
        }
        timer.tolerance = SamplingPolicy.tolerance(interval: interval)
        RunLoop.main.add(timer, forMode: .common)
        batteryTimer = timer
    }

    /// Also maps the battery read's whole-Mac power telemetry into the Power tab's flow: it
    /// comes with every battery read, so it costs no read of its own.
    private func batteryPublished(_ snapshot: BatterySnapshot) {
        if let batteryTimer { powerStore.record(snapshot, minimumSpacing: batteryTimer.timeInterval / 2) }
        let power = SystemPowerReading.make(snapshot.systemPower, now: snapshot.timestamp)
        extrasStore.update { $0.systemPower = power }
        updateTabValues(battery: snapshot)
    }

    // MARK: Accessories

    /// Accessory batteries while the Devices tab is visible: one read when it appears, then
    /// every `SamplingPolicy.accessoryInterval`. The same timer re-reads the peripherals.
    private func configureAccessories() {
        let interval = SamplingPolicy.accessoryInterval(panelVisible: panelVisible, demand: demand, isSleeping: sleeping,
                                                        lowPower: lowPower)
        if let accessoryTimer, accessoryTimer.timeInterval == interval { return }
        let appeared = accessoryTimer == nil
        accessoryTimer?.invalidate()
        accessoryTimer = nil
        guard let interval else { return }
        if appeared && demand.accessories { readAccessories() }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.demand.accessories { self.readAccessories() }
                if self.demand.peripherals { self.peripherals.read() }
                self.readLightLoad()
            }
        }
        timer.tolerance = SamplingPolicy.tolerance(interval: interval)
        RunLoop.main.add(timer, forMode: .common)
        accessoryTimer = timer
    }

    private func readAccessories() {
        extras.readAccessories(isWanted: { [weak self] in self?.accessoryTimer != nil && self?.demand.accessories == true },
                               published: { [weak self] in self?.peripheralsPublished() })
    }

    // MARK: Peripherals

    private func makePeripheralSampler(sources: PeripheralSources) -> PeripheralSampler {
        let sampler = PeripheralSampler(store: peripheralStore, settings: deviceSettings, sources: sources)
        sampler.onPublish = { [weak self] in self?.peripheralsPublished() }
        return sampler
    }

    /// Replaces the peripheral readers (checks); call before the Devices tab is shown.
    func usePeripheralSources(_ sources: PeripheralSources) {
        peripherals.setActive(false)
        peripherals = makePeripheralSampler(sources: sources)
        configureSampling()
    }

    /// The peripheral event sources and reads: exactly while the Devices tab is visible and
    /// the Mac is awake, like the device subscription.
    private func configurePeripherals() {
        peripherals.setActive(SamplingPolicy.watchesPeripherals(panelVisible: panelVisible, demand: demand, isSleeping: sleeping))
    }

    /// The Bluetooth switch on the Devices tab.
    func setShowsAllBluetooth(_ shows: Bool) {
        peripherals.setShowsAllBluetooth(shows)
    }

    /// Shows these peripheral readings without reading (previews), counted in the tab strip.
    func seedPeripherals(_ readings: PeripheralReadings) {
        peripheralStore.publish(readings)
        peripheralsPublished()
    }

    /// Accessories or peripherals were published: the tab strip counts their rows.
    private func peripheralsPublished() {
        peripheralRowCount = DevicesPageModel.peripheralRowCount(accessories: extrasStore.readings.accessories,
                                                                 peripherals: peripheralStore.readings)
        if devicesMonitored || peripherals.isWatching { devicesReadThisSession = true }
        updateTabValues()
    }

    // MARK: Devices

    /// Holds the device subscription exactly while the Devices tab is visible and the Mac is
    /// awake, with the slow battery refresh next to it.
    private func configureDevices() {
        let monitor = SamplingPolicy.monitorsDevices(panelVisible: panelVisible, demand: demand, isSleeping: sleeping)
        if monitor && !devicesMonitored, let source = devicesSource {
            devicesMonitored = true
            deviceGeneration += 1
            source.start { [weak self] in self?.readDevices(userInitiated: false, afterChange: true) }
            readDevices(userInitiated: false)
        } else if !monitor && devicesMonitored {
            devicesMonitored = false
            deviceGeneration += 1
            deviceReadTask?.cancel()
            deviceReadTask = nil
            isReadingDevices = false
            deviceStore.setShowsProgress(false)
            deviceRetry?.invalidate()
            deviceRetry = nil
            devicesSource?.stop()
        }
        configureDeviceTimer()
    }

    private func configureDeviceTimer() {
        let interval = devicesMonitored
            ? SamplingPolicy.deviceRefreshInterval(panelVisible: panelVisible, demand: demand, isSleeping: sleeping,
                                                   lowPower: lowPower, lastIssue: devices?.issue)
            : nil
        if let deviceTimer, deviceTimer.timeInterval == interval { return }
        deviceTimer?.invalidate()
        deviceTimer = nil
        guard let interval else { return }
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.readDevices(userInitiated: false) }
        }
        timer.tolerance = SamplingPolicy.tolerance(interval: interval)
        RunLoop.main.add(timer, forMode: .common)
        deviceTimer = timer
    }

    /// Manual refresh: revives a subscription that failed and reports the truthful result.
    func refreshDevices() { readDevices(userInitiated: true) }

    /// One read through the subscription. A newer request replaces an older one (its result is
    /// ignored); a result that arrives after the tab was hidden is ignored too.
    private func readDevices(userInitiated: Bool, afterChange: Bool = false) {
        guard devicesMonitored, let source = devicesSource else { return }
        if userInitiated {
            // A no-op while the subscription is healthy.
            source.start { [weak self] in self?.readDevices(userInitiated: false, afterChange: true) }
        }
        deviceRetry?.invalidate()
        deviceRetry = nil
        let showProgress = userInitiated || devices == nil
        deviceStore.setShowsProgress(showProgress)
        isReadingDevices = true
        deviceReadCount += 1
        deviceReadTask?.cancel()
        let session = deviceGeneration
        deviceReadTask = Task { @MainActor [weak self] in
            // Long enough for a device on Wi-Fi after the cabled ones (DeviceTransportPolicy).
            let result = await source.read(timeout: 8, staleFallback: !userInitiated)
            guard let self, !Task.isCancelled, session == self.deviceGeneration, self.devicesMonitored else { return }
            self.isReadingDevices = false
            // "Not running": the subscription was stopped under the read; nothing to show.
            if result.status == .unavailable, result.issue == nil, !source.isRunning {
                self.deviceStore.setShowsProgress(false)
                return
            }
            self.deviceStore.publish(result)
            self.devicesReadThisSession = true
            self.updateTabValues()
            self.configureDeviceTimer()
            if afterChange, SamplingPolicy.retriesDeviceRead(status: result.status, issue: result.issue) {
                self.deviceRetry = self.deviceRetryTimer()
            }
        }
    }

    private func deviceRetryTimer() -> Timer {
        let session = deviceGeneration
        let timer = Timer(timeInterval: SamplingPolicy.deviceRetryDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, session == self.deviceGeneration else { return }
                self.deviceRetry = nil
                self.readDevices(userInitiated: false)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    // MARK: Tab values

    private func updateTabValues(battery snapshot: BatterySnapshot? = nil) {
        tabValues.update(PanelChromeModel.tabValues(
            system: systemStore.snapshot, carried: systemStore.carried,
            battery: snapshot ?? battery?.snapshot, devices: deviceStore.snapshot, peripheralCount: peripheralRowCount,
            systemLive: isPreview || systemInterval != nil,
            devicesLive: isPreview || devicesMonitored || devicesReadThisSession,
            light: lightLoad))
    }

    /// The strip's CPU % and memory % on the Power and Devices tabs: a light load read when
    /// the tab appears, one a second later (a CPU percentage needs two reads), then on the
    /// ticks the tab already has (battery every 5 s, accessories every 30 s). Only a Power tab
    /// without a battery gets a timer of its own, at the battery cadence. The strip is the
    /// standard panel's: a custom layout (`demandOverride`) has no such read.
    private func configureLightLoad() {
        let active = demandOverride == nil && panelVisible && !sleeping && systemInterval == nil
            && (page == .power || page == .devices)
        let ownInterval = active && page == .power && batteryTimer == nil ? (lowPower ? 10.0 : 5.0) : nil
        if stripTimer?.timeInterval != ownInterval {
            stripTimer?.invalidate()
            stripTimer = nil
            if let ownInterval {
                let timer = Timer(timeInterval: ownInterval, repeats: true) { [weak self] _ in
                    Task { @MainActor [weak self] in self?.readLightLoad() }
                }
                timer.tolerance = SamplingPolicy.tolerance(interval: ownInterval)
                RunLoop.main.add(timer, forMode: .common)
                stripTimer = timer
            }
        }
        guard active != lightActive else { return }
        lightActive = active
        lightSession += 1
        lightReader.setLiveSession(active ? lightSession : -1)
        lightLoad = nil
        guard active else { return }
        readLightLoad(resetting: true)
        let session = lightSession
        let settle = Timer(timeInterval: SamplingPolicy.settledReadDelay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.lightSession == session else { return }
                self.readLightLoad()
            }
        }
        RunLoop.main.add(settle, forMode: .common)
    }

    private func readLightLoad(resetting: Bool = false) {
        guard lightActive else { return }
        let session = lightSession
        queue.async { [lightReader, weak self] in
            guard lightReader.isLive(session) else { return }
            let sample = lightReader.read(resetting: resetting)
            Task { @MainActor [weak self] in
                guard let self, self.lightActive, self.lightSession == session else { return }
                self.lightReadCount += 1
                self.lightLoad = LightLoad(cpuPercent: sample.cpuUsagePercent ?? self.lightLoad?.cpuPercent,
                                           memoryPercent: sample.memoryUsedPercent)
                self.updateTabValues()
            }
        }
    }

    func stop() { updateVisibility(false) }

    // MARK: Background recorder

    private func makeRecorder() -> SystemRecorder {
        let recorder = SystemRecorder(queue: queue, read: { [reader] in reader.read(parts: $0) },
                                      resetBaselines: { [reader] in reader.resetBaselines() })
        // While the panel samples, a tick is the panel's: the main actor reads what the tab shows.
        recorder.setPanelTick { [weak self] in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.recorderEnabled, self.systemInterval != nil else { return }
                    self.timerTick()
                }
            }
        }
        return recorder
    }

    /// Turns the background recorder on or off. On, it takes over the panel's System and
    /// Memory reads and the history recorded so far; off, everything is as without it: the
    /// panel reads only while it shows those tabs, on a timer of its own.
    func setRecording(_ enabled: Bool) {
        guard enabled != recorderEnabled else { return }
        // Whichever way, the panel's sampling session (if any) starts over in the other mode.
        timer?.invalidate()
        timer = nil
        cancelOneShotReads()
        generation += 1
        systemInterval = nil
        if enabled {
            recorder.adopt(systemStore.recorded)
        } else {
            systemStore.showRecorded(recorder.stopAndTakeHistory())
        }
        recorderEnabled = enabled
        configureSampling()
    }

    /// Sleep, display sleep, screen lock, fast user switching (`PanelSuspension`).
    func setRecorderSuspended(_ suspended: Bool) {
        guard suspended != recorderSuspended else { return }
        recorderSuspended = suspended
        if recorderEnabled { configureSampling() }
    }

    /// Stops the recorder for good (termination).
    func stopRecorder() {
        if recorderEnabled { recorder.apply(.stopped) }
    }

    /// The recorder's counterpart of `configureSystemSampling`. The recorder runs whatever the
    /// panel does; the panel's session starts when System or Memory becomes visible, without a
    /// baseline reset (the recorder's baselines carry on, so the first snapshot has its deltas)
    /// and with the recorded history on screen at once. A switch between System and Memory
    /// keeps the session, as without the recorder.
    private func configureRecordedSampling(pageChange: Bool) {
        let interval = SamplingPolicy.recorderInterval(enabled: true, isSuspended: recorderSuspended || sleeping,
                                                        lowPower: lowPower)
        let panel = interval == nil ? nil
            : SamplingPolicy.systemInterval(panelVisible: panelVisible, demand: demand, isSleeping: sleeping, lowPower: lowPower)
        if pageChange, let panel, panel == systemInterval {
            if demand.processes != nil {
                if !processes.isActive { processes.read() }
            } else {
                processes.stop()
            }
            readSystemExtrasIfDue(opening: true)
            return
        }
        let opens = panel != nil && panel != systemInterval
        if panel != systemInterval {
            cancelOneShotReads()
            generation += 1
            lastReadAt = nil
            tickCount = 0
            systemInterval = panel
            systemStore.setSampling(panel != nil)
            if panel == nil {
                refreshPending = false
                processes.stop()
            }
        }
        recorder.apply(RecorderPlan(interval: interval, panelSampling: panel != nil, lowPower: lowPower))
        guard opens else { return }
        systemStore.showRecorded(recorder.currentHistory())
        refreshSystem()
        if demand.processes != nil {
            processes.read()
        } else {
            processes.stop()
        }
    }
}
