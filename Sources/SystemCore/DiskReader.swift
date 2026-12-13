import Foundation
import Darwin
import IOKit

/// The struct, not the function of the same name: `[statfs]` on its own would be read as an
/// array that holds the function.
private typealias MountEntry = statfs

/// Mounted volumes from the kernel's mount table. Nothing on a volume is opened or listed:
/// getfsstat names the mounts, statfs returns block counts.
final class VolumeReader {
    /// Reused between refreshes; one entry is about 2 KB.
    private var mounts = [MountEntry](repeating: MountEntry(), count: 16)

    /// statfs("/"): the same numbers as before volumes were listed.
    static func rootDisk() -> DiskStats? {
        var info = statfs()
        guard statfs("/", &info) == 0, info.f_bsize > 0 else { return nil }
        let block = UInt64(info.f_bsize)
        return DiskStats(totalBytes: SystemMetrics.saturatingMultiply(info.f_blocks, block),
                         freeBytes: SystemMetrics.saturatingMultiply(info.f_bfree, block),
                         availableBytes: SystemMetrics.saturatingMultiply(info.f_bavail, block))
    }

    /// The root volume first, then the others by name. Nil when the mount table could not be read.
    func read() -> [VolumeStats]? {
        // MNT_NOWAIT returns the kernel's cached entries, so a stalled mount cannot block this.
        var count = getfsstat(&mounts, Int32(mounts.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        if count >= Int32(mounts.count), mounts.count < 1024 {
            // The table may be longer than the buffer: size it from the kernel's count and retry.
            let total = getfsstat(nil, 0, MNT_NOWAIT)
            guard total > 0 else { return nil }
            mounts = [MountEntry](repeating: MountEntry(), count: min(Int(total) + 8, 1024))
            count = getfsstat(&mounts, Int32(mounts.count * MemoryLayout<statfs>.stride), MNT_NOWAIT)
        }
        guard count > 0 else { return nil }
        var volumes: [VolumeStats] = []
        for index in 0..<min(Int(count), mounts.count) {
            let mountPoint = withUnsafeBytes(of: mounts[index].f_mntonname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            guard SystemMetrics.isUserVisibleVolume(mountPoint: mountPoint, flags: mounts[index].f_flags, totalBlocks: mounts[index].f_blocks) else { continue }
            // The cached entry can be minutes old; ask the file system of the few volumes kept
            // for current block counts, and fall back to the cached ones if that fails.
            var entry = statfs()
            if statfs(mountPoint, &entry) != 0 { entry = mounts[index] }
            guard entry.f_bsize > 0 else { continue }
            let isRoot = mountPoint == "/"
            guard let name = isRoot ? Self.rootVolumeName() : SystemMetrics.volumeName(mountPoint: mountPoint) else { continue }
            let block = UInt64(entry.f_bsize)
            let fileSystem = withUnsafeBytes(of: entry.f_fstypename) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
            volumes.append(VolumeStats(name: name, fileSystem: fileSystem,
                                       totalBytes: SystemMetrics.saturatingMultiply(entry.f_blocks, block),
                                       freeBytes: SystemMetrics.saturatingMultiply(entry.f_bfree, block),
                                       availableBytes: SystemMetrics.saturatingMultiply(entry.f_bavail, block),
                                       isRoot: isRoot, isRemovable: entry.f_flags & UInt32(MNT_REMOVABLE) != 0))
        }
        return volumes.sorted { $0.isRoot != $1.isRoot ? $0.isRoot : $0.name < $1.name }
    }

    /// Finder's available space and the space for work that can wait, from Foundation's volume
    /// resource values. macOS's purge service answers them: 15 to 18 ms of CPU and about 600
    /// lines in the system log per volume (M2, M5 Pro), so `SystemReader` reads them only when
    /// asked and rarely.
    static func usageCapacity(of volume: VolumeStats) -> (important: UInt64?, opportunistic: UInt64?) {
        let path = volume.isRoot ? "/" : "/Volumes/" + volume.name
        let keys: Set<URLResourceKey> = [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityForOpportunisticUsageKey]
        guard let values = try? URL(fileURLWithPath: path, isDirectory: true).resourceValues(forKeys: keys) else { return (nil, nil) }
        func bytes(_ value: Int64?) -> UInt64? { value.flatMap { $0 >= 0 ? UInt64($0) : nil } }
        return (bytes(values.volumeAvailableCapacityForImportantUsage), bytes(values.volumeAvailableCapacityForOpportunisticUsage))
    }

    /// The startup volume's name ("Macintosh HD") from the volume's own metadata; its mount
    /// point "/" does not carry it. Falls back to "/".
    private static func rootVolumeName() -> String {
        let name = try? URL(fileURLWithPath: "/", isDirectory: true).resourceValues(forKeys: [.volumeNameKey]).volumeName
        return name.flatMap { $0.isEmpty ? nil : $0 } ?? "/"
    }
}

/// Byte counters of every block-storage driver. The driver handles are kept between samples,
/// so a sample is one "Statistics" property read per drive; `invalidate()` makes the next
/// read look for drives again (call it when the set of mounted volumes may have changed).
final class DiskIOReader {
    private var drivers: [(id: UInt64, service: io_service_t)] = []
    private var resolved = false

    deinit { drivers.forEach { IOObjectRelease($0.service) } }

    func invalidate() { resolved = false }

    /// Empty when no driver publishes the allowlisted counters.
    func read() -> [DriveCounters] {
        if !resolved { resolve() }
        var drives: [DriveCounters] = []
        drives.reserveCapacity(drivers.count)
        for driver in drivers {
            guard let statistics = IORegistry.property(driver.service, "Statistics") as? [String: Any] else {
                // The drive went away: leave it out now and look for drives again next time.
                resolved = false
                continue
            }
            guard let bytes = SystemMetrics.driveByteCounters(statistics: statistics) else { continue }
            drives.append(DriveCounters(id: driver.id, bytesRead: bytes.first, bytesWritten: bytes.second))
        }
        return drives
    }

    private func resolve() {
        drivers.forEach { IOObjectRelease($0.service) }
        drivers = []
        resolved = true
        var iterator: io_iterator_t = IO_OBJECT_NULL
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        while case let service = IOIteratorNext(iterator), service != IO_OBJECT_NULL {
            // Without its registry number a drive cannot be matched to its previous sample.
            guard let id = IORegistry.entryID(service) else {
                IOObjectRelease(service)
                continue
            }
            drivers.append((id, service))
        }
    }
}
