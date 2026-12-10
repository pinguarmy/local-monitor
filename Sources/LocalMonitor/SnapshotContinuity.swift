import Foundation
import SystemCore

/// The System and Memory tab values that are differences between two reads: CPU usage (total
/// and per core), network and disk rates, and the memory activity (swap and page traffic).
struct DeltaValues: Equatable {
    var cpuUsagePercent: Double?
    var downloadBytesPerSecond: Double?
    var uploadBytesPerSecond: Double?
    /// Per-core usage by `CPUCoreStats.index`; only the cores that have a value.
    var coreUsage: [Int: Double] = [:]
    var diskReadBytesPerSecond: Double?
    var diskWriteBytesPerSecond: Double?
    var memoryActivity: MemoryActivity?

    static let none = DeltaValues()
}

/// Keeps delta-based rows on screen across a sampling restart.
///
/// CPU usage (total and per core), network and disk rates and the memory activity are
/// differences between two reads. Every time the panel opens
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
        var cores: [Int: Double] = [:]
        for core in snapshot.cpu?.cores ?? [] {
            if let value = core.usagePercent ?? carried.coreUsage[core.index] { cores[core.index] = value }
        }
        return DeltaValues(
            cpuUsagePercent: snapshot.cpu.flatMap { $0.usagePercent ?? carried.cpuUsagePercent },
            downloadBytesPerSecond: snapshot.network.flatMap { $0.downloadBytesPerSecond ?? carried.downloadBytesPerSecond },
            uploadBytesPerSecond: snapshot.network.flatMap { $0.uploadBytesPerSecond ?? carried.uploadBytesPerSecond },
            coreUsage: cores,
            diskReadBytesPerSecond: snapshot.diskIO.flatMap { $0.readBytesPerSecond ?? carried.diskReadBytesPerSecond },
            diskWriteBytesPerSecond: snapshot.diskIO.flatMap { $0.writeBytesPerSecond ?? carried.diskWriteBytesPerSecond },
            memoryActivity: snapshot.memory.flatMap { $0.activity ?? carried.memoryActivity })
    }

    /// What to carry under `snapshot`, the first of a session: the previously displayed value
    /// for each delta the snapshot lacks. Nothing is invented: a value the snapshot measured
    /// is never replaced (zero is a value), a value nobody had before stays nil, and so does
    /// everything in a group that was not read.
    ///
    /// Per-core values are carried only when the snapshot has as many cores as were shown
    /// before, so a value is never drawn on another core than the one it was measured on.
    static func carried(for snapshot: SystemSnapshot, previouslyDisplayed previous: DeltaValues) -> DeltaValues {
        var cores: [Int: Double] = [:]
        if let list = snapshot.cpu?.cores, list.count == previous.coreUsage.count {
            for core in list where core.usagePercent == nil {
                if let value = previous.coreUsage[core.index] { cores[core.index] = value }
            }
        }
        return DeltaValues(
            cpuUsagePercent: snapshot.cpu.flatMap { $0.usagePercent == nil ? previous.cpuUsagePercent : nil },
            downloadBytesPerSecond: snapshot.network.flatMap { $0.downloadBytesPerSecond == nil ? previous.downloadBytesPerSecond : nil },
            uploadBytesPerSecond: snapshot.network.flatMap { $0.uploadBytesPerSecond == nil ? previous.uploadBytesPerSecond : nil },
            coreUsage: cores,
            diskReadBytesPerSecond: snapshot.diskIO.flatMap { $0.readBytesPerSecond == nil ? previous.diskReadBytesPerSecond : nil },
            diskWriteBytesPerSecond: snapshot.diskIO.flatMap { $0.writeBytesPerSecond == nil ? previous.diskWriteBytesPerSecond : nil },
            memoryActivity: snapshot.memory.flatMap { $0.activity == nil ? previous.memoryActivity : nil })
    }
}
