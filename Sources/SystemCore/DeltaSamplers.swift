import Foundation
import Darwin

// The baselines behind `SystemReader`'s CPU percentages and network rates, and the values
// measured against them.

/// The CPU tick baseline and the per-core / aggregate percentages computed against it.
/// `SystemReader` owns one. Not thread-safe: it belongs to its owner's serial queue.
final class CPUTickSampler {
    struct Baseline: Equatable {
        let uptime: Double
        let aggregate: CPUTicks
        let cores: [CPUTicks]?
    }

    struct Measurement: Equatable {
        /// Busy share of the aggregate tick delta, 0...100 (see `CPUStats.usagePercent`).
        let usagePercent: Double?
        /// One row per logical CPU; nil when the per-core read failed.
        let cores: [CPUCoreStats]?
    }

    let logicalCoreCount: Int
    /// Kind of each logical CPU by kernel number; nil when the layout is unknown (Intel).
    let coreKinds: [CPUCoreKind]?
    /// Logical CPUs of each kind; nil when the layout is unknown.
    let performanceCoreCount: Int?
    let efficiencyCoreCount: Int?
    /// Nil also on a chip without super cores.
    let superCoreCount: Int?
    private(set) var baseline: Baseline?

    init(logicalCoreCount: Int, coreKinds: [CPUCoreKind]?) {
        self.logicalCoreCount = max(1, logicalCoreCount)
        self.coreKinds = coreKinds
        performanceCoreCount = coreKinds.map { $0.filter { $0 == .performance }.count }
        efficiencyCoreCount = coreKinds.map { $0.filter { $0 == .efficiency }.count }
        superCoreCount = SystemMetrics.superCoreCount(coreKinds)
    }

    /// The logical CPU count and core kinds of this Mac, looked up once (sysctl and the
    /// device tree; see `CPUReader.coreKinds`).
    static func forThisMac() -> CPUTickSampler {
        let logical = max(1, Int(Sysctl.int32("hw.logicalcpu") ?? Int32(ProcessInfo.processInfo.processorCount)))
        return CPUTickSampler(logicalCoreCount: logical, coreKinds: CPUReader.coreKinds(logicalCount: logical))
    }

    func reset() {
        baseline = nil
    }

    /// One kernel read: the per-core call, which also yields the aggregate; the host-wide call
    /// only when the per-core one fails.
    func read(host: host_t, uptime: Double) -> Measurement {
        let perCore = CPUReader.perCoreTicks(host: host)
        let aggregate = perCore.map(CPUTicks.aggregate) ?? CPUReader.aggregateTicks(host: host)
        return measure(perCore: perCore, aggregate: aggregate, uptime: uptime)
    }

    /// The pure step behind `read`, for deterministic tests. Shared delta rule: the first
    /// read (or one after `reset`) has no percentages and becomes the baseline; a read sooner
    /// than `SystemMetrics.minimumDeltaInterval` after the baseline has none either and keeps
    /// it; otherwise percentages are measured (wrapping 32-bit tick deltas, implausible deltas
    /// rejected) and the read becomes the baseline. A failed read drops the baseline.
    func measure(perCore: [CPUTicks]?, aggregate: CPUTicks?, uptime: Double) -> Measurement {
        guard let aggregate else {
            baseline = nil
            return Measurement(usagePercent: nil, cores: nil)
        }
        let window = SystemMetrics.deltaWindow(now: uptime, baseline: baseline?.uptime)
        let previous = window.elapsed == nil ? nil : baseline
        var usage: Double?
        if let elapsed = window.elapsed, let previous {
            usage = aggregate.utilization(since: previous.aggregate,
                                          maximumTotalTicks: SystemMetrics.maximumTicks(elapsed: elapsed, cores: logicalCoreCount))
        }
        var cores: [CPUCoreStats]?
        if let perCore {
            cores = SystemMetrics.cores(current: perCore, previous: previous?.cores, kinds: coreKinds,
                                        maximumTicksPerCore: window.elapsed.map { SystemMetrics.maximumTicks(elapsed: $0, cores: 1) })
        }
        if window.replacesBaseline { baseline = Baseline(uptime: uptime, aggregate: aggregate, cores: perCore) }
        return Measurement(usagePercent: usage, cores: cores)
    }
}

/// The interface counter baseline and the rates computed against it (the part C rules:
/// per-interface deltas, 64-bit interface-MIB counters, nil per direction on a backwards
/// step; see `SystemMetrics.network`). `SystemReader` owns one. Not thread-safe: it belongs
/// to its owner's serial queue.
final class NetworkRateSampler {
    private let reader = NetworkReader()
    private(set) var baseline: NetworkBaseline?

    func reset() {
        baseline = nil
    }

    func read(uptime: Double) -> NetworkStats? {
        measure(interfaces: reader.read(), uptime: uptime)
    }

    /// The pure step behind `read`. A failed listing (nil) has no stats and drops the
    /// baseline; otherwise the stats come from `SystemMetrics.network` and the read becomes
    /// the baseline unless it came too soon after it.
    func measure(interfaces: [InterfaceCounters]?, uptime: Double) -> NetworkStats? {
        guard let interfaces else {
            baseline = nil
            return nil
        }
        let stats = SystemMetrics.network(interfaces: interfaces, uptime: uptime, previous: baseline)
        if SystemMetrics.deltaWindow(now: uptime, baseline: baseline?.uptime).replacesBaseline {
            baseline = NetworkBaseline(uptime: uptime, interfaces: interfaces)
        }
        return stats
    }
}
