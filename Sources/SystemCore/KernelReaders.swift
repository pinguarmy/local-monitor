import Foundation
import Darwin
import IOKit

// The native reads behind SystemReader and SystemLoadReader that need no state beyond
// constants: sysctl, Mach host statistics and the CPU topology. Every decision about the
// values lives in SystemMetrics so it can be tested without a kernel.

/// sysctl by name for values read once, by pre-resolved MIB for values read on every sample
/// (resolving a name costs more than the read itself).
enum Sysctl {
    static func int32(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, size == MemoryLayout<Int32>.size else { return nil }
        return value
    }

    static func uint64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, size == MemoryLayout<UInt64>.size else { return nil }
        return value
    }

    /// Nil when the kernel does not know the name (for example hw.perflevel* on Intel).
    static func mib(_ name: String) -> [Int32]? {
        var mib = [Int32](repeating: 0, count: Int(CTL_MAXNAME))
        var length = mib.count
        guard sysctlnametomib(name, &mib, &length) == 0, length > 0, length <= mib.count else { return nil }
        return Array(mib.prefix(length))
    }

    /// Fills `value` and returns true only when the kernel wrote exactly `MemoryLayout<T>.size` bytes.
    static func read<T>(mib: [Int32], into value: inout T) -> Bool {
        let expected = MemoryLayout<T>.size
        var size = expected
        let status = mib.withUnsafeBufferPointer { name in
            // sysctl does not modify the name; the parameter is only declared mutable.
            withUnsafeMutablePointer(to: &value) { sysctl(UnsafeMutablePointer(mutating: name.baseAddress), u_int(name.count), $0, &size, nil, 0) }
        }
        return status == 0 && size == expected
    }
}

/// Mach host statistics and the constants around them. The reads are static; the instance
/// only holds what never changes while the Mac is up, and the MIBs of the two sysctls that
/// are read with every full memory sample.
final class MemoryReader {
    /// hw.memsize: installed RAM.
    let totalBytes: UInt64?
    /// hw.memsize_usable: RAM the kernel manages. Absent on some systems.
    let usableBytes: UInt64?
    /// The kernel's page size, which is what vm_statistics64 counts in (also for a translated process).
    let pageSize: UInt64
    private lazy var swapMIB = Sysctl.mib("vm.swapusage")
    private lazy var pressureMIB = Sysctl.mib("kern.memorystatus_vm_pressure_level")

    init() {
        totalBytes = Sysctl.uint64("hw.memsize").flatMap { $0 > 0 ? $0 : nil }
        usableBytes = Sysctl.uint64("hw.memsize_usable").flatMap { $0 > 0 ? $0 : nil }
        pageSize = UInt64(vm_kernel_page_size)
    }

    static func statistics(host: host_t) -> vm_statistics64_data_t? {
        var info = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        return result == KERN_SUCCESS ? info : nil
    }

    static func pageCounts(_ info: vm_statistics64_data_t) -> VMPageCounts {
        VMPageCounts(internalPages: UInt64(info.internal_page_count), externalPages: UInt64(info.external_page_count),
                     purgeablePages: UInt64(info.purgeable_count), wiredPages: UInt64(info.wire_count),
                     compressorPages: UInt64(info.compressor_page_count), freePages: UInt64(info.free_count),
                     speculativePages: UInt64(info.speculative_count),
                     uncompressedPagesInCompressor: info.total_uncompressed_pages_in_compressor)
    }

    static func activityCounters(_ info: vm_statistics64_data_t) -> VMActivityCounters {
        VMActivityCounters(pageIns: info.pageins, pageOuts: info.pageouts, swapIns: info.swapins, swapOuts: info.swapouts,
                           compressions: info.compressions, decompressions: info.decompressions)
    }

    /// The menu bar path: one Mach call, no sysctl. Nil when the read or a constant is unavailable.
    func usedAndTotalBytes(host: host_t) -> (used: UInt64, total: UInt64)? {
        guard let total = totalBytes, pageSize > 0, let info = Self.statistics(host: host) else { return nil }
        let used = SystemMetrics.usedBytes(totalBytes: total, pageSize: pageSize, internalPages: UInt64(info.internal_page_count),
                                           purgeablePages: UInt64(info.purgeable_count), wiredPages: UInt64(info.wire_count),
                                           compressorPages: UInt64(info.compressor_page_count))
        return (used, total)
    }

    func swapUsage() -> (total: UInt64, used: UInt64)? {
        guard let mib = swapMIB else { return nil }
        var swap = xsw_usage()
        guard Sysctl.read(mib: mib, into: &swap) else { return nil }
        return (swap.xsu_total, swap.xsu_used)
    }

    func pressureLevel() -> Int32? {
        guard let mib = pressureMIB else { return nil }
        var level: Int32 = 0
        return Sysctl.read(mib: mib, into: &level) ? level : nil
    }
}

enum CPUReader {
    /// Host-wide ticks: the cheapest CPU read there is. The kernel rate-limits this call for
    /// ordinary apps and answers from a cache when it is made more than a few times a second,
    /// so a burst of reads can see unchanged counters (no percentage for that sample).
    static func aggregateTicks(host: host_t) -> CPUTicks? {
        var info = host_cpu_load_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard result == KERN_SUCCESS else { return nil }
        return CPUTicks(user: info.cpu_ticks.0, system: info.cpu_ticks.1, idle: info.cpu_ticks.2, nice: info.cpu_ticks.3)
    }

    /// One entry per logical CPU; the array index is the kernel's CPU number. Their sum is the
    /// host-wide counter, so this one call serves the aggregate too, and it is never cached.
    static func perCoreTicks(host: host_t) -> [CPUTicks]? {
        var cpuCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cpuCount, &info, &infoCount) == KERN_SUCCESS, let info else { return nil }
        // The kernel maps a fresh array into this process on every call; it leaks unless released.
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(UInt(bitPattern: info)), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride))
        }
        let states = Int(CPU_STATE_MAX)
        guard cpuCount > 0, cpuCount <= 4096, Int(infoCount) >= Int(cpuCount) * states else { return nil }
        var cores: [CPUTicks] = []
        cores.reserveCapacity(Int(cpuCount))
        for cpu in 0..<Int(cpuCount) {
            let base = cpu * states
            cores.append(CPUTicks(user: UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                                  system: UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                                  idle: UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                                  nice: UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)])))
        }
        return cores
    }

    /// The kind of each logical CPU, by kernel CPU number. Read once: the device tree first
    /// (Apple Silicon names each CPU's cluster there), then the performance-level sysctls.
    /// Nil on Intel and on any layout neither source describes completely.
    static func coreKinds(logicalCount: Int) -> [CPUCoreKind]? {
        if let kinds = coreKindsFromDeviceTree(logicalCount: logicalCount) { return kinds }
        return SystemMetrics.coreKinds(performanceLevelCPUs: performanceLevelCPUs(), logicalCount: logicalCount)
    }

    /// hw.perflevelN.logicalcpu for each level, fastest first. Empty where the keys do not exist.
    static func performanceLevelCPUs() -> [Int] {
        guard let levels = Sysctl.int32("hw.nperflevels"), levels > 0, levels <= 8 else { return [] }
        var result: [Int] = []
        for level in 0..<Int(levels) {
            guard let cpus = Sysctl.int32("hw.perflevel\(level).logicalcpu"), cpus > 0 else { return [] }
            result.append(Int(cpus))
        }
        return result
    }

    /// IODeviceTree:/cpus/cpuN carries "cluster-type" and "logical-cpu-id"; only those two
    /// properties are read.
    private static func coreKindsFromDeviceTree(logicalCount: Int) -> [CPUCoreKind]? {
        guard logicalCount > 0 else { return nil }
        let cpus = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/cpus")
        guard cpus != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(cpus) }
        var iterator: io_iterator_t = IO_OBJECT_NULL
        guard IORegistryEntryGetChildIterator(cpus, kIODeviceTreePlane, &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var entries: [(index: Int, kind: CPUCoreKind)] = []
        while case let child = IOIteratorNext(iterator), child != IO_OBJECT_NULL {
            defer { IOObjectRelease(child) }
            guard let kind = SystemMetrics.coreKind(clusterType: IORegistry.property(child, "cluster-type")),
                  let index = SystemMetrics.cpuIndex(IORegistry.property(child, "logical-cpu-id")) else { return nil }
            entries.append((index, kind))
        }
        return SystemMetrics.coreKinds(entries: entries, logicalCount: logicalCount)
    }
}

enum IORegistry {
    /// One named property of one registry entry. The registry is never dumped or enumerated.
    static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// The registry's own number for an entry. Used only to tell entries apart between two
    /// samples and to order them; never published.
    static func entryID(_ entry: io_registry_entry_t) -> UInt64? {
        var id: UInt64 = 0
        return IORegistryEntryGetRegistryEntryID(entry, &id) == KERN_SUCCESS ? id : nil
    }
}
