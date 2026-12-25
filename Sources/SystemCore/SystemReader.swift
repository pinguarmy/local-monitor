import Foundation
import Darwin

/// Which parts of a `SystemSnapshot` one `SystemReader.read(parts:)` reads. A part that is
/// not read is nil in the snapshot (`disk` and `volumes` for `.volumes`) and leaves its
/// baseline alone, so the next read that includes it measures from the last time it was read.
public struct SystemReadParts: OptionSet, Sendable, Hashable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    /// Total and per-core CPU ticks and the load averages.
    public static let cpu = SystemReadParts(rawValue: 1 << 0)
    /// The accelerator's statistics property (about 20-45 µs on an M2).
    public static let gpu = SystemReadParts(rawValue: 1 << 1)
    /// Mach memory statistics, swap and pressure.
    public static let memory = SystemReadParts(rawValue: 1 << 2)
    /// statfs of the root volume and the mounted local volumes (cached for 10 s).
    public static let volumes = SystemReadParts(rawValue: 1 << 3)
    /// The block storage drivers' byte counters.
    public static let diskIO = SystemReadParts(rawValue: 1 << 4)
    /// The counted interfaces' byte counters.
    public static let network = SystemReadParts(rawValue: 1 << 5)

    public static let all: SystemReadParts = [.cpu, .gpu, .memory, .volumes, .diskIO, .network]
    /// What a recorder reads while nothing is on screen: counters and statistics only, each
    /// a few kernel or registry calls. Volume capacity feeds no chart and is left out.
    public static let background: SystemReadParts = [.cpu, .gpu, .memory, .diskIO, .network]
    /// The parts measured against the previous read (CPU usage, memory activity, disk and
    /// network rates): `SystemReader.resetBaselines(_:)` resets their baselines.
    public static let deltas: SystemReadParts = [.cpu, .memory, .diskIO, .network]
}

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

    /// Reads without `.volumes` look for attached or removed drives this often, in seconds;
    /// a full read does it on every volume refresh. A drive that disappears is noticed on the
    /// next read either way.
    public static let backgroundDriveRefreshInterval: TimeInterval = 60

    /// With `init(volumeUsageCapacity: true)`, how often, in seconds, each volume's important
    /// and opportunistic usage capacity is asked again (see `VolumeStats`). Each answer costs
    /// about 15 ms of CPU and fills the system log, so it is kept far longer than the volume list.
    public static let usageCapacityRefreshInterval: TimeInterval = 300

    /// Method notes that apply to every sample. Built once; every snapshot shares this array.
    public static let limitations: [String] = [
        "CPU usage is the busy share of the Mach tick delta between two samples at least 0.1 s apart: the first sample after creation or resetBaselines(), and a sample taken sooner than that after its baseline, has no percentage. Per-core rows use the kernel's CPU numbers; core kinds come from the device tree on Apple Silicon and are unknown elsewhere. The 1/5/15-minute load averages are not percentages.",
        "Memory used = max(anonymous resident pages - purgeable pages, 0) + wired + compressor pages; available = total - used, a reclaimable estimate. The composition (app, wired, compressed, cached files, free) adds up to the RAM the kernel manages, which is less than the installed RAM. Pressure is read separately from the kernel, not derived from the used ratio.",
        "GPU name, core count, utilization and memory are allowlisted values of one IOAccelerator registry entry; the driver does not document the utilization counter's sampling window, and values it does not publish are omitted. sudo, powermetrics, Metal and the SMC are not used.",
        "Disk capacity comes from statfs and is refreshed at most every 10 seconds; APFS volumes share space. Volumes are the root volume and local volumes mounted under /Volumes that Finder shows. No directories are scanned and no file sizes are computed. Disk I/O sums the byte counters of all block-storage drivers, so a mounted disk image counts in addition to the drive that stores it.",
        "Network totals count only active physical enN interfaces, deduplicated by interface index; loopback, VPN, bridge, AWDL and other overlay interfaces are excluded. Byte counters are the 64-bit counters of the interface MIB. Rates add up the counter deltas of the interfaces present in both samples; a direction in which one of them was reset has no rate in that sample. They are not internet billing totals."
    ]

    private let host: host_t
    private let physicalCoreCount: Int?
    /// The CPU tick and network counter baselines (DeltaSamplers.swift).
    private let cpuSampler: CPUTickSampler
    private let networkSampler = NetworkRateSampler()
    private let memoryReader = MemoryReader()
    private let gpuReader = GPUReader()
    private let volumeReader = VolumeReader()
    private let diskIOReader = DiskIOReader()

    private var memoryBaseline: (uptime: Double, counters: VMActivityCounters)?
    private var diskIOBaseline: DiskIOBaseline?
    private var volumeCache: (uptime: Double, root: DiskStats?, volumes: [VolumeStats]?)?
    private var drivesRefreshedAt: Double?
    private let readsUsageCapacity: Bool
    private var usageCapacity: (uptime: Double, values: [String: (important: UInt64?, opportunistic: UInt64?, available: UInt64)])?

    /// `volumeUsageCapacity` adds Finder's available space and the space for deferrable work to
    /// every volume (`VolumeStats.importantUsageAvailableBytes`); off by default for its cost.
    public init(volumeUsageCapacity: Bool = false) {
        readsUsageCapacity = volumeUsageCapacity
        host = mach_host_self()
        cpuSampler = CPUTickSampler.forThisMac()
        physicalCoreCount = Sysctl.int32("hw.physicalcpu").flatMap { $0 > 0 ? Int($0) : nil }
    }

    deinit {
        mach_port_deallocate(mach_task_self_, host)
    }

    /// Call before sampling resumes after a pause, and for a part that was left out of the
    /// reads for a while (its baseline is as old as its last read). The next CPU percentages
    /// and rates (network, disk I/O, memory activity) of `parts` will be nil until the
    /// following read. Disk capacity is not a delta and keeps its refresh schedule.
    public func resetBaselines(_ parts: SystemReadParts = .all) {
        if parts.contains(.cpu) { cpuSampler.reset() }
        if parts.contains(.memory) { memoryBaseline = nil }
        if parts.contains(.network) { networkSampler.reset() }
        if parts.contains(.diskIO) { diskIOBaseline = nil }
    }

    public func read() -> SystemSnapshot {
        read(parts: .all)
    }

    /// Reads only `parts`; the others are nil in the snapshot and keep their baselines.
    public func read(parts: SystemReadParts) -> SystemSnapshot {
        let timestamp = Date()
        let process = ProcessInfo.processInfo
        let uptime = process.systemUptime
        let cpu = parts.contains(.cpu) ? readCPU(uptime: uptime) : nil
        let gpu = parts.contains(.gpu) ? gpuReader.read(uptime: uptime) : nil
        let memory = parts.contains(.memory) ? readMemory(uptime: uptime) : nil
        let storage: (root: DiskStats?, volumes: [VolumeStats]?) = parts.contains(.volumes) ? readVolumes(uptime: uptime) : (nil, nil)
        if !parts.contains(.volumes), parts.contains(.diskIO) {
            // The first read resolves the drives by itself; from then on they are looked for
            // again now and then.
            if drivesRefreshedAt == nil {
                drivesRefreshedAt = uptime
            } else if Self.refreshesDrives(now: uptime, lastRefresh: drivesRefreshedAt) {
                drivesRefreshedAt = uptime
                diskIOReader.invalidate()
            }
        }
        let diskIO = parts.contains(.diskIO) ? readDiskIO(uptime: uptime) : nil
        let network = parts.contains(.network) ? readNetwork(uptime: uptime) : nil
        // The continuous clock keeps counting while the Mac sleeps; systemUptime does not.
        let sinceBoot = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        return SystemSnapshot(timestamp: timestamp, cpu: cpu, gpu: gpu, memory: memory, disk: storage.root, network: network,
                              thermalState: Self.thermalState(process.thermalState), isLowPowerModeEnabled: process.isLowPowerModeEnabled,
                              uptimeSeconds: uptime, limitations: Self.limitations,
                              secondsSinceBoot: sinceBoot > 0 ? Double(sinceBoot) / 1_000_000_000 : nil,
                              volumes: storage.volumes, diskIO: diskIO)
    }

    private func readCPU(uptime: Double) -> CPUStats {
        let measurement = cpuSampler.read(host: host, uptime: uptime)
        var averages = [Double](repeating: 0, count: 3)
        let loadCount = getloadavg(&averages, 3)
        return CPUStats(logicalCoreCount: cpuSampler.logicalCoreCount, physicalCoreCount: physicalCoreCount,
                        usagePercent: measurement.usagePercent,
                        loadAverage1: loadCount >= 1 ? averages[0] : nil,
                        loadAverage5: loadCount >= 2 ? averages[1] : nil,
                        loadAverage15: loadCount >= 3 ? averages[2] : nil,
                        cores: measurement.cores, performanceCoreCount: cpuSampler.performanceCoreCount,
                        efficiencyCoreCount: cpuSampler.efficiencyCoreCount, superCoreCount: cpuSampler.superCoreCount)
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
        var volumes = volumeReader.read()
        if readsUsageCapacity, let listed = volumes { volumes = withUsageCapacity(listed, uptime: uptime) }
        volumeCache = (uptime, root, volumes)
        // A drive may have been attached or removed since the last look.
        diskIOReader.invalidate()
        drivesRefreshedAt = uptime
        return (root, volumes)
    }

    /// The volumes with their usage capacities, asked again after `usageCapacityRefreshInterval`
    /// or when a volume was not there the last time. In between they follow the space available
    /// now, so what is purgeable (their difference) does not move with every download.
    private func withUsageCapacity(_ volumes: [VolumeStats], uptime: Double) -> [VolumeStats] {
        var values = usageCapacity?.values ?? [:]
        let fresh = usageCapacity.map { uptime >= $0.uptime && uptime - $0.uptime < Self.usageCapacityRefreshInterval } ?? false
        if !fresh || volumes.contains(where: { values[$0.id] == nil }) {
            values = [:]
            for volume in volumes {
                let capacity = VolumeReader.usageCapacity(of: volume)
                values[volume.id] = (capacity.important, capacity.opportunistic, volume.availableBytes)
            }
            usageCapacity = (uptime, values)
        }
        return volumes.map { volume in
            guard let value = values[volume.id] else { return volume }
            func now(_ capacity: UInt64?) -> UInt64? {
                capacity.map { SystemMetrics.shifted($0, from: value.available, to: volume.availableBytes) }
            }
            return volume.withUsageCapacity(important: now(value.important), opportunistic: now(value.opportunistic))
        }
    }

    /// Whether a read without volumes looks for drives again: never looked (nil), or
    /// `backgroundDriveRefreshInterval` since the last look, or a clock that went backwards.
    static func refreshesDrives(now: Double, lastRefresh: Double?) -> Bool {
        guard let lastRefresh else { return false }
        return !(now >= lastRefresh) || now - lastRefresh >= backgroundDriveRefreshInterval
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
        networkSampler.read(uptime: uptime)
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
