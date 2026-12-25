import Foundation

/// A read-only, JSON-friendly sample. Missing measurements remain nil, never a fabricated zero.
public struct SystemSnapshot: Codable, Sendable {
    public let timestamp: Date
    public let cpu: CPUStats?
    public let gpu: GPUStats?
    public let memory: MemoryStats?
    /// The root volume. Refreshed at most every `SystemReader.volumeRefreshInterval` seconds.
    public let disk: DiskStats?
    public let network: NetworkStats?
    public let thermalState: ThermalState
    public let isLowPowerModeEnabled: Bool
    /// Seconds the Mac has been awake since boot (the clock stops while it sleeps).
    public let uptimeSeconds: Double
    public let limitations: [String]
    /// Seconds since boot including time asleep, so `secondsSinceBoot - uptimeSeconds` is the
    /// time spent sleeping. Nil when the continuous clock could not be read.
    public let secondsSinceBoot: Double?
    /// The root volume plus the local volumes Finder shows, root first. Same refresh rule as
    /// `disk`. Nil when the mount table could not be read.
    public let volumes: [VolumeStats]?
    /// Bytes moved by all block-storage drivers. Nil when no driver publishes statistics.
    public let diskIO: DiskIOStats?

    public init(timestamp: Date, cpu: CPUStats?, gpu: GPUStats?, memory: MemoryStats?, disk: DiskStats?, network: NetworkStats?, thermalState: ThermalState, isLowPowerModeEnabled: Bool, uptimeSeconds: Double, limitations: [String],
                secondsSinceBoot: Double? = nil, volumes: [VolumeStats]? = nil, diskIO: DiskIOStats? = nil) {
        self.timestamp = timestamp
        self.cpu = cpu
        self.gpu = gpu
        self.memory = memory
        self.disk = disk
        self.network = network
        self.thermalState = thermalState
        self.isLowPowerModeEnabled = isLowPowerModeEnabled
        self.uptimeSeconds = uptimeSeconds
        self.limitations = limitations
        self.secondsSinceBoot = secondsSinceBoot
        self.volumes = volumes
        self.diskIO = diskIO
    }
}

/// What a logical CPU is. Apple Silicon publishes it; Intel Macs and layouts the reader does
/// not recognise report `unknown` rather than a guess.
///
/// M5 chips name their fastest cores "Super". Beside them the M5 Pro and Max have performance
/// cores and no efficiency cores, the M5 has efficiency cores.
public enum CPUCoreKind: String, Codable, Sendable {
    case superCore = "super"
    case performance, efficiency, unknown

    /// The kind a performance level's name stands for (hw.perflevelN.name), nil for any other.
    init?(levelName: String?) {
        switch levelName?.lowercased() {
        case "super": self = .superCore
        case "performance": self = .performance
        case "efficiency": self = .efficiency
        default: return nil
        }
    }

    /// The kinds of a two-level chip's levels, fastest first. Levels without two different
    /// names this knows are performance and efficiency cores, as on every chip before the M5.
    public static func ofLevels(names: [String?]) -> [CPUCoreKind] {
        let named = names.prefix(2).compactMap { CPUCoreKind(levelName: $0) }
        guard named.count == 2, named[0] != named[1] else { return [.performance, .efficiency] }
        return named
    }
}

public struct CPUCoreStats: Codable, Sendable, Equatable, Identifiable {
    /// The kernel's CPU number, 0-based. Stable for the life of the process.
    public let index: Int
    public let kind: CPUCoreKind
    /// Busy share of this core's tick delta, 0...100. Nil under the same rules as
    /// `CPUStats.usagePercent`, and for a core whose counters did not advance.
    public let usagePercent: Double?

    public var id: Int { index }

    public init(index: Int, kind: CPUCoreKind, usagePercent: Double?) {
        self.index = index
        self.kind = kind
        self.usagePercent = usagePercent
    }
}

public struct CPUStats: Codable, Sendable {
    public let logicalCoreCount: Int
    public let physicalCoreCount: Int?
    /// Aggregate busy tick delta / total tick delta, in 0...100, not a load average.
    /// Nil until there are two valid samples after creation or resetBaselines(), and for a
    /// sample taken less than `SystemReader.minimumDeltaInterval` after its baseline.
    public let usagePercent: Double?
    /// Runnable / uninterruptible task counts. These are not utilization percentages.
    public let loadAverage1: Double?
    public let loadAverage5: Double?
    public let loadAverage15: Double?
    /// One entry per logical CPU in kernel order. Nil when the per-core read failed; the
    /// aggregate above can still be present then.
    public let cores: [CPUCoreStats]?
    /// Logical CPUs of each kind. Nil when the layout is unknown (Intel).
    public let performanceCoreCount: Int?
    public let efficiencyCoreCount: Int?
    /// Nil also on a chip that has none.
    public let superCoreCount: Int?

    public init(logicalCoreCount: Int, physicalCoreCount: Int?, usagePercent: Double?, loadAverage1: Double?, loadAverage5: Double?, loadAverage15: Double?,
                cores: [CPUCoreStats]? = nil, performanceCoreCount: Int? = nil, efficiencyCoreCount: Int? = nil, superCoreCount: Int? = nil) {
        self.logicalCoreCount = logicalCoreCount
        self.physicalCoreCount = physicalCoreCount
        self.usagePercent = usagePercent
        self.loadAverage1 = loadAverage1
        self.loadAverage5 = loadAverage5
        self.loadAverage15 = loadAverage15
        self.cores = cores
        self.performanceCoreCount = performanceCoreCount
        self.efficiencyCoreCount = efficiencyCoreCount
        self.superCoreCount = superCoreCount
    }
}

/// One accelerator. Name, core count and every statistic come from the same registry entry,
/// so one GPU's numbers are never shown under another GPU's name.
public struct GPUStats: Codable, Sendable {
    /// The accelerator's registry "model" string, e.g. "Apple M2". No device identifier is read.
    public let name: String?
    /// A recognized IOAccelerator PerformanceStatistics percentage, or nil if not exposed.
    public let utilizationPercent: Double?
    /// "gpu-core-count" of the accelerator (Apple Silicon). Nil when not published.
    public let coreCount: Int?
    /// Driver-reported memory currently in use by GPU resources, in bytes
    /// ("In use system memory"; on drivers with dedicated memory, "vramUsedBytes").
    public let memoryInUseBytes: UInt64?
    /// Driver-reported memory allocated for GPU resources, in bytes ("Alloc system memory").
    /// On Apple Silicon this is shared system RAM, already part of the memory figures.
    public let memoryAllocatedBytes: UInt64?

    public init(name: String?, utilizationPercent: Double?, coreCount: Int? = nil, memoryInUseBytes: UInt64? = nil, memoryAllocatedBytes: UInt64? = nil) {
        self.name = name
        self.utilizationPercent = utilizationPercent
        self.coreCount = coreCount
        self.memoryInUseBytes = memoryInUseBytes
        self.memoryAllocatedBytes = memoryAllocatedBytes
    }
}

public enum MemoryPressure: String, Codable, Sendable {
    case normal, warning, critical, unknown
}

/// Activity Monitor's split of physical memory, in bytes. The five parts add up to the RAM
/// the kernel manages (`usableBytes`), which is less than the installed RAM: firmware and
/// boot-time reservations are never handed to the VM and are neither "used" nor "free".
public struct MemoryComposition: Codable, Sendable, Equatable {
    /// hw.memsize_usable. Nil when the kernel does not publish it.
    public let usableBytes: UInt64?
    /// Anonymous pages minus purgeable pages: memory owned by processes ("App Memory").
    public let appBytes: UInt64
    /// Pages that cannot be paged out ("Wired Memory").
    public let wiredBytes: UInt64
    /// Physical RAM occupied by the compressor ("Compressed"), not the size of what it holds.
    public let compressedBytes: UInt64
    /// File-backed pages plus purgeable pages ("Cached Files"): reclaimable on demand.
    public let cachedFilesBytes: UInt64
    /// Free pages minus speculative pages, which the kernel also counts as file-backed.
    /// This is `vm_stat`'s "Pages free".
    public let freeBytes: UInt64

    /// app + wired + compressed + cached files + free, saturating.
    public var sumBytes: UInt64 {
        [wiredBytes, compressedBytes, cachedFilesBytes, freeBytes].reduce(appBytes) { SystemMetrics.saturatingAdd($0, $1) }
    }

    public init(usableBytes: UInt64?, appBytes: UInt64, wiredBytes: UInt64, compressedBytes: UInt64, cachedFilesBytes: UInt64, freeBytes: UInt64) {
        self.usableBytes = usableBytes
        self.appBytes = appBytes
        self.wiredBytes = wiredBytes
        self.compressedBytes = compressedBytes
        self.cachedFilesBytes = cachedFilesBytes
        self.freeBytes = freeBytes
    }
}

/// Paging activity between two samples, in pages per second (`MemoryStats.pageSizeBytes`
/// converts to bytes). All zero on an idle Mac; sustained swap-outs or decompressions mean
/// memory is short.
public struct MemoryActivity: Codable, Sendable, Equatable {
    /// Pages read from files.
    public let pageInsPerSecond: Double
    /// Pages written back to files.
    public let pageOutsPerSecond: Double
    /// Pages read back from swap.
    public let swapInsPerSecond: Double
    /// Pages written to swap.
    public let swapOutsPerSecond: Double
    public let compressionsPerSecond: Double
    public let decompressionsPerSecond: Double
    public let intervalSeconds: Double

    public init(pageInsPerSecond: Double, pageOutsPerSecond: Double, swapInsPerSecond: Double, swapOutsPerSecond: Double, compressionsPerSecond: Double, decompressionsPerSecond: Double, intervalSeconds: Double) {
        self.pageInsPerSecond = pageInsPerSecond
        self.pageOutsPerSecond = pageOutsPerSecond
        self.swapInsPerSecond = swapInsPerSecond
        self.swapOutsPerSecond = swapOutsPerSecond
        self.compressionsPerSecond = compressionsPerSecond
        self.decompressionsPerSecond = decompressionsPerSecond
        self.intervalSeconds = intervalSeconds
    }
}

public struct MemoryStats: Codable, Sendable {
    public let totalBytes: UInt64
    /// Estimated app resident + wired + compressed memory, capped at physical RAM.
    /// app resident pages = max(internal_page_count - purgeable_count, 0).
    public let usedBytes: UInt64
    /// totalBytes - usedBytes. A reclaimable estimate, not a promise that allocation will succeed.
    public let availableBytes: UInt64
    /// Physical bytes occupied by the compressor, not uncompressed logical size.
    public let compressedBytes: UInt64
    public let swapUsedBytes: UInt64?
    /// Raw kernel memory-pressure level, not a ratio derived from used RAM.
    public let pressure: MemoryPressure
    /// The five-way split. `usedBytes` equals its app + wired + compressed parts.
    public let composition: MemoryComposition?
    /// Size of the swap files currently allocated; it grows and shrinks, and is 0 with no swap file.
    public let swapTotalBytes: UInt64?
    /// Uncompressed size of everything the compressor holds, in RAM or in swap, so it can
    /// exceed physical RAM. `compressionRatio` relates it to what it takes up in both places.
    public let compressorLogicalBytes: UInt64?
    /// Nil until there are two samples at least `SystemReader.minimumDeltaInterval` apart.
    public let activity: MemoryActivity?
    /// Kernel page size in bytes (16384 on Apple Silicon, 4096 on Intel).
    public let pageSizeBytes: UInt64?

    /// Used over total in 0...100 (used is capped at total); nil for a total of zero.
    public var usedPercent: Double? {
        totalBytes > 0 ? min(Double(usedBytes) / Double(totalBytes) * 100, 100) : nil
    }

    /// Logical bytes stored per byte they take up compressed; nil when the compressor is empty.
    /// The logical size counts what was swapped out too, and swap holds it compressed, so the
    /// swap in use counts with the compressor's RAM: without it a swapping Mac would seem to
    /// compress several times better than it does.
    public var compressionRatio: Double? {
        guard let logical = compressorLogicalBytes, compressedBytes > 0 else { return nil }
        return Double(logical) / (Double(compressedBytes) + Double(swapUsedBytes ?? 0))
    }

    public init(totalBytes: UInt64, usedBytes: UInt64, availableBytes: UInt64, compressedBytes: UInt64, swapUsedBytes: UInt64?, pressure: MemoryPressure,
                composition: MemoryComposition? = nil, swapTotalBytes: UInt64? = nil, compressorLogicalBytes: UInt64? = nil, activity: MemoryActivity? = nil, pageSizeBytes: UInt64? = nil) {
        self.totalBytes = totalBytes
        self.usedBytes = usedBytes
        self.availableBytes = availableBytes
        self.compressedBytes = compressedBytes
        self.swapUsedBytes = swapUsedBytes
        self.pressure = pressure
        self.composition = composition
        self.swapTotalBytes = swapTotalBytes
        self.compressorLogicalBytes = compressorLogicalBytes
        self.activity = activity
        self.pageSizeBytes = pageSizeBytes
    }
}

public struct DiskStats: Codable, Sendable {
    /// statfs("/") filesystem capacity. APFS volumes may share this capacity.
    public let totalBytes: UInt64
    /// All free blocks, including blocks reserved by the filesystem.
    public let freeBytes: UInt64
    /// Blocks available to unprivileged callers, excluding reserved blocks.
    public let availableBytes: UInt64

    public init(totalBytes: UInt64, freeBytes: UInt64, availableBytes: UInt64) {
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
        self.availableBytes = availableBytes
    }
}

/// One mounted volume, from the mount table and statfs only: nothing on the volume is listed
/// or opened. Only the root volume and local volumes mounted directly under /Volumes that
/// Finder shows are reported; network shares and hidden system volumes are not.
public struct VolumeStats: Codable, Sendable, Equatable, Identifiable {
    /// The volume's name: the last component of its mount point, or the root volume's own name.
    /// Text the user chose (a renamed startup disk, an external drive) or a mounted disk
    /// image's name, as Finder shows it: the one piece of free text in a system snapshot, so
    /// anything that shares a snapshot should say that volume names are in it.
    public let name: String
    /// File-system type as the kernel names it: apfs, hfs, exfat, msdos, ...
    public let fileSystem: String
    public let totalBytes: UInt64
    /// All free blocks, including blocks reserved by the filesystem.
    public let freeBytes: UInt64
    /// Blocks available to unprivileged callers; what `df` shows. Excludes purgeable space,
    /// so it can be lower than Finder's figure.
    public let availableBytes: UInt64
    public let isRoot: Bool
    /// The kernel's "removable" mount flag, which it sets for volumes on external or
    /// removable drives. False for the internal drive and for disk images.
    public let isRemovable: Bool
    /// What Finder calls available: free space plus what macOS can purge to make room for
    /// important work (Foundation's volumeAvailableCapacityForImportantUsage). Less
    /// `availableBytes`, it is the purgeable space. Nil unless the reader was asked for it
    /// (`SystemReader(volumeUsageCapacity: true)`) and the volume answered.
    public let importantUsageAvailableBytes: UInt64?
    /// Space for work that can wait (volumeAvailableCapacityForOpportunisticUsage). macOS keeps
    /// a reserve, so it can be below `availableBytes`. Same rule as above.
    public let opportunisticUsageAvailableBytes: UInt64?

    /// Unique among the volumes of one snapshot.
    public var id: String { isRoot ? "/" : name }

    public init(name: String, fileSystem: String, totalBytes: UInt64, freeBytes: UInt64, availableBytes: UInt64, isRoot: Bool, isRemovable: Bool,
                importantUsageAvailableBytes: UInt64? = nil, opportunisticUsageAvailableBytes: UInt64? = nil) {
        self.name = name
        self.fileSystem = fileSystem
        self.totalBytes = totalBytes
        self.freeBytes = freeBytes
        self.availableBytes = availableBytes
        self.isRoot = isRoot
        self.isRemovable = isRemovable
        self.importantUsageAvailableBytes = importantUsageAvailableBytes
        self.opportunisticUsageAvailableBytes = opportunisticUsageAvailableBytes
    }

    /// The same volume with its two usage capacities.
    func withUsageCapacity(important: UInt64?, opportunistic: UInt64?) -> VolumeStats {
        VolumeStats(name: name, fileSystem: fileSystem, totalBytes: totalBytes, freeBytes: freeBytes, availableBytes: availableBytes,
                    isRoot: isRoot, isRemovable: isRemovable, importantUsageAvailableBytes: important,
                    opportunisticUsageAvailableBytes: opportunistic)
    }
}

/// System-wide disk traffic from the block-storage drivers' own statistics. Counters are per
/// drive, not per volume, and start at 0 when a drive attaches. A mounted disk image is a
/// drive of its own, so its traffic is counted in addition to the drive that stores the image.
public struct DiskIOStats: Codable, Sendable, Equatable {
    /// Cumulative bytes over the drives attached right now.
    public let readBytes: UInt64
    public let writtenBytes: UInt64
    /// Summed over the drives present in both samples. Nil without a baseline at least
    /// `SystemReader.minimumDeltaInterval` old.
    public let readBytesPerSecond: Double?
    public let writeBytesPerSecond: Double?
    public let intervalSeconds: Double?

    public init(readBytes: UInt64, writtenBytes: UInt64, readBytesPerSecond: Double?, writeBytesPerSecond: Double?, intervalSeconds: Double?) {
        self.readBytes = readBytes
        self.writtenBytes = writtenBytes
        self.readBytesPerSecond = readBytesPerSecond
        self.writeBytesPerSecond = writeBytesPerSecond
        self.intervalSeconds = intervalSeconds
    }
}

/// How an interface connects, from its media type. `other` covers interfaces without media
/// information.
public enum NetworkInterfaceKind: String, Codable, Sendable {
    case wifi, ethernet, other
}

/// One of the interfaces counted in `NetworkStats`. No address of any kind is read.
public struct NetworkInterfaceStats: Codable, Sendable, Equatable, Identifiable {
    /// BSD name, e.g. "en0".
    public let name: String
    public let kind: NetworkInterfaceKind
    /// Cumulative since the interface was created, 64-bit (from the interface MIB, like
    /// `netstat -ib`).
    public let receivedBytes: UInt64
    public let sentBytes: UInt64
    /// Nil when the interface was not in the previous sample, when there is no window (see
    /// `NetworkStats.intervalSeconds`), or, per direction, when that counter went backwards.
    public let downloadBytesPerSecond: Double?
    public let uploadBytesPerSecond: Double?

    public var id: String { name }

    public init(name: String, kind: NetworkInterfaceKind, receivedBytes: UInt64, sentBytes: UInt64, downloadBytesPerSecond: Double?, uploadBytesPerSecond: Double?) {
        self.name = name
        self.kind = kind
        self.receivedBytes = receivedBytes
        self.sentBytes = sentBytes
        self.downloadBytesPerSecond = downloadBytesPerSecond
        self.uploadBytesPerSecond = uploadBytesPerSecond
    }
}

public struct NetworkStats: Codable, Sendable {
    /// Cumulative counters from eligible active physical interfaces, not Internet billing totals.
    public let receivedBytes: UInt64
    public let sentBytes: UInt64
    /// Sum of the per-interface deltas over the interfaces present in this and the previous
    /// sample, so an interface appearing or disappearing does not interrupt the rate. Nil
    /// without a baseline at least `SystemReader.minimumDeltaInterval` old, when no interface
    /// is in both samples, and, for that direction only, when the counter of an interface in
    /// both samples went backwards (it was reset): a partial sum would understate the rate.
    public let downloadBytesPerSecond: Double?
    public let uploadBytesPerSecond: Double?
    public let intervalSeconds: Double?
    /// The interfaces behind the totals, ordered by name (en0, en1, ...). An interface that is
    /// up but unused (a spare Thunderbolt port) is listed with zero counters.
    public let interfaces: [NetworkInterfaceStats]?

    public init(receivedBytes: UInt64, sentBytes: UInt64, downloadBytesPerSecond: Double?, uploadBytesPerSecond: Double?, intervalSeconds: Double?,
                interfaces: [NetworkInterfaceStats]? = nil) {
        self.receivedBytes = receivedBytes
        self.sentBytes = sentBytes
        self.downloadBytesPerSecond = downloadBytesPerSecond
        self.uploadBytesPerSecond = uploadBytesPerSecond
        self.intervalSeconds = intervalSeconds
        self.interfaces = interfaces
    }
}

public enum ThermalState: String, Codable, Sendable {
    case nominal, fair, serious, critical, unknown
}
