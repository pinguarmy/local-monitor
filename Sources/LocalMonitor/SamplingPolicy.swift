import Foundation
import DeviceCore
import SystemCore

/// Every periodic read in the app, as pure rules. Panel reads run only while the panel is
/// really visible and its content needs them (`SamplingDemand`: the visible tab's, or the
/// blocks' of a custom layout); `PanelSuspension` says when nothing is visible, whatever the
/// popover thinks. The menu bar reads run only for a metric that needs them. Nil means no
/// timer. The rules that take a page are the standard panel's: `SamplingDemand.page(_:)`.
enum SamplingPolicy {
    /// The panel's system reads (through the recorder) feed the System and Memory tabs: every
    /// 2 s while one of them is visible, 5 s in Low Power Mode. Otherwise none.
    static func systemInterval(panelVisible: Bool, page: MonitorPage, isSleeping: Bool, lowPower: Bool) -> TimeInterval? {
        systemInterval(panelVisible: panelVisible, demand: .page(page), isSleeping: isSleeping, lowPower: lowPower)
    }

    static func systemInterval(panelVisible: Bool, demand: SamplingDemand, isSleeping: Bool, lowPower: Bool) -> TimeInterval? {
        guard panelVisible, demand.system, !isSleeping else { return nil }
        return lowPower ? 5 : 2
    }

    /// The spacing of the samples in the System and Memory charts right now (hover read-outs).
    static var systemSampleInterval: TimeInterval {
        systemInterval(panelVisible: true, page: .system, isSleeping: false,
                       lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled) ?? 2
    }

    /// The process list rides on the system timer instead of a timer of its own, so a tick
    /// that reads it costs one wake-up and one panel update (`MonitorModel` publishes both
    /// results together). A sweep costs 8-20 ms of CPU, so it is taken at most every
    /// `memoryProcessSpacing` while the Memory tab is visible (its table and map): every
    /// other 2 s tick (4 s), every tick at 5 s in Low Power Mode. On the System tab, whose
    /// two "Top" lines are all it feeds, every third tick. Nil: no process reads on this tab.
    static func processTickDivisor(page: MonitorPage, interval: TimeInterval = 2) -> Int? {
        processTickDivisor(SamplingDemand.page(page).processes, interval: interval)
    }

    static func processTickDivisor(_ processes: SamplingDemand.Processes?, interval: TimeInterval = 2) -> Int? {
        switch processes {
        case .list?:
            guard interval > 0 else { return 1 }
            return max(1, Int((memoryProcessSpacing / interval).rounded(.up)))
        case .tops?: return 3
        case nil: return nil
        }
    }

    /// The least time between two process sweeps on the Memory tab (SystemCore's guidance:
    /// every 3 s while the list is visible, about 0.25 % of one core; 2 s is about 0.4 %).
    static let memoryProcessSpacing: TimeInterval = 3

    /// Whether the tick with this number (1 for the first regular tick of a session) also reads
    /// the process list.
    static func readsProcesses(onTick tick: Int, page: MonitorPage, interval: TimeInterval = 2) -> Bool {
        readsProcesses(onTick: tick, processes: SamplingDemand.page(page).processes, interval: interval)
    }

    static func readsProcesses(onTick tick: Int, processes: SamplingDemand.Processes?, interval: TimeInterval = 2) -> Bool {
        guard let divisor = processTickDivisor(processes, interval: interval), tick > 0 else { return false }
        return tick % divisor == 0
    }

    /// The shortest window a CPU percentage or a network rate is measured over. A quarter of a
    /// second is long enough to mean something: the kernel counts CPU time in 10 ms ticks per
    /// core, so even a two-core Mac accumulates about 50 ticks in that window. Two reads a few
    /// milliseconds apart would give no percentage at all, or one quantized to a handful of
    /// ticks, and network rates over a few milliseconds are noise.
    static let minimumDeltaWindow: TimeInterval = 0.25

    /// When the second early read of a sampling session is taken, counted from the first read.
    static let settledReadDelay: TimeInterval = 1

    /// CPU usage and network rates need two samples. When sampling (re)starts after a baseline
    /// reset, extra reads are taken this long after the first read of the session; the regular
    /// interval continues unchanged.
    ///
    /// The first comes after `minimumDeltaWindow`, so real values appear quickly. Until it
    /// arrives the System tab keeps showing the previous session's values
    /// (`SnapshotContinuity`) and the menu bar its placeholder. But its window starts at
    /// launch, or at the click that opens the panel, so it mostly measures this app's own
    /// burst: on an M2 at 1 to 2 % load the menu bar showed 16 to 27 % from it. The second, at
    /// `settledReadDelay`, replaces that number with one measured over the 0.75 s after the
    /// burst. It also gives the process list its first CPU values (the first process read of a
    /// session is its baseline).
    ///
    /// Only delays shorter than the interval are returned; empty when there is no timer.
    static func earlyReadDelays(interval: TimeInterval?) -> [TimeInterval] {
        guard let interval else { return [] }
        return [minimumDeltaWindow, settledReadDelay].filter { $0 < interval }
    }

    /// The first early read: nil when there is no timer or the interval is already that short.
    static func warmUpDelay(interval: TimeInterval?) -> TimeInterval? {
        earlyReadDelays(interval: interval).first
    }

    /// How long a read requested now has to wait so that it is taken at least
    /// `minimumDeltaWindow` after the previous one. `elapsed` is the time since the previous
    /// read of the same baseline returned; nil when there is none (the first read after a
    /// baseline reset computes no deltas, so it never waits).
    static func delayBeforeRead(sinceLastRead elapsed: TimeInterval?) -> TimeInterval {
        guard let elapsed else { return 0 }
        return max(0, minimumDeltaWindow - max(0, elapsed))
    }

    // MARK: Part B readers

    /// The Wi-Fi link (Network meta) and the experimental temperatures (machine tiles) are
    /// read only while the System tab is sampled, riding on its ticks: every 10 s, 20 s in Low
    /// Power Mode. Each read costs about 10 ms of waiting on its queue (CoreWLAN, the HID
    /// event system) and under 2 ms of CPU; neither value moves faster than that.
    static func systemExtrasPeriod(lowPower: Bool) -> TimeInterval { lowPower ? 20 : 10 }

    /// A read when the System tab appears (panel opened, ⌘1) is taken unless the previous one
    /// is younger than this: the sensor reader's own floor is 5 s.
    static let systemExtrasMinimumSpacing: TimeInterval = 5

    /// Whether to read the Wi-Fi link and temperatures now. `sinceLastRead` is the time since
    /// the previous read (nil: never read); `opening` is true for the first snapshot of a
    /// sampling session and for a switch to the System tab. A tick a little early (timer
    /// tolerance) still counts as due.
    static func readsSystemExtras(page: MonitorPage, sinceLastRead: TimeInterval?, lowPower: Bool, opening: Bool) -> Bool {
        readsSystemExtras(demand: .page(page), sinceLastRead: sinceLastRead, lowPower: lowPower, opening: opening)
    }

    static func readsSystemExtras(demand: SamplingDemand, sinceLastRead: TimeInterval?, lowPower: Bool, opening: Bool) -> Bool {
        guard demand.link || demand.sensors else { return false }
        guard let elapsed = sinceLastRead else { return true }
        let needed = opening ? systemExtrasMinimumSpacing : systemExtrasPeriod(lowPower: lowPower) * 0.9
        return elapsed >= needed
    }

    /// The Wi-Fi link is shown only next to a Wi-Fi interface, so it is read only when the
    /// interface the Network section names is one.
    static func readsWiFi(primaryInterface kind: NetworkInterfaceKind?) -> Bool {
        kind == .wifi
    }

    /// After the temperature tiles were hidden this long, the sensor connection (about 1 MB)
    /// is dropped; showing them within that time reuses it (its first read costs 25-70 ms).
    static let temperatureResetDelay: TimeInterval = 120

    /// Bluetooth accessory batteries: read when the Devices tab appears, then every 30 s while
    /// it stays visible (60 s in Low Power Mode). About 1 ms per read.
    static func accessoryInterval(panelVisible: Bool, page: MonitorPage, isSleeping: Bool, lowPower: Bool) -> TimeInterval? {
        accessoryInterval(panelVisible: panelVisible, demand: .page(page), isSleeping: isSleeping, lowPower: lowPower)
    }

    /// The same timer re-reads the peripherals (`MonitorModel`), so either keeps it.
    static func accessoryInterval(panelVisible: Bool, demand: SamplingDemand, isSleeping: Bool, lowPower: Bool) -> TimeInterval? {
        guard panelVisible, demand.accessories || demand.peripherals, !isSleeping else { return nil }
        return lowPower ? 60 : 30
    }

    /// The activity readings (`ActivitySampler`): while the visible content shows one of them,
    /// every 2 s, 5 s in Low Power Mode. Input idle and the counts move by the second; a GPU
    /// share needs two reads at least 0.1 s apart, which two ticks are; the purgeable space is
    /// asked again only every 5 minutes by its reader. Each read takes well under a millisecond,
    /// the first capture read about 20 ms (CoreAudio and CoreMediaIO are set up then).
    static func activityInterval(panelVisible: Bool, demand: SamplingDemand, isSleeping: Bool, lowPower: Bool) -> TimeInterval? {
        guard panelVisible, !isSleeping, demand.readsActivity else { return nil }
        return lowPower ? 5 : 2
    }

    /// The sleep and wake band is redrawn this often when no system read brings it the history:
    /// it draws the 24-hour tier, which gains a sample a minute.
    static let activityHistoryInterval: TimeInterval = 60

    /// The Mac battery is re-read while the panel is visible on the Power tab, so power,
    /// current and temperature stay current: every 5 s, 10 s in Low Power Mode (the battery
    /// power chart is the recorder's). A Mac without a battery has nothing to refresh. Power
    /// events, wake, panel open and manual refresh still update it in addition to this timer.
    static func batteryInterval(panelVisible: Bool, page: MonitorPage, isSleeping: Bool, lowPower: Bool,
                                hasBattery: Bool) -> TimeInterval? {
        batteryInterval(panelVisible: panelVisible, demand: .page(page), isSleeping: isSleeping, lowPower: lowPower,
                        hasBattery: hasBattery)
    }

    static func batteryInterval(panelVisible: Bool, demand: SamplingDemand, isSleeping: Bool, lowPower: Bool,
                                hasBattery: Bool) -> TimeInterval? {
        guard panelVisible, demand.power, !isSleeping, hasBattery else { return nil }
        return lowPower ? 10 : 5
    }

    /// The device subscription (`DeviceMonitor`) is held while the Devices tab is visible and
    /// the Mac is awake; it reports plugs and unplugs by itself.
    static func monitorsDevices(panelVisible: Bool, page: MonitorPage, isSleeping: Bool) -> Bool {
        monitorsDevices(panelVisible: panelVisible, demand: .page(page), isSleeping: isSleeping)
    }

    static func monitorsDevices(panelVisible: Bool, demand: SamplingDemand, isSleeping: Bool) -> Bool {
        panelVisible && demand.devices && !isSleeping
    }

    /// The peripheral event sources and reads (`PeripheralSampler`), on the same terms.
    static func watchesPeripherals(panelVisible: Bool, demand: SamplingDemand, isSleeping: Bool) -> Bool {
        panelVisible && demand.peripherals && !isSleeping
    }

    /// While the device subscription is held, a slow timer re-reads the cards for what has no
    /// event: battery percentage, charging state, temperature and current. 30 s, 60 s in Low
    /// Power Mode (a phone's percentage moves about one point a minute on a fast charger; each
    /// read opens a session on the device, so never below 10 s). None after a failed
    /// notification cleanup, which needs an app restart.
    static func deviceRefreshInterval(panelVisible: Bool, page: MonitorPage, isSleeping: Bool, lowPower: Bool,
                                      lastIssue: DeviceReadIssue?) -> TimeInterval? {
        deviceRefreshInterval(panelVisible: panelVisible, demand: .page(page), isSleeping: isSleeping, lowPower: lowPower,
                              lastIssue: lastIssue)
    }

    static func deviceRefreshInterval(panelVisible: Bool, demand: SamplingDemand, isSleeping: Bool, lowPower: Bool,
                                      lastIssue: DeviceReadIssue?) -> TimeInterval? {
        guard monitorsDevices(panelVisible: panelVisible, demand: demand, isSleeping: isSleeping),
              lastIssue != .notificationCleanupFailed else { return nil }
        return lowPower ? 60 : 30
    }

    /// A read after an attach that found the device locked, mid-handshake or unreadable is
    /// tried once more this much later (one retry, not a loop); also when only one of several
    /// devices was.
    static let deviceRetryDelay: TimeInterval = 2

    static func retriesDeviceRead(status: DeviceReadStatus, issue: DeviceReadIssue?) -> Bool {
        switch status {
        case .requiresUnlockAndTrust, .timedOut: return true
        case .unavailable, .available: return issue == .deviceUnreadable
        case .noDevice: return false
        }
    }

    /// The menu bar item's cadence when it alone makes the recorder read (`recorderPlan`): only
    /// for a metric that shows a live reading, every 3 s (6 s in Low Power Mode), paused while
    /// the Mac sleeps, the display sleeps or the screen is locked. Battery and icon-only modes
    /// read nothing.
    static func menuBarInterval(metric: MenuBarMetric, isSleeping: Bool, lowPower: Bool) -> TimeInterval? {
        guard metric.needsLoadSampling, !isSleeping else { return nil }
        return lowPower ? 6 : 3
    }

    /// Timer tolerance: lets macOS coalesce wake-ups; the rules above are not exact deadlines.
    static func tolerance(interval: TimeInterval) -> TimeInterval {
        interval * 0.2
    }
}

/// Whether the panel's reads run: it is shown, its window is not entirely hidden (a pinned
/// panel on another Space, behind a full-screen app, under the screen saver) and nothing
/// suspends the session (`PanelSuspension`).
enum PanelVisibility {
    static func samples(shown: Bool, occluded: Bool, suspended: Bool) -> Bool {
        shown && !occluded && !suspended
    }
}

/// Why nothing on screen can be seen even though the popover may still be "shown": the Mac is
/// asleep, its display is asleep, the screen is locked, or the login session is not the active
/// one (fast user switching). Any of them suspends the panel's and the menu bar's reads until
/// it ends; Record in Background stops only for `systemAsleep`, when nothing can run, so a
/// dark or locked screen leaves no hole in the charts. Pure value; `AppDelegate` keeps one and feeds it the workspace notifications.
struct PanelSuspension: Equatable {
    var systemAsleep = false
    var displayAsleep = false
    var screenLocked = false
    var sessionInactive = false

    var isSuspended: Bool { systemAsleep || displayAsleep || screenLocked || sessionInactive }

    enum Event: Equatable {
        case willSleep, didWake
        case screensDidSleep, screensDidWake
        case screenLocked, screenUnlocked
        case sessionResigned, sessionBecameActive
    }

    mutating func apply(_ event: Event) {
        switch event {
        case .willSleep: systemAsleep = true
        case .didWake:
            // A wake also wakes the display unless it reports otherwise right after.
            systemAsleep = false
        case .screensDidSleep: displayAsleep = true
        case .screensDidWake: displayAsleep = false
        case .screenLocked: screenLocked = true
        case .screenUnlocked: screenLocked = false
        case .sessionResigned: sessionInactive = true
        case .sessionBecameActive: sessionInactive = false
        }
    }
}
