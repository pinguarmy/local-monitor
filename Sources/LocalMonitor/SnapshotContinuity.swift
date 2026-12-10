import Foundation
import SystemCore

/// The System tab values that are differences between two reads: CPU usage and network rates.
struct DeltaValues: Equatable {
    var cpuUsagePercent: Double?
    var downloadBytesPerSecond: Double?
    var uploadBytesPerSecond: Double?

    static let none = DeltaValues()
}

/// Keeps delta-based rows on screen across a sampling restart.
///
/// CPU usage and network rates are differences between two reads. Every time the panel opens
/// or returns to the System tab the reader's baselines are reset, so the first snapshot of the
/// new session has neither, the page models drop those readings, and they pop back when the
/// warm-up sample arrives. To avoid that flicker the first snapshot of a session is shown with
/// the values that were on screen before in exactly those rows, until the warm-up sample
/// replaces them (`SamplingPolicy.earlyReadDelays`, a fraction of a second later).
///
/// The carried values travel next to the snapshot, never inside it. The snapshot a store
/// publishes is always the one the reader returned: this file does not call any initialiser of
/// `SystemSnapshot` or its parts, so a field that `SystemCore` adds later cannot be lost here.
enum SnapshotContinuity {
    /// The delta values on screen while `snapshot` is shown together with `carried`: its own
    /// where it has them, the carried ones otherwise. A group that could not be read at all
    /// (`cpu` or `network` nil) shows nothing, whatever is carried.
    static func displayed(_ snapshot: SystemSnapshot?, carried: DeltaValues) -> DeltaValues {
        guard let snapshot else { return .none }
        return DeltaValues(
            cpuUsagePercent: snapshot.cpu.flatMap { $0.usagePercent ?? carried.cpuUsagePercent },
            downloadBytesPerSecond: snapshot.network.flatMap { $0.downloadBytesPerSecond ?? carried.downloadBytesPerSecond },
            uploadBytesPerSecond: snapshot.network.flatMap { $0.uploadBytesPerSecond ?? carried.uploadBytesPerSecond })
    }

    /// What to carry under `snapshot`, the first of a session: the previously displayed value
    /// for each delta the snapshot lacks. Nothing is invented: a value the snapshot measured
    /// is never replaced (zero is a value), a value nobody had before stays nil, and so does
    /// everything in a group that was not read.
    static func carried(for snapshot: SystemSnapshot, previouslyDisplayed previous: DeltaValues) -> DeltaValues {
        DeltaValues(
            cpuUsagePercent: snapshot.cpu.flatMap { $0.usagePercent == nil ? previous.cpuUsagePercent : nil },
            downloadBytesPerSecond: snapshot.network.flatMap { $0.downloadBytesPerSecond == nil ? previous.downloadBytesPerSecond : nil },
            uploadBytesPerSecond: snapshot.network.flatMap { $0.uploadBytesPerSecond == nil ? previous.uploadBytesPerSecond : nil })
    }
}
