import Foundation
import Darwin

/// A small, JSON-free sample for the menu bar: CPU usage and memory used/total only.
/// Missing measurements remain nil, never a fabricated zero.
public struct SystemLoadSample: Sendable, Equatable {
    public let timestamp: Date
    /// Busy share of the Mach tick delta since the baseline read, 0...100.
    /// Nil until there are two valid samples after creation or `resetBaseline()`, and for a
    /// read less than `SystemReader.minimumDeltaInterval` after its baseline.
    public let cpuUsagePercent: Double?
    /// Same definition as `MemoryStats.usedBytes`; nil when the Mach memory read failed.
    public let memoryUsedBytes: UInt64?
    public let memoryTotalBytes: UInt64?

    public init(timestamp: Date, cpuUsagePercent: Double?, memoryUsedBytes: UInt64?, memoryTotalBytes: UInt64?) {
        self.timestamp = timestamp
        self.cpuUsagePercent = cpuUsagePercent
        self.memoryUsedBytes = memoryUsedBytes
        self.memoryTotalBytes = memoryTotalBytes
    }

    /// Used / total in 0...100; nil when memory was not read or the total is zero.
    public var memoryUsedPercent: Double? {
        guard let used = memoryUsedBytes, let total = memoryTotalBytes, total > 0 else { return nil }
        return min(Double(used) / Double(total) * 100, 100)
    }
}

/// A deliberately light collector for menu bar sampling: one Mach CPU tick read and one Mach
/// memory read per call; the RAM size, page size and host port are resolved once. A read uses
/// no sysctl and never touches the GPU registry, the disk or network interfaces.
/// Own one instance on a serial queue; the class is not Sendable and must not be called concurrently.
public final class SystemLoadReader {
    private let host: host_t
    private let logicalCoreCount: Int
    private let memoryReader = MemoryReader()
    private var baseline: (uptime: Double, ticks: CPUTicks)?

    public init() {
        host = mach_host_self()
        logicalCoreCount = max(1, ProcessInfo.processInfo.processorCount)
    }

    deinit {
        mach_port_deallocate(mach_task_self_, host)
    }

    /// The next CPU percentage is nil until the following read.
    public func resetBaseline() {
        baseline = nil
    }

    public func read() -> SystemLoadSample {
        let uptime = ProcessInfo.processInfo.systemUptime
        let ticks = CPUReader.aggregateTicks(host: host)
        let memory = memoryReader.usedAndTotalBytes(host: host)
        let window = SystemMetrics.deltaWindow(now: uptime, baseline: baseline?.uptime)
        let sample = Self.sample(timestamp: Date(), ticks: ticks, previous: baseline?.ticks, window: window, logicalCoreCount: logicalCoreCount,
                                 memoryUsedBytes: memory?.used, memoryTotalBytes: memory?.total)
        if let ticks {
            if window.replacesBaseline { baseline = (uptime, ticks) }
        } else {
            baseline = nil
        }
        return sample
    }

    /// Pure combination of the native reads, kept separate for deterministic tests. The CPU
    /// percentage exists only when `window` measures: not for the first read and not for one
    /// that follows its baseline too closely.
    static func sample(timestamp: Date, ticks: CPUTicks?, previous: CPUTicks?, window: DeltaWindow, logicalCoreCount: Int,
                       memoryUsedBytes: UInt64?, memoryTotalBytes: UInt64?) -> SystemLoadSample {
        var usage: Double?
        if let elapsed = window.elapsed {
            usage = ticks?.utilization(since: previous, maximumTotalTicks: SystemMetrics.maximumTicks(elapsed: elapsed, cores: logicalCoreCount))
        }
        return SystemLoadSample(timestamp: timestamp, cpuUsagePercent: usage, memoryUsedBytes: memoryUsedBytes, memoryTotalBytes: memoryTotalBytes)
    }
}
