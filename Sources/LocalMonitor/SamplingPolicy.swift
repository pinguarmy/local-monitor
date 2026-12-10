import Foundation
import DeviceCore

/// Every periodic read in the app, as pure rules. Panel timers run only while the panel is
/// visible on their tab and the Mac is awake; the menu bar timer runs only for a metric that
/// needs it. Nil means no timer.
enum SamplingPolicy {
    /// Real-time system metrics are sampled only while the panel is visible,
    /// the system page is shown, and the machine is not sleeping.
    /// Low Power Mode widens the interval from 2 s to 5 s. Otherwise: no timer.
    static func systemInterval(panelVisible: Bool, page: MonitorPage, isSleeping: Bool, lowPower: Bool) -> TimeInterval? {
        guard panelVisible, page == .system, !isSleeping else { return nil }
        return lowPower ? 5 : 2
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
    /// burst. Without it the inflated value would stay until the first regular tick (1.75 s
    /// later on the System tab, 2.75 s in the menu bar, twice that in Low Power Mode).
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

    /// The Mac battery is re-read while the panel is visible on the Battery tab and the Mac is
    /// awake, so power, current, temperature and time remaining do not go stale: every 5 s,
    /// 10 s in Low Power Mode. A Mac without a battery has nothing to refresh. Power events,
    /// wake, panel open and manual refresh still update it in addition to this timer.
    static func batteryInterval(panelVisible: Bool, page: MonitorPage, isSleeping: Bool, lowPower: Bool,
                                hasBattery: Bool) -> TimeInterval? {
        guard panelVisible, page == .battery, !isSleeping, hasBattery else { return nil }
        return lowPower ? 10 : 5
    }

    /// Connected devices are re-read silently every 10 s while the panel is visible on the
    /// Devices tab and the Mac is awake, so plugging or unplugging shows up without Refresh.
    /// Never in Low Power Mode, and never after a failed notification cleanup, which needs an
    /// app restart. Opening the tab and manual refresh still read in addition to this timer.
    static func deviceInterval(panelVisible: Bool, page: MonitorPage, isSleeping: Bool, lowPower: Bool,
                               lastIssue: DeviceReadIssue?) -> TimeInterval? {
        guard panelVisible, page == .devices, !isSleeping, !lowPower,
              lastIssue != .notificationCleanupFailed else { return nil }
        return 10
    }

    /// Background sampling for the menu bar title: only for the CPU and memory metrics, every
    /// 3 s (6 s in Low Power Mode), paused while the Mac sleeps. Battery and icon-only modes run
    /// no background sampling at all.
    static func menuBarInterval(metric: MenuBarMetric, isSleeping: Bool, lowPower: Bool) -> TimeInterval? {
        guard metric.needsLoadSampling, !isSleeping else { return nil }
        return lowPower ? 6 : 3
    }

    /// Timer tolerance: lets macOS coalesce wake-ups; the rules above are not exact deadlines.
    static func tolerance(interval: TimeInterval) -> TimeInterval {
        interval * 0.2
    }
}

/// The footer caption that explains the current tab's sampling policy, as pure rules over the
/// same inputs as `SamplingPolicy`. Each tab's caption depends on that tab's data only, so the
/// footer can observe one store at a time.
enum SamplingCaption {
    static func system(isSampling: Bool, lowPower: Bool) -> String {
        guard isSampling else { return L10n.systemSamplingPaused }
        let interval = SamplingPolicy.systemInterval(panelVisible: true, page: .system, isSleeping: false,
                                                     lowPower: lowPower) ?? 2
        return L10n.systemSamplingEvery(seconds: Int(interval))
    }

    static func battery(hasBattery: Bool, lowPower: Bool) -> String {
        guard let interval = SamplingPolicy.batteryInterval(panelVisible: true, page: .battery, isSleeping: false,
                                                            lowPower: lowPower, hasBattery: hasBattery) else {
            return L10n.batteryEventsOnlyCaption
        }
        return L10n.batteryRefreshEvery(seconds: Int(interval))
    }

    static func devices(lastIssue: DeviceReadIssue?, lowPower: Bool) -> String {
        guard let interval = SamplingPolicy.deviceInterval(panelVisible: true, page: .devices, isSleeping: false,
                                                           lowPower: lowPower, lastIssue: lastIssue) else {
            return L10n.devicesPolicyCaption
        }
        return L10n.devicesCheckEvery(seconds: Int(interval))
    }
}
