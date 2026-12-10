import Foundation
import Darwin

// Narrow readers for the menu bar: per-core CPU load and interface byte rates on their own,
// without the GPU registry, memory, volumes or disk I/O drivers a full `SystemReader.read()`
// also visits. The delta logic is the one `SystemReader` uses (`CPUTickSampler`,
// `NetworkRateSampler` below), so a number read here means exactly what the same number in a
// `SystemSnapshot` means.

// MARK: - Shared samplers

/// The CPU tick baseline and the per-core / aggregate percentages computed against it.
/// `SystemReader` and `PerCoreLoadReader` each own one. Not thread-safe: it belongs to its
/// owner's serial queue.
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
    private(set) var baseline: Baseline?

    init(logicalCoreCount: Int, coreKinds: [CPUCoreKind]?) {
        self.logicalCoreCount = max(1, logicalCoreCount)
        self.coreKinds = coreKinds
        performanceCoreCount = coreKinds.map { $0.filter { $0 == .performance }.count }
        efficiencyCoreCount = coreKinds.map { $0.filter { $0 == .efficiency }.count }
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
/// step; see `SystemMetrics.network`). `SystemReader` and `InterfaceRateReader` each own one.
/// Not thread-safe: it belongs to its owner's serial queue.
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

// MARK: - Per-core load

/// Per-core CPU load and the whole-CPU percentage of one read.
public struct PerCoreLoadSample: Sendable, Equatable {
    public let timestamp: Date
    /// Busy share of the aggregate tick delta, 0...100; same meaning and nil rules as
    /// `CPUStats.usagePercent`.
    public let usagePercent: Double?
    /// One entry per logical CPU in kernel order with its kind (performance / efficiency /
    /// unknown); `usagePercent` of each is nil on the first read after creation or
    /// `resetBaseline()`, for a read sooner than `SystemReader.minimumDeltaInterval` after
    /// its baseline, and for a core whose counters did not advance. Nil when the per-core read
    /// failed (the aggregate can still be present then).
    public let cores: [CPUCoreStats]?
    /// Logical CPUs of each kind; nil when the layout is unknown (Intel).
    public let performanceCoreCount: Int?
    public let efficiencyCoreCount: Int?

    public init(timestamp: Date, usagePercent: Double?, cores: [CPUCoreStats]?, performanceCoreCount: Int?, efficiencyCoreCount: Int?) {
        self.timestamp = timestamp
        self.usagePercent = usagePercent
        self.cores = cores
        self.performanceCoreCount = performanceCoreCount
        self.efficiencyCoreCount = efficiencyCoreCount
    }
}

/// Per-core CPU load alone: one `host_processor_info` call per read (the aggregate is the sum
/// of the cores), nothing else. The logical CPU count and the core kinds are looked up once,
/// in `init` (a sysctl and the device tree), so create it lazily on its queue.
/// Own one instance on a serial queue; the class is not Sendable and must not be called concurrently.
public final class PerCoreLoadReader {
    private let host: host_t
    private let sampler: CPUTickSampler

    public init() {
        host = mach_host_self()
        sampler = CPUTickSampler.forThisMac()
    }

    deinit {
        mach_port_deallocate(mach_task_self_, host)
    }

    /// The next percentages are nil until the following read.
    public func resetBaseline() {
        sampler.reset()
    }

    public func read() -> PerCoreLoadSample {
        let measurement = sampler.read(host: host, uptime: ProcessInfo.processInfo.systemUptime)
        return Self.sample(timestamp: Date(), measurement: measurement, sampler: sampler)
    }

    static func sample(timestamp: Date, measurement: CPUTickSampler.Measurement, sampler: CPUTickSampler) -> PerCoreLoadSample {
        PerCoreLoadSample(timestamp: timestamp, usagePercent: measurement.usagePercent, cores: measurement.cores,
                          performanceCoreCount: sampler.performanceCoreCount, efficiencyCoreCount: sampler.efficiencyCoreCount)
    }
}

// MARK: - Interface rates

/// Download and upload rates over the counted interfaces (active physical enN, as in
/// `NetworkStats`) of one read.
public struct InterfaceRateSample: Sendable, Equatable {
    public let timestamp: Date
    /// Same meaning and nil rules as `NetworkStats.downloadBytesPerSecond` /
    /// `uploadBytesPerSecond`: nil on the first read after creation or `resetBaseline()`, for
    /// a read sooner than `SystemReader.minimumDeltaInterval` after its baseline, when no
    /// interface is in both reads, and per direction when an interface's counter went
    /// backwards (it was reset). Never a made-up zero.
    public let downloadBytesPerSecond: Double?
    public let uploadBytesPerSecond: Double?
    /// The window the rates are divided by; nil when there are no rates.
    public let intervalSeconds: Double?
    /// The interfaces behind the totals, ordered by name, with their own rates. Nil when the
    /// interface listing failed; empty when no counted interface is up.
    public let interfaces: [NetworkInterfaceStats]?

    public init(timestamp: Date, downloadBytesPerSecond: Double?, uploadBytesPerSecond: Double?, intervalSeconds: Double?,
                interfaces: [NetworkInterfaceStats]?) {
        self.timestamp = timestamp
        self.downloadBytesPerSecond = downloadBytesPerSecond
        self.uploadBytesPerSecond = uploadBytesPerSecond
        self.intervalSeconds = intervalSeconds
        self.interfaces = interfaces
    }
}

/// Interface byte rates alone: one routing-table sysctl per read, plus one interface-MIB
/// sysctl for each counted interface whose counters moved (see `NetworkReader`); an
/// interface's kind is asked once, when it first appears. Nothing else is read.
/// Own one instance on a serial queue; the class is not Sendable and must not be called concurrently.
public final class InterfaceRateReader {
    private let sampler = NetworkRateSampler()

    public init() {}

    /// The next rates are nil until the following read.
    public func resetBaseline() {
        sampler.reset()
    }

    public func read() -> InterfaceRateSample {
        Self.sample(timestamp: Date(), stats: sampler.read(uptime: ProcessInfo.processInfo.systemUptime))
    }

    static func sample(timestamp: Date, stats: NetworkStats?) -> InterfaceRateSample {
        InterfaceRateSample(timestamp: timestamp, downloadBytesPerSecond: stats?.downloadBytesPerSecond,
                            uploadBytesPerSecond: stats?.uploadBytesPerSecond, intervalSeconds: stats?.intervalSeconds,
                            interfaces: stats.map { $0.interfaces ?? [] })
    }
}
