import Foundation
import Darwin

/// A synchronous, read-only collector. Own one instance on the parent's serial sampling queue.
/// There is no timer, background work, shell command or hardware write, and this reader
/// enumerates no processes (the separate `ProcessReader` does, only when it is used).
/// The class is deliberately not Sendable: read/reset must not be called concurrently.
///
/// What never changes while the Mac is up (core counts and kinds, RAM size, page size, sysctl
/// MIBs) is resolved once in `init`; registry handles and the interface buffer are kept
/// between reads. A read is then a handful of kernel calls and no name lookups.
public final class SystemReader {
    /// The shortest window, in seconds, over which a percentage or a rate is computed. A read
    /// that comes sooner after its baseline reports nil for those values and leaves the
    /// baseline alone, so the following read still measures a full window instead of noise.
    public static let minimumDeltaInterval: TimeInterval = SystemMetrics.minimumDeltaInterval

    /// Disk capacity changes slowly and listing volumes is the dearest part of a sample, so
    /// `disk` and `volumes` are refreshed at most this often, in seconds, and reused in between.
    public static let volumeRefreshInterval: TimeInterval = 10

    /// Method notes that apply to every sample. Built once; every snapshot shares this array.
    public static let limitations: [String] = [
        "CPU usage is the busy share of the Mach tick delta between two samples at least 0.1 s apart: the first sample after creation or resetBaselines(), and a sample taken sooner than that after its baseline, has no percentage. Per-core rows use the kernel's CPU numbers; core kinds come from the device tree on Apple Silicon and are unknown elsewhere. The 1/5/15-minute load averages are not percentages.",
        "Memory used = max(anonymous resident pages - purgeable pages, 0) + wired + compressor pages; available = total - used, a reclaimable estimate. The composition (app, wired, compressed, cached files, free) adds up to the RAM the kernel manages, which is less than the installed RAM. Pressure is read separately from the kernel, not derived from the used ratio.",
        "GPU name, core count, utilization and memory are allowlisted values of one IOAccelerator registry entry; the driver does not document the utilization counter's sampling window, and values it does not publish are omitted. sudo, powermetrics, Metal and the SMC are not used.",
        "Disk capacity comes from statfs and is refreshed at most every 10 seconds; APFS volumes share space. Volumes are the root volume and local volumes mounted under /Volumes that Finder shows. No directories are scanned and no file sizes are computed. Disk I/O sums the byte counters of all block-storage drivers, so a mounted disk image counts in addition to the drive that stores it.",
        "Network totals count only active physical enN interfaces, deduplicated by interface index; loopback, VPN, bridge, AWDL and other overlay interfaces are excluded. Byte counters are the 64-bit counters of the interface MIB. Rates add up the counter deltas of the interfaces present in both samples; a direction in which one of them was reset has no rate in that sample. They are not internet billing totals."
    ]

    private struct CPUBaseline {
        let uptime: Double
        let aggregate: CPUTicks
        let cores: [CPUTicks]?
    }

    private let host: host_t
    private let logicalCoreCount: Int
    private let physicalCoreCount: Int?
    private let coreKinds: [CPUCoreKind]?
    private let performanceCoreCount: Int?
    private let efficiencyCoreCount: Int?
    private let memoryReader = MemoryReader()
    private let networkReader = NetworkReader()
    private let gpuReader = GPUReader()
    private let volumeReader = VolumeReader()
    private let diskIOReader = DiskIOReader()

    private var cpuBaseline: CPUBaseline?
    private var memoryBaseline: (uptime: Double, counters: VMActivityCounters)?
    private var networkBaseline: NetworkBaseline?
    private var diskIOBaseline: DiskIOBaseline?
    private var volumeCache: (uptime: Double, root: DiskStats?, volumes: [VolumeStats]?)?

    public init() {
        host = mach_host_self()
        let logical = max(1, Int(Sysctl.int32("hw.logicalcpu") ?? Int32(ProcessInfo.processInfo.processorCount)))
        logicalCoreCount = logical
        physicalCoreCount = Sysctl.int32("hw.physicalcpu").flatMap { $0 > 0 ? Int($0) : nil }
        let kinds = CPUReader.coreKinds(logicalCount: logical)
        coreKinds = kinds
        performanceCoreCount = kinds.map { $0.filter { $0 == .performance }.count }
        efficiencyCoreCount = kinds.map { $0.filter { $0 == .efficiency }.count }
    }

    deinit {
        mach_port_deallocate(mach_task_self_, host)
    }

    /// Call when the panel closes, changes tab or sleeps, and before sampling resumes.
    /// The next CPU percentages and every rate (network, disk I/O, memory activity) will be nil
    /// until the following read. Disk capacity is not a delta and keeps its refresh schedule.
    public func resetBaselines() {
        cpuBaseline = nil
        memoryBaseline = nil
        networkBaseline = nil
        diskIOBaseline = nil
    }

    public func read() -> SystemSnapshot {
        let timestamp = Date()
        let process = ProcessInfo.processInfo
        let uptime = process.systemUptime
        let cpu = readCPU(uptime: uptime)
        let gpu = gpuReader.read(uptime: uptime)
        let memory = readMemory(uptime: uptime)
        let storage = readVolumes(uptime: uptime)
        let diskIO = readDiskIO(uptime: uptime)
        let network = readNetwork(uptime: uptime)
        // The continuous clock keeps counting while the Mac sleeps; systemUptime does not.
        let sinceBoot = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        return SystemSnapshot(timestamp: timestamp, cpu: cpu, gpu: gpu, memory: memory, disk: storage.root, network: network,
                              thermalState: Self.thermalState(process.thermalState), isLowPowerModeEnabled: process.isLowPowerModeEnabled,
                              uptimeSeconds: uptime, limitations: Self.limitations,
                              secondsSinceBoot: sinceBoot > 0 ? Double(sinceBoot) / 1_000_000_000 : nil,
                              volumes: storage.volumes, diskIO: diskIO)
    }

    private func readCPU(uptime: Double) -> CPUStats {
        var usage: Double?
        var cores: [CPUCoreStats]?
        // The per-core call also yields the aggregate; the host-wide call is only a fallback.
        let perCore = CPUReader.perCoreTicks(host: host)
        if let aggregate = perCore.map(CPUTicks.aggregate) ?? CPUReader.aggregateTicks(host: host) {
            let window = SystemMetrics.deltaWindow(now: uptime, baseline: cpuBaseline?.uptime)
            let baseline = window.elapsed == nil ? nil : cpuBaseline
            if let elapsed = window.elapsed, let baseline {
                usage = aggregate.utilization(since: baseline.aggregate, maximumTotalTicks: SystemMetrics.maximumTicks(elapsed: elapsed, cores: logicalCoreCount))
            }
            if let perCore {
                cores = SystemMetrics.cores(current: perCore, previous: baseline?.cores, kinds: coreKinds,
                                            maximumTicksPerCore: window.elapsed.map { SystemMetrics.maximumTicks(elapsed: $0, cores: 1) })
            }
            if window.replacesBaseline { cpuBaseline = CPUBaseline(uptime: uptime, aggregate: aggregate, cores: perCore) }
        } else {
            cpuBaseline = nil
        }
        var averages = [Double](repeating: 0, count: 3)
        let loadCount = getloadavg(&averages, 3)
        return CPUStats(logicalCoreCount: logicalCoreCount, physicalCoreCount: physicalCoreCount, usagePercent: usage,
                        loadAverage1: loadCount >= 1 ? averages[0] : nil,
                        loadAverage5: loadCount >= 2 ? averages[1] : nil,
                        loadAverage15: loadCount >= 3 ? averages[2] : nil,
                        cores: cores, performanceCoreCount: performanceCoreCount, efficiencyCoreCount: efficiencyCoreCount)
    }

    private func readMemory(uptime: Double) -> MemoryStats? {
        guard let total = memoryReader.totalBytes, memoryReader.pageSize > 0, let info = MemoryReader.statistics(host: host) else {
            memoryBaseline = nil
            return nil
        }
        let counters = MemoryReader.activityCounters(info)
        let window = SystemMetrics.deltaWindow(now: uptime, baseline: memoryBaseline?.uptime)
        var activity: MemoryActivity?
        if let elapsed = window.elapsed, let baseline = memoryBaseline {
            activity = SystemMetrics.activity(current: counters, previous: baseline.counters, elapsed: elapsed)
        }
        if window.replacesBaseline { memoryBaseline = (uptime, counters) }
        let swap = memoryReader.swapUsage()
        return SystemMetrics.memory(totalBytes: total, usableBytes: memoryReader.usableBytes, pageSize: memoryReader.pageSize,
                                    pages: MemoryReader.pageCounts(info), swapTotalBytes: swap?.total, swapUsedBytes: swap?.used,
                                    pressure: SystemMetrics.pressure(raw: memoryReader.pressureLevel()), activity: activity)
    }

    private func readVolumes(uptime: Double) -> (root: DiskStats?, volumes: [VolumeStats]?) {
        if let cache = volumeCache, uptime >= cache.uptime, uptime - cache.uptime < Self.volumeRefreshInterval {
            return (cache.root, cache.volumes)
        }
        let root = VolumeReader.rootDisk()
        let volumes = volumeReader.read()
        volumeCache = (uptime, root, volumes)
        // A drive may have been attached or removed since the last look.
        diskIOReader.invalidate()
        return (root, volumes)
    }

    private func readDiskIO(uptime: Double) -> DiskIOStats? {
        let drives = diskIOReader.read()
        let stats = SystemMetrics.diskIO(drives: drives, uptime: uptime, previous: diskIOBaseline)
        if drives.isEmpty {
            diskIOBaseline = nil
        } else if SystemMetrics.deltaWindow(now: uptime, baseline: diskIOBaseline?.uptime).replacesBaseline {
            diskIOBaseline = DiskIOBaseline(uptime: uptime, drives: drives)
        }
        return stats
    }

    private func readNetwork(uptime: Double) -> NetworkStats? {
        guard let interfaces = networkReader.read() else {
            networkBaseline = nil
            return nil
        }
        let stats = SystemMetrics.network(interfaces: interfaces, uptime: uptime, previous: networkBaseline)
        if SystemMetrics.deltaWindow(now: uptime, baseline: networkBaseline?.uptime).replacesBaseline {
            networkBaseline = NetworkBaseline(uptime: uptime, interfaces: interfaces)
        }
        return stats
    }

    private static func thermalState(_ state: ProcessInfo.ThermalState) -> ThermalState {
        switch state {
        case .nominal: return .nominal
        case .fair: return .fair
        case .serious: return .serious
        case .critical: return .critical
        @unknown default: return .unknown
        }
    }
}
