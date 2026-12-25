import Foundation
import CoreFoundation
import Darwin

// Value-only calculations are kept separate from the native reads for deterministic tests.
struct CPUTicks: Equatable {
    let user: UInt32
    let system: UInt32
    let idle: UInt32
    let nice: UInt32

    /// Busy share of the tick delta, 0...100. The kernel's counters are 32-bit and wrap (after
    /// about 62 days awake on 8 cores), so the deltas use wrapping subtraction, which is exact
    /// across a wrap. Nil without a baseline, when no tick has passed, and when the delta is
    /// larger than `maximumTotalTicks`: a counter that really went backwards would otherwise
    /// read as billions of ticks.
    func utilization(since previous: CPUTicks?, maximumTotalTicks: UInt64? = nil) -> Double? {
        guard let previous else { return nil }
        let busy = UInt64(user &- previous.user) + UInt64(system &- previous.system) + UInt64(nice &- previous.nice)
        let total = busy + UInt64(idle &- previous.idle)
        guard total > 0 else { return nil }
        if let maximumTotalTicks, total > maximumTotalTicks { return nil }
        return Double(busy) / Double(total) * 100
    }

    /// Sum of per-core counters, wrapping like the kernel's own host-wide counters do.
    static func aggregate(_ cores: [CPUTicks]) -> CPUTicks {
        var user: UInt32 = 0, system: UInt32 = 0, idle: UInt32 = 0, nice: UInt32 = 0
        for core in cores {
            user &+= core.user
            system &+= core.system
            idle &+= core.idle
            nice &+= core.nice
        }
        return CPUTicks(user: user, system: system, idle: idle, nice: nice)
    }
}

/// One interface's cumulative byte counters. `name` and `kind` only label the per-interface
/// output; the delta rules use `index`.
struct InterfaceCounters: Equatable {
    let index: UInt32
    let received: UInt64
    let sent: UInt64
    let name: String
    let kind: NetworkInterfaceKind
    /// True when the counters may hold only their low 32 bits and so wrap every 4 GiB (the
    /// routing-table fallback of `NetworkReader`); false for full 64-bit counters.
    let wrapsAt32Bits: Bool

    init(index: UInt32, received: UInt64, sent: UInt64, name: String = "", kind: NetworkInterfaceKind = .other, wrapsAt32Bits: Bool = false) {
        self.index = index
        self.received = received
        self.sent = sent
        self.name = name
        self.kind = kind
        self.wrapsAt32Bits = wrapsAt32Bits
    }
}

struct NetworkBaseline {
    let uptime: Double
    let interfaces: [InterfaceCounters]
}

/// Two cumulative counters that are read together (received/sent, read/written).
struct CounterPair: Equatable {
    let first: UInt64
    let second: UInt64
}

/// One block-storage driver's cumulative byte counters. `id` only tells drivers apart between
/// two samples and is never published.
struct DriveCounters: Equatable {
    let id: UInt64
    let bytesRead: UInt64
    let bytesWritten: UInt64
}

struct DiskIOBaseline {
    let uptime: Double
    let drives: [DriveCounters]
}

/// Raw page counts of one host_statistics64 sample.
struct VMPageCounts: Equatable {
    var internalPages: UInt64 = 0
    var externalPages: UInt64 = 0
    var purgeablePages: UInt64 = 0
    var wiredPages: UInt64 = 0
    var compressorPages: UInt64 = 0
    var freePages: UInt64 = 0
    var speculativePages: UInt64 = 0
    var uncompressedPagesInCompressor: UInt64 = 0
}

/// Monotonic since-boot paging counters of one host_statistics64 sample, in pages.
struct VMActivityCounters: Equatable {
    var pageIns: UInt64 = 0
    var pageOuts: UInt64 = 0
    var swapIns: UInt64 = 0
    var swapOuts: UInt64 = 0
    var compressions: UInt64 = 0
    var decompressions: UInt64 = 0
}

/// What a sample can do with its baseline.
enum DeltaWindow: Equatable {
    /// No usable baseline: no delta values; this sample becomes the baseline.
    case establish
    /// The baseline is younger than `SystemMetrics.minimumDeltaInterval`: no delta values,
    /// and the baseline is kept so that the next sample measures a full window.
    case hold
    /// Deltas are divided by this many seconds; this sample becomes the baseline.
    case measure(Double)

    /// False only for `hold`.
    var replacesBaseline: Bool { self != .hold }
    var elapsed: Double? {
        if case .measure(let seconds) = self { return seconds }
        return nil
    }
}

enum SystemMetrics {
    /// The shortest window a rate or a percentage is computed over, in seconds. Below it the
    /// counters have barely moved (CPU time is counted in 10 ms ticks, so 100 ms is at most 10
    /// ticks per core) and one packet or one tick would read as a wild number.
    static let minimumDeltaInterval: Double = 0.1

    /// Kernel CPU ticks per second and core (CLK_TCK); used only to bound plausible deltas.
    static let ticksPerSecond: Double = 100

    static func deltaWindow(now: Double, baseline: Double?) -> DeltaWindow {
        guard let baseline, now.isFinite, baseline.isFinite, now >= baseline else { return .establish }
        let elapsed = now - baseline
        return elapsed < minimumDeltaInterval ? .hold : .measure(elapsed)
    }

    /// Upper bound for a believable tick delta over `elapsed` seconds on `cores` cores: twice
    /// the nominal count plus one second's worth of slack for timer and scheduling jitter.
    static func maximumTicks(elapsed: Double, cores: Int) -> UInt64 {
        let nominal = max(elapsed, 0) * ticksPerSecond * Double(max(cores, 1))
        let bound = nominal * 2 + ticksPerSecond * Double(max(cores, 1))
        return bound >= Double(UInt32.max) ? UInt64(UInt32.max) : UInt64(bound)
    }

    // MARK: Memory

    /// Pages owned by processes: anonymous minus purgeable, never negative.
    static func appPages(internalPages: UInt64, purgeablePages: UInt64) -> UInt64 {
        internalPages > purgeablePages ? internalPages - purgeablePages : 0
    }

    /// App + wired + compressor, capped at installed RAM. The definition of `MemoryStats.usedBytes`.
    static func usedBytes(totalBytes: UInt64, pageSize: UInt64, internalPages: UInt64, purgeablePages: UInt64, wiredPages: UInt64, compressorPages: UInt64) -> UInt64 {
        let usedPages = saturatingAdd(saturatingAdd(appPages(internalPages: internalPages, purgeablePages: purgeablePages), wiredPages), compressorPages)
        return min(totalBytes, saturatingMultiply(usedPages, pageSize))
    }

    static func memory(totalBytes: UInt64, pageSize: UInt64, internalPages: UInt64, purgeablePages: UInt64, wiredPages: UInt64, compressorPages: UInt64, swapUsedBytes: UInt64?, pressure: MemoryPressure) -> MemoryStats {
        let used = usedBytes(totalBytes: totalBytes, pageSize: pageSize, internalPages: internalPages, purgeablePages: purgeablePages, wiredPages: wiredPages, compressorPages: compressorPages)
        return MemoryStats(totalBytes: totalBytes, usedBytes: used, availableBytes: totalBytes - used, compressedBytes: min(totalBytes, saturatingMultiply(compressorPages, pageSize)), swapUsedBytes: swapUsedBytes, pressure: pressure)
    }

    /// The five-way split. With the kernel's own counts the parts add up to every page the VM
    /// manages: internal + external = active + inactive + speculative, and free_count already
    /// includes the speculative pages, which is why they are subtracted from "free".
    static func composition(usableBytes: UInt64?, pageSize: UInt64, pages: VMPageCounts) -> MemoryComposition {
        let free = pages.freePages > pages.speculativePages ? pages.freePages - pages.speculativePages : 0
        return MemoryComposition(usableBytes: usableBytes,
                                 appBytes: saturatingMultiply(appPages(internalPages: pages.internalPages, purgeablePages: pages.purgeablePages), pageSize),
                                 wiredBytes: saturatingMultiply(pages.wiredPages, pageSize),
                                 compressedBytes: saturatingMultiply(pages.compressorPages, pageSize),
                                 cachedFilesBytes: saturatingMultiply(saturatingAdd(pages.externalPages, pages.purgeablePages), pageSize),
                                 freeBytes: saturatingMultiply(free, pageSize))
    }

    /// Everything `MemoryStats` carries. `usedBytes`, `availableBytes` and `compressedBytes`
    /// keep the meaning they have always had (capped at installed RAM); the composition is uncapped.
    static func memory(totalBytes: UInt64, usableBytes: UInt64?, pageSize: UInt64, pages: VMPageCounts, swapTotalBytes: UInt64?, swapUsedBytes: UInt64?, pressure: MemoryPressure, activity: MemoryActivity?) -> MemoryStats {
        let used = usedBytes(totalBytes: totalBytes, pageSize: pageSize, internalPages: pages.internalPages, purgeablePages: pages.purgeablePages, wiredPages: pages.wiredPages, compressorPages: pages.compressorPages)
        return MemoryStats(totalBytes: totalBytes, usedBytes: used, availableBytes: totalBytes - used,
                           compressedBytes: min(totalBytes, saturatingMultiply(pages.compressorPages, pageSize)),
                           swapUsedBytes: swapUsedBytes, pressure: pressure,
                           composition: composition(usableBytes: usableBytes, pageSize: pageSize, pages: pages),
                           swapTotalBytes: swapTotalBytes,
                           compressorLogicalBytes: saturatingMultiply(pages.uncompressedPagesInCompressor, pageSize),
                           activity: activity, pageSizeBytes: pageSize)
    }

    /// Per-second paging rates between two samples. Nil for a non-positive interval or when
    /// any counter went backwards.
    static func activity(current: VMActivityCounters, previous: VMActivityCounters, elapsed: Double) -> MemoryActivity? {
        guard elapsed.isFinite, elapsed > 0,
              let pageIns = rate(current: current.pageIns, previous: previous.pageIns, elapsed: elapsed),
              let pageOuts = rate(current: current.pageOuts, previous: previous.pageOuts, elapsed: elapsed),
              let swapIns = rate(current: current.swapIns, previous: previous.swapIns, elapsed: elapsed),
              let swapOuts = rate(current: current.swapOuts, previous: previous.swapOuts, elapsed: elapsed),
              let compressions = rate(current: current.compressions, previous: previous.compressions, elapsed: elapsed),
              let decompressions = rate(current: current.decompressions, previous: previous.decompressions, elapsed: elapsed) else { return nil }
        return MemoryActivity(pageInsPerSecond: pageIns, pageOutsPerSecond: pageOuts, swapInsPerSecond: swapIns, swapOutsPerSecond: swapOuts,
                              compressionsPerSecond: compressions, decompressionsPerSecond: decompressions, intervalSeconds: elapsed)
    }

    /// (current - previous) / elapsed for a monotonic counter; nil when it went backwards.
    static func rate(current: UInt64, previous: UInt64, elapsed: Double) -> Double? {
        guard elapsed.isFinite, elapsed > 0, current >= previous else { return nil }
        return Double(current - previous) / elapsed
    }

    // MARK: Paired counters (drives)

    /// Per-key deltas over the keys present in both samples. A key whose counters went
    /// backwards (the drive was re-created) is left out, alone. Drives are keyed by registry
    /// entry id, which the kernel never reuses while the Mac is up, so this is rare.
    static func counterDeltas<Key: Hashable>(current: [Key: CounterPair], previous: [Key: CounterPair]) -> [Key: CounterPair] {
        var deltas = [Key: CounterPair]()
        for (key, now) in current {
            guard let before = previous[key], now.first >= before.first, now.second >= before.second else { continue }
            deltas[key] = CounterPair(first: now.first - before.first, second: now.second - before.second)
        }
        return deltas
    }

    private static func counterPairs(_ drives: [DriveCounters]) -> [UInt64: CounterPair] {
        var pairs = [UInt64: CounterPair](minimumCapacity: drives.count)
        for drive in drives where pairs[drive.id] == nil {
            pairs[drive.id] = CounterPair(first: drive.bytesRead, second: drive.bytesWritten)
        }
        return pairs
    }

    // MARK: Network

    /// Bytes counted between two readings of one cumulative counter. A counter that holds only
    /// its low 32 bits wraps every 4 GiB (every 34 s at 1 Gbit/s), so for one of those a step
    /// backwards between two values below 2^32 is one wrap. Any other step backwards means the
    /// counter was reset (the interface was re-created): nil, because nothing says how much
    /// was counted in between.
    static func counterDelta(now: UInt64, before: UInt64, wrapsAt32Bits: Bool) -> UInt64? {
        if now >= before { return now - before }
        let limit = UInt64(UInt32.max)
        guard wrapsAt32Bits, before <= limit, now <= limit else { return nil }
        return now + (limit + 1) - before
    }

    /// Per-interface byte deltas over the interfaces present in both samples (by index), each
    /// direction on its own; a direction is nil when its counter cannot be measured (see
    /// `counterDelta`), and both are nil when the interface's counters came from different
    /// sources in the two samples (64-bit and possibly 32-bit values cannot be compared).
    static func interfaceDeltas(current: [InterfaceCounters], previous: [InterfaceCounters]) -> [UInt32: (received: UInt64?, sent: UInt64?)] {
        var before = [UInt32: InterfaceCounters](minimumCapacity: previous.count)
        for interface in previous where before[interface.index] == nil { before[interface.index] = interface }
        var deltas = [UInt32: (received: UInt64?, sent: UInt64?)](minimumCapacity: current.count)
        for interface in current where deltas[interface.index] == nil {
            guard let old = before[interface.index] else { continue }
            guard old.wrapsAt32Bits == interface.wrapsAt32Bits else {
                deltas[interface.index] = (nil, nil)
                continue
            }
            deltas[interface.index] = (counterDelta(now: interface.received, before: old.received, wrapsAt32Bits: interface.wrapsAt32Bits),
                                       counterDelta(now: interface.sent, before: old.sent, wrapsAt32Bits: interface.wrapsAt32Bits))
        }
        return deltas
    }

    /// Totals are the sum over the current interfaces. Rates are the sum of the per-interface
    /// deltas over the interfaces present in both samples, so Wi-Fi switching off or a VPN or
    /// phone appearing does not interrupt them. A direction (download or upload) has no total
    /// rate in a sample in which any interface present in both samples cannot be measured in
    /// that direction: leaving that interface out would understate the rate, and when it is
    /// the one carrying the traffic while the others idle, would report a made-up zero.
    static func network(interfaces: [InterfaceCounters], uptime: Double, previous: NetworkBaseline?) -> NetworkStats {
        // The native reader already deduplicates indices. Keep the calculation safe for fixtures too.
        var seen = Set<UInt32>()
        let unique = interfaces.filter { seen.insert($0.index).inserted }.sorted { listedBefore($0, $1) }
        let received = unique.reduce(UInt64(0)) { saturatingAdd($0, $1.received) }
        let sent = unique.reduce(UInt64(0)) { saturatingAdd($0, $1.sent) }
        var deltas = [UInt32: (received: UInt64?, sent: UInt64?)]()
        var elapsed: Double?
        if let previous, let seconds = deltaWindow(now: uptime, baseline: previous.uptime).elapsed {
            deltas = interfaceDeltas(current: unique, previous: previous.interfaces)
            // Without a single interface in both samples there is nothing to divide.
            if !deltas.isEmpty { elapsed = seconds }
        }
        /// The sum of one direction over every interface in both samples, or nil if one is missing.
        func total(_ direction: ((received: UInt64?, sent: UInt64?)) -> UInt64?) -> UInt64? {
            var sum: UInt64 = 0
            for delta in deltas.values {
                guard let bytes = direction(delta) else { return nil }
                sum = saturatingAdd(sum, bytes)
            }
            return sum
        }
        var download: Double?
        var upload: Double?
        if let elapsed {
            download = total { $0.received }.map { Double($0) / elapsed }
            upload = total { $0.sent }.map { Double($0) / elapsed }
        }
        let entries = unique.map { interface -> NetworkInterfaceStats in
            var interfaceDownload: Double?
            var interfaceUpload: Double?
            if let elapsed, let delta = deltas[interface.index] {
                interfaceDownload = delta.received.map { Double($0) / elapsed }
                interfaceUpload = delta.sent.map { Double($0) / elapsed }
            }
            return NetworkInterfaceStats(name: interface.name, kind: interface.kind, receivedBytes: interface.received, sentBytes: interface.sent,
                                         downloadBytesPerSecond: interfaceDownload, uploadBytesPerSecond: interfaceUpload)
        }
        return NetworkStats(receivedBytes: received, sentBytes: sent, downloadBytesPerSecond: download, uploadBytesPerSecond: upload, intervalSeconds: elapsed, interfaces: entries)
    }

    /// Listing order: by name with numbers compared as numbers (en0, en2, en10), which is not
    /// the kernel's index order; the index breaks ties so the order is total.
    static func listedBefore(_ a: InterfaceCounters, _ b: InterfaceCounters) -> Bool {
        switch a.name.compare(b.name, options: .numeric) {
        case .orderedAscending: return true
        case .orderedDescending: return false
        case .orderedSame: return a.index < b.index
        }
    }

    // MARK: Disk

    /// Same rules as `network`: totals over the current drives, rates over the drives present
    /// in both samples. Nil when there is no drive at all.
    static func diskIO(drives: [DriveCounters], uptime: Double, previous: DiskIOBaseline?) -> DiskIOStats? {
        guard !drives.isEmpty else { return nil }
        let read = drives.reduce(UInt64(0)) { saturatingAdd($0, $1.bytesRead) }
        let written = drives.reduce(UInt64(0)) { saturatingAdd($0, $1.bytesWritten) }
        var readRate: Double?
        var writeRate: Double?
        var interval: Double?
        if let previous, let elapsed = deltaWindow(now: uptime, baseline: previous.uptime).elapsed {
            let deltas = counterDeltas(current: counterPairs(drives), previous: counterPairs(previous.drives))
            if !deltas.isEmpty {
                readRate = Double(deltas.values.reduce(UInt64(0)) { saturatingAdd($0, $1.first) }) / elapsed
                writeRate = Double(deltas.values.reduce(UInt64(0)) { saturatingAdd($0, $1.second) }) / elapsed
                interval = elapsed
            }
        }
        return DiskIOStats(readBytes: read, writtenBytes: written, readBytesPerSecond: readRate, writeBytesPerSecond: writeRate, intervalSeconds: interval)
    }

    /// Allowlisted byte counters of an IOBlockStorageDriver "Statistics" dictionary; nil
    /// unless both are present as numbers.
    static func driveByteCounters(statistics: [String: Any]) -> CounterPair? {
        guard let read = unsignedNumber(statistics["Bytes (Read)"]), let written = unsignedNumber(statistics["Bytes (Write)"]) else { return nil }
        return CounterPair(first: read, second: written)
    }

    /// The root volume, plus local volumes mounted directly under /Volumes that Finder shows.
    /// That drops the hidden system volumes (/System/Volumes/*, Recovery, /dev), network
    /// shares, zero-size pseudo filesystems, and mounts elsewhere, whose path could contain a
    /// home folder name.
    static func isUserVisibleVolume(mountPoint: String, flags: UInt32, totalBlocks: UInt64) -> Bool {
        if mountPoint == "/" { return true }
        guard flags & UInt32(MNT_LOCAL) != 0, flags & UInt32(MNT_DONTBROWSE) == 0, totalBlocks > 0 else { return false }
        return volumeName(mountPoint: mountPoint) != nil
    }

    /// "/Volumes/Backup" -> "Backup". Nil for any path that is not exactly one level below /Volumes.
    static func volumeName(mountPoint: String) -> String? {
        let prefix = "/Volumes/"
        guard mountPoint.hasPrefix(prefix) else { return nil }
        let name = mountPoint.dropFirst(prefix.count)
        return name.isEmpty || name.contains("/") ? nil : String(name)
    }

    // MARK: Kernel levels and registry values

    static func pressure(raw: Int32?) -> MemoryPressure {
        switch raw {
        case 1: return .normal
        case 2: return .warning
        case 4: return .critical
        default: return .unknown
        }
    }

    static func gpuUtilization(statistics: [String: Any]) -> Double? {
        // Only known percentage-valued keys. Never infer a percent from clocks, cycles or busy time.
        for key in ["Device Utilization %", "GPU Activity(%)"] {
            guard let number = statistics[key] as? NSNumber,
                  CFGetTypeID(number) != CFBooleanGetTypeID() else { continue }
            let value = number.doubleValue
            if value.isFinite, (0...100).contains(value) { return value }
        }
        return nil
    }

    /// Allowlisted memory counters of the same dictionary, in bytes. Apple Silicon drivers
    /// publish "In use system memory" / "Alloc system memory"; drivers with dedicated memory
    /// publish "vramUsedBytes".
    static func gpuMemory(statistics: [String: Any]) -> (inUse: UInt64?, allocated: UInt64?) {
        (unsignedNumber(statistics["In use system memory"]) ?? unsignedNumber(statistics["vramUsedBytes"]),
         unsignedNumber(statistics["Alloc system memory"]))
    }

    /// The accelerator's "model" property: a string on Apple Silicon, NUL-terminated bytes on
    /// PCI graphics devices. Nil for anything else, for an empty value and for absurd lengths.
    static func gpuModelName(_ value: Any?) -> String? {
        var text: String?
        if let string = value as? String {
            text = string
        } else if let data = value as? Data {
            text = String(decoding: data.prefix { $0 != 0 }, as: UTF8.self)
        }
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty, trimmed.count <= 128 else { return nil }
        return trimmed
    }

    /// "gpu-core-count": a small positive number, or nil.
    static func gpuCoreCount(_ value: Any?) -> Int? {
        guard let count = unsignedNumber(value), (1...1024).contains(count) else { return nil }
        return Int(count)
    }

    /// Which of several accelerators to report, as an index into `candidates` (given in a
    /// stable order): the first that publishes a utilization percentage, else the first with a
    /// name, else the first. Nil for an empty list. Name and numbers are always taken from the
    /// one chosen entry.
    static func preferredAccelerator(candidates: [(hasUtilization: Bool, hasName: Bool)]) -> Int? {
        if let index = candidates.firstIndex(where: { $0.hasUtilization }) { return index }
        if let index = candidates.firstIndex(where: { $0.hasName }) { return index }
        return candidates.isEmpty ? nil : 0
    }

    /// A non-negative integer registry value; booleans and negative numbers are not counters.
    static func unsignedNumber(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.int64Value >= 0 else { return nil }
        return number.uint64Value
    }

    /// `value`, measured when a counter stood at `old`, moved by what the counter has changed
    /// since; never below zero or past the largest value.
    static func shifted(_ value: UInt64, from old: UInt64, to new: UInt64) -> UInt64 {
        if new >= old {
            let (sum, overflow) = value.addingReportingOverflow(new - old)
            return overflow ? .max : sum
        }
        let drop = old - new
        return value > drop ? value - drop : 0
    }

    // MARK: CPU topology

    /// IODeviceTree "cluster-type" of a CPU: one or two bytes ("P\0" / "E\0"), or a string. Its
    /// capital letter, nil for anything else.
    static func clusterLetter(_ value: Any?) -> UInt8? {
        let letter: UInt8?
        if let data = value as? Data { letter = data.first } else if let string = value as? String { letter = string.utf8.first } else { letter = nil }
        return letter.flatMap { (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains($0) ? $0 : nil }
    }

    /// One kind per kernel CPU number from the clusters' letters and the performance levels. A
    /// letter alone does not say the kind: an M5 Pro's super cores are "P" and its performance
    /// cores "M", where an M2's performance cores are "P". With two letters and two levels the
    /// letters are matched to the levels by their number of CPUs, or, when both have as many,
    /// by their order from fast to slow (P, M, E). Without the levels, P and E stand for
    /// themselves. Nil for any other layout.
    static func coreKinds(clusters: [(index: Int, cluster: UInt8)], performanceLevelCPUs: [Int], levelKinds: [CPUCoreKind],
                          logicalCount: Int) -> [CPUCoreKind]? {
        let order: [UInt8] = [UInt8(ascii: "S"), UInt8(ascii: "P"), UInt8(ascii: "M"), UInt8(ascii: "E")]
        func rank(_ letter: UInt8) -> Int { order.firstIndex(of: letter) ?? order.count }
        let letters = Set(clusters.map { $0.cluster }).sorted { rank($0) < rank($1) }
        var kinds: [UInt8: CPUCoreKind] = [:]
        if letters.count == 2, performanceLevelCPUs.count == 2, levelKinds.count == 2 {
            let counts = letters.map { letter in clusters.filter { $0.cluster == letter }.count }
            if counts == performanceLevelCPUs, counts[0] != counts[1] || letters.allSatisfy({ order.contains($0) }) {
                kinds = [letters[0]: levelKinds[0], letters[1]: levelKinds[1]]
            } else if [counts[1], counts[0]] == performanceLevelCPUs, counts[0] != counts[1] {
                kinds = [letters[1]: levelKinds[0], letters[0]: levelKinds[1]]
            }
        } else if performanceLevelCPUs.isEmpty {
            kinds = [UInt8(ascii: "P"): .performance, UInt8(ascii: "E"): .efficiency]
        }
        var entries: [(index: Int, kind: CPUCoreKind)] = []
        for entry in clusters {
            guard let kind = kinds[entry.cluster] else { return nil }
            entries.append((entry.index, kind))
        }
        return coreKinds(entries: entries, logicalCount: logicalCount)
    }

    /// Super cores among `kinds`; nil without any.
    static func superCoreCount(_ kinds: [CPUCoreKind]?) -> Int? {
        let count = kinds?.filter { $0 == .superCore }.count ?? 0
        return count > 0 ? count : nil
    }

    /// IODeviceTree "logical-cpu-id": a number, or four little-endian bytes.
    static func cpuIndex(_ value: Any?) -> Int? {
        if let number = unsignedNumber(value) { return number <= 4096 ? Int(number) : nil }
        if let data = value as? Data, data.count >= 4 {
            return Int(data.prefix(4).enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << (8 * UInt32($1.offset)) })
        }
        return nil
    }

    /// One kind per kernel CPU number from (CPU number, kind) pairs; nil unless every CPU
    /// number in 0..<logicalCount is named exactly once.
    static func coreKinds(entries: [(index: Int, kind: CPUCoreKind)], logicalCount: Int) -> [CPUCoreKind]? {
        guard logicalCount > 0, entries.count == logicalCount else { return nil }
        var kinds = [CPUCoreKind?](repeating: nil, count: logicalCount)
        for entry in entries {
            guard entry.index >= 0, entry.index < logicalCount, kinds[entry.index] == nil else { return nil }
            kinds[entry.index] = entry.kind
        }
        let resolved = kinds.compactMap { $0 }
        return resolved.count == logicalCount ? resolved : nil
    }

    /// Fallback without the device tree: with exactly two performance levels that add up to
    /// the logical CPU count, the slower level owns the lowest CPU numbers (efficiency cores
    /// first). `performanceLevelCPUs[0]` is the fastest level, as hw.perflevel0 is.
    static func coreKinds(performanceLevelCPUs: [Int], levelKinds: [CPUCoreKind] = [.performance, .efficiency],
                          logicalCount: Int) -> [CPUCoreKind]? {
        guard performanceLevelCPUs.count == 2, levelKinds.count == 2, performanceLevelCPUs.allSatisfy({ $0 > 0 }),
              performanceLevelCPUs[0] + performanceLevelCPUs[1] == logicalCount else { return nil }
        return [CPUCoreKind](repeating: levelKinds[1], count: performanceLevelCPUs[1])
            + [CPUCoreKind](repeating: levelKinds[0], count: performanceLevelCPUs[0])
    }

    /// Per-core rows from two tick samples. `kinds` may be nil or of a different length
    /// (unknown layout): every core is then `unknown`.
    static func cores(current: [CPUTicks], previous: [CPUTicks]?, kinds: [CPUCoreKind]?, maximumTicksPerCore: UInt64?) -> [CPUCoreStats] {
        let baseline = previous?.count == current.count ? previous : nil
        let known = kinds?.count == current.count ? kinds : nil
        return current.enumerated().map { index, ticks in
            CPUCoreStats(index: index, kind: known?[index] ?? .unknown,
                         usagePercent: ticks.utilization(since: baseline?[index], maximumTotalTicks: maximumTicksPerCore))
        }
    }

    // MARK: Interfaces

    static func isEligibleInterface(name: String, flags: UInt32, family: UInt8) -> Bool {
        family == UInt8(AF_LINK) && isEligibleInterface(name: name, flags: flags)
    }

    static func isEligibleInterface(name: String, flags: UInt32) -> Bool {
        // enN is macOS's physical Ethernet/Wi-Fi naming. Do not sum VPN/bridge/AWDL
        // overlays on top of their underlying enN traffic. No addresses are inspected.
        let suffix = name.dropFirst(2)
        return flags & UInt32(IFF_UP) != 0 && flags & UInt32(IFF_LOOPBACK) == 0
            && name.hasPrefix("en") && !suffix.isEmpty && suffix.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// ifm_current of SIOCGIFMEDIA: the network-type bits say Wi-Fi or Ethernet.
    static func interfaceKind(mediaWord: Int32) -> NetworkInterfaceKind {
        switch mediaWord & 0xe0 {   // IFM_NMASK
        case 0x80: return .wifi     // IFM_IEEE80211
        case 0x20: return .ethernet // IFM_ETHER
        default: return .other
        }
    }

    // MARK: Arithmetic

    static func saturatingAdd(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let result = a.addingReportingOverflow(b)
        return result.overflow ? UInt64.max : result.partialValue
    }

    static func saturatingMultiply(_ a: UInt64, _ b: UInt64) -> UInt64 {
        let result = a.multipliedReportingOverflow(by: b)
        return result.overflow ? UInt64.max : result.partialValue
    }
}
