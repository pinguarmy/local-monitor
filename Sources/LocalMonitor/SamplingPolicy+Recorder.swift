import Foundation
import SystemCore

/// The system sampler's rules (`SystemRecorder`).
extension SamplingPolicy {
    /// What the recorder does. It reads while something needs a system read: Record in
    /// Background (`enabled`), the open panel (its charts and tab strip) or a menu bar style
    /// that samples; never while `suspended` (the Mac, its display or the screen asleep or
    /// locked, another login session in front). It records while the setting is on or the
    /// panel is open: every 2 s, 5 s in Low Power Mode (the System tab's cadence, so the
    /// panel's samples and the recorder's are one series), counters and statistics
    /// (`SystemReadParts.background`, under 0.2 ms on an M2) and the battery's power. For the
    /// menu bar alone it reads only what its styles show (`MenuBarMetric.parts`) at the menu
    /// bar's cadence (`menuBarInterval`) and records nothing, so with the setting off a time
    /// the panel was closed is a gap. Process sweeps, the Wi-Fi link, temperatures, devices and
    /// accessories are never read by the recorder: they stay with the visible content.
    static func recorderPlan(enabled: Bool, suspended: Bool, panelOpen: Bool, panelSampling: Bool,
                             menuBar: [MenuBarMetric], hasBattery: Bool, lowPower: Bool) -> RecorderPlan {
        let records = enabled || panelOpen
        let parts = MenuBarMetric.parts(of: menuBar)
        guard !suspended, records || !parts.isEmpty else { return .stopped }
        let interval: TimeInterval? = records ? (lowPower ? 5 : 2) : menuBarInterval(metric: .cpu, isSleeping: false,
                                                                                      lowPower: lowPower)
        return RecorderPlan(interval: interval, parts: records ? .background : parts, records: records,
                            battery: records && hasBattery, panelSampling: panelOpen && panelSampling,
                            panelOpen: panelOpen, lowPower: lowPower)
    }

    /// How late the system may fire the recorder's timer to coalesce it with other wake-ups:
    /// half the interval while the panel does not sample (nobody watches the exact moment),
    /// the usual fifth while the panel shows the reads.
    static func recorderLeeway(interval: TimeInterval, panelSampling: Bool) -> TimeInterval {
        panelSampling ? tolerance(interval: interval) : interval * 0.5
    }

    /// The menu bar takes one recorder tick in this many: about its own cadence
    /// (`menuBarInterval`, 3 s / 6 s), never more often. At 2 s that is every other tick
    /// (4 s), at 5 s in Low Power Mode every tick, and every tick at its own cadence.
    static func menuBarTickDivisor(recorderInterval: TimeInterval, lowPower: Bool) -> Int {
        let menuBar = menuBarInterval(metric: .cpu, isSleeping: false, lowPower: lowPower) ?? 3
        guard recorderInterval > 0, recorderInterval.isFinite else { return 1 }
        return max(1, Int((menuBar / recorderInterval).rounded()))
    }
}
