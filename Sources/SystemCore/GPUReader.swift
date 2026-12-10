import Foundation
import Darwin
import IOKit

/// GPU name, core count, utilization and memory from the IORegistry alone. No Metal device is
/// created: asking Metal for the default device costs about 14 ms and 1.8 MB at first use and
/// wakes the discrete GPU on dual-GPU Macs, all for a display name the registry already has.
///
/// The accelerator is looked up once and its registry handle kept, so a sample is a single
/// property read. Everything reported comes from that one entry. Not thread-safe.
final class GPUReader {
    /// How long to wait before looking for accelerators again while the kept one publishes no
    /// statistics (it may have been unplugged, or the driver may simply not publish any).
    static let rematchInterval: Double = 10

    private var service: io_service_t = IO_OBJECT_NULL
    private var name: String?
    private var coreCount: Int?
    private var resolvedAt: Double?

    deinit {
        if service != IO_OBJECT_NULL { IOObjectRelease(service) }
    }

    /// Nil when the Mac has no IOAccelerator at all.
    func read(uptime: Double) -> GPUStats? {
        if resolvedAt == nil { resolve(uptime: uptime) }
        guard service != IO_OBJECT_NULL else {
            // No accelerator yet (or none any more): look again now and then.
            if let last = resolvedAt, !(uptime - last < Self.rematchInterval) { resolvedAt = nil }
            return nil
        }
        // Only this telemetry property is read, never the whole registry entry.
        guard let statistics = IORegistry.property(service, "PerformanceStatistics") as? [String: Any] else {
            if let last = resolvedAt, !(uptime - last < Self.rematchInterval) { resolvedAt = nil }
            // An accelerator that tells nothing about itself is not worth a row.
            return name == nil && coreCount == nil ? nil : GPUStats(name: name, utilizationPercent: nil, coreCount: coreCount)
        }
        let memory = SystemMetrics.gpuMemory(statistics: statistics)
        return GPUStats(name: name, utilizationPercent: SystemMetrics.gpuUtilization(statistics: statistics), coreCount: coreCount,
                        memoryInUseBytes: memory.inUse, memoryAllocatedBytes: memory.allocated)
    }

    /// Chooses one accelerator (`SystemMetrics.preferredAccelerator`, in registry order) and
    /// keeps its handle, name and core count.
    private func resolve(uptime: Double) {
        if service != IO_OBJECT_NULL { IOObjectRelease(service) }
        service = IO_OBJECT_NULL
        name = nil
        coreCount = nil
        resolvedAt = uptime
        var iterator: io_iterator_t = IO_OBJECT_NULL
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return }
        defer { IOObjectRelease(iterator) }
        var found: [(id: UInt64, service: io_service_t)] = []
        while case let next = IOIteratorNext(iterator), next != IO_OBJECT_NULL {
            found.append((IORegistry.entryID(next) ?? UInt64.max, next))
        }
        // The iterator's order is not promised to be stable; the registry's entry numbers are.
        found.sort { $0.id < $1.id }
        let names = found.map { Self.modelName(of: $0.service) }
        var candidates: [(hasUtilization: Bool, hasName: Bool)] = []
        for (index, entry) in found.enumerated() {
            let statistics = IORegistry.property(entry.service, "PerformanceStatistics") as? [String: Any]
            candidates.append((statistics.flatMap { SystemMetrics.gpuUtilization(statistics: $0) } != nil, names[index] != nil))
        }
        let chosen = SystemMetrics.preferredAccelerator(candidates: candidates)
        for (index, entry) in found.enumerated() where index != chosen { IOObjectRelease(entry.service) }
        guard let chosen else { return }
        service = found[chosen].service
        name = names[chosen]
        coreCount = SystemMetrics.gpuCoreCount(IORegistry.property(service, "gpu-core-count"))
    }

    /// "model" on the accelerator itself (Apple Silicon), or on a PCI device at most two
    /// levels above it (Intel and AMD graphics). The search stops there on purpose: further
    /// up, "model" is the Mac's own model, not a GPU.
    private static func modelName(of service: io_service_t) -> String? {
        if let name = SystemMetrics.gpuModelName(IORegistry.property(service, "model")) { return name }
        var entry = service
        IOObjectRetain(entry)
        defer { IOObjectRelease(entry) }
        for _ in 0..<2 {
            var parent: io_registry_entry_t = IO_OBJECT_NULL
            guard IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS, parent != IO_OBJECT_NULL else { return nil }
            IOObjectRelease(entry)
            entry = parent
            if IOObjectConformsTo(entry, "IOPCIDevice") != 0, let name = SystemMetrics.gpuModelName(IORegistry.property(entry, "model")) { return name }
        }
        return nil
    }
}
