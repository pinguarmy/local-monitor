import Foundation
import SystemCore

/// The background recorder's rules (`SystemRecorder`).
extension SamplingPolicy {
    /// While it is on and nothing suspends it (the Mac asleep, its display asleep, the screen
    /// locked, another login session in front): every 2 s, 5 s in Low Power Mode. The same
    /// cadence as the System tab, so the panel's samples and the recorder's are one series.
    static func recorderInterval(enabled: Bool, isSuspended: Bool, lowPower: Bool) -> TimeInterval? {
        guard enabled, !isSuspended else { return nil }
        return lowPower ? 5 : 2
    }

    /// How late the system may fire the recorder's timer to coalesce it with other wake-ups:
    /// half the interval while the panel is closed (nobody watches the exact moment), the
    /// usual fifth while the panel shows the reads.
    static func recorderLeeway(interval: TimeInterval, panelSampling: Bool) -> TimeInterval {
        panelSampling ? tolerance(interval: interval) : interval * 0.5
    }

    /// What a read takes: everything the System and Memory tabs show while the panel samples;
    /// otherwise only counters and statistics (`SystemReadParts.background`, under 0.2 ms on
    /// an M2). Process sweeps, the Wi-Fi link, temperatures, batteries, devices and
    /// accessories are never read by the recorder: they stay with the visible tab.
    static func recorderParts(panelSampling: Bool) -> SystemReadParts {
        panelSampling ? .all : .background
    }

    /// The menu bar takes one recorder tick in this many: about its own cadence
    /// (`menuBarInterval`, 3 s / 6 s), never more often. At 2 s that is every other tick
    /// (4 s), in Low Power Mode every tick (5 s).
    static func menuBarTickDivisor(recorderInterval: TimeInterval, lowPower: Bool) -> Int {
        let menuBar = menuBarInterval(metric: .cpu, isSleeping: false, lowPower: lowPower) ?? 3
        guard recorderInterval > 0, recorderInterval.isFinite else { return 1 }
        return max(1, Int((menuBar / recorderInterval).rounded()))
    }
}
