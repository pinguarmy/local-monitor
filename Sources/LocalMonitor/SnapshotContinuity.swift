import Foundation
import SystemCore

/// Keeps delta-based rows on screen across a sampling restart.
///
/// CPU usage and network rates are differences between two reads. Every time the panel opens
/// or returns to the System tab the reader's baselines are reset, so the first snapshot of the
/// new session has neither, `VisibleMetrics` drops those rows, and they pop back when the
/// warm-up sample arrives. To avoid that flicker the first snapshot of a session is shown with
/// the last known values in exactly those fields until the warm-up sample replaces them
/// (`SamplingPolicy.warmUpDelay`, a fraction of a second later).
enum SnapshotContinuity {
    /// `snapshot` with CPU usage and network rates taken from `previous` where `snapshot`
    /// has none. Everything else, including the timestamp and all totals, stays as measured.
    /// Nothing is invented: without an earlier value the field stays nil, and a group that
    /// could not be read at all (`cpu` or `network` nil) stays nil.
    static func carryingForward(_ snapshot: SystemSnapshot, from previous: SystemSnapshot?) -> SystemSnapshot {
        guard let previous else { return snapshot }
        var cpu = snapshot.cpu
        if let current = snapshot.cpu, current.usagePercent == nil, let usage = previous.cpu?.usagePercent {
            cpu = CPUStats(logicalCoreCount: current.logicalCoreCount, physicalCoreCount: current.physicalCoreCount,
                           usagePercent: usage, loadAverage1: current.loadAverage1,
                           loadAverage5: current.loadAverage5, loadAverage15: current.loadAverage15)
        }
        var network = snapshot.network
        if let current = snapshot.network, let earlier = previous.network,
           (current.downloadBytesPerSecond == nil && earlier.downloadBytesPerSecond != nil)
            || (current.uploadBytesPerSecond == nil && earlier.uploadBytesPerSecond != nil) {
            // `intervalSeconds` stays as measured (nil): it describes this read, not the carried rates.
            network = NetworkStats(receivedBytes: current.receivedBytes, sentBytes: current.sentBytes,
                                   downloadBytesPerSecond: current.downloadBytesPerSecond ?? earlier.downloadBytesPerSecond,
                                   uploadBytesPerSecond: current.uploadBytesPerSecond ?? earlier.uploadBytesPerSecond,
                                   intervalSeconds: current.intervalSeconds)
        }
        guard cpu?.usagePercent != snapshot.cpu?.usagePercent
                || network?.downloadBytesPerSecond != snapshot.network?.downloadBytesPerSecond
                || network?.uploadBytesPerSecond != snapshot.network?.uploadBytesPerSecond else { return snapshot }
        return SystemSnapshot(timestamp: snapshot.timestamp, cpu: cpu, gpu: snapshot.gpu, memory: snapshot.memory,
                              disk: snapshot.disk, network: network, thermalState: snapshot.thermalState,
                              isLowPowerModeEnabled: snapshot.isLowPowerModeEnabled,
                              uptimeSeconds: snapshot.uptimeSeconds, limitations: snapshot.limitations)
    }
}
