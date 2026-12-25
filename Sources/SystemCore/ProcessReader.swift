import Foundation
import Darwin

// "What is using my memory": the current user's processes, grouped per app.
//
// Three layers, as elsewhere in SystemCore: public value types, pure accounting
// (`ProcessMetrics`, `ProcessAccounting`) that tests drive with fabricated sweeps, and the
// native sweep in `ProcessReader` (public libproc calls only).

/// How `ProcessReader.read` orders the groups before it keeps the first few.
public enum ProcessOrder: String, Codable, Sendable {
    /// Largest memory footprint first.
    case memory
    /// Highest CPU first; groups without a CPU value last.
    case cpu
    /// Highest power first; groups without a power value last.
    case power
}

/// One process of a group.
public struct ProcessEntry: Codable, Sendable, Equatable, Identifiable {
    public let pid: Int32
    /// Executable file name. Never a path.
    public let name: String
    /// See `ProcessGroup.footprintBytes`.
    public let footprintBytes: UInt64
    /// See `ProcessGroup.cpuPercent`.
    public let cpuPercent: Double?

    public var id: Int32 { pid }

    public init(pid: Int32, name: String, footprintBytes: UInt64, cpuPercent: Double?) {
        self.pid = pid
        self.name = name
        self.footprintBytes = footprintBytes
        self.cpuPercent = cpuPercent
    }
}

/// An app with its helpers, or all processes that run the same executable.
public struct ProcessGroup: Codable, Sendable, Equatable, Identifiable {
    /// Stable for as long as the app runs and across reads: "app:" plus the bundle name, or
    /// "exe:" plus the executable name. Contains no path.
    public let id: String
    /// The outermost .app bundle's folder name without ".app" (helpers nested inside it are
    /// part of it), else the executable name. Not localized.
    public let name: String
    public let processCount: Int
    /// Sum of the members' physical footprints in bytes: the "Memory" column of Activity
    /// Monitor. A footprint includes the process's compressed and swapped-out pages at their
    /// full size, so footprints add up to MORE than the system's used RAM under memory
    /// pressure. Never subtract them from `MemoryStats.usedBytes` to get a "system" remainder.
    public let footprintBytes: UInt64
    /// User + system CPU time used between this read and its baseline, as a percentage of
    /// one core: 100 = one core fully busy, so a group can exceed 100. Nil on the first read,
    /// on a read less than `SystemReader.minimumDeltaInterval` after its baseline, and when no
    /// member was in the baseline.
    public let cpuPercent: Double?
    /// Average power over the same interval in watts, from the kernel's per-process energy
    /// counters (Apple Silicon). Nil under the same conditions as `cpuPercent`, and where the
    /// kernel keeps no energy counter (Intel) or it has never moved for any member.
    public let powerWatts: Double?
    /// Bytes read from / written to storage per second over the same interval.
    public let diskReadBytesPerSecond: Double?
    public let diskWriteBytesPerSecond: Double?
    /// The first few members in the snapshot's order. May be shorter than `processCount`.
    public let processes: [ProcessEntry]

    public init(id: String, name: String, processCount: Int, footprintBytes: UInt64, cpuPercent: Double?, powerWatts: Double?,
                diskReadBytesPerSecond: Double?, diskWriteBytesPerSecond: Double?, processes: [ProcessEntry]) {
        self.id = id
        self.name = name
        self.processCount = processCount
        self.footprintBytes = footprintBytes
        self.cpuPercent = cpuPercent
        self.powerWatts = powerWatts
        self.diskReadBytesPerSecond = diskReadBytesPerSecond
        self.diskWriteBytesPerSecond = diskWriteBytesPerSecond
        self.processes = processes
    }
}

/// The processes of the current user, grouped. Processes owned by root or by system accounts
/// (WindowServer, kernel_task, most daemons) cannot be read without privileges: they are only
/// counted, and nothing here says how much memory they use.
public struct ProcessSnapshot: Codable, Sendable {
    public let timestamp: Date
    /// At most the requested number of groups, in the requested order.
    public let groups: [ProcessGroup]
    /// Number of groups before the list was cut.
    public let groupCount: Int
    public let readableProcessCount: Int
    /// Processes on the system that could not be read (other users, zombies, the kernel).
    public let unreadableProcessCount: Int
    /// Sum over ALL readable processes, not only the listed groups. Larger than the system's
    /// used RAM whenever memory is compressed or swapped (see `ProcessGroup.footprintBytes`).
    public let readableFootprintBytes: UInt64
    /// Sum over all readable processes; 100 = one core. Nil without a usable baseline.
    public let readableCPUPercent: Double?
    /// Length of the window behind the CPU, power and disk values. Nil without one.
    public let intervalSeconds: Double?
    public let limitations: [String]

    public init(timestamp: Date, groups: [ProcessGroup], groupCount: Int, readableProcessCount: Int, unreadableProcessCount: Int,
                readableFootprintBytes: UInt64, readableCPUPercent: Double?, intervalSeconds: Double?, limitations: [String]) {
        self.timestamp = timestamp
        self.groups = groups
        self.groupCount = groupCount
        self.readableProcessCount = readableProcessCount
        self.unreadableProcessCount = unreadableProcessCount
        self.readableFootprintBytes = readableFootprintBytes
        self.readableCPUPercent = readableCPUPercent
        self.intervalSeconds = intervalSeconds
        self.limitations = limitations
    }
}

/// One readable process as the kernel reports it, with cumulative counters.
struct ProcessCounters: Equatable {
    let pid: Int32
    /// Start time in Mach ticks. (pid, startAbstime) identifies a process: a pid that comes
    /// back with another start time is a new process.
    let startAbstime: UInt64
    let name: String
    let groupID: String
    let groupName: String
    let footprintBytes: UInt64
    /// User + system CPU time, already converted from Mach ticks to nanoseconds.
    let cpuTimeNs: UInt64
    /// Nil when the kernel has no energy counter for the process or it is still zero.
    let energyNJ: UInt64?
    let diskReadBytes: UInt64
    let diskWrittenBytes: UInt64
}

struct ProcessSweep {
    /// mach_absolute_time() when the sweep began, in ticks and in nanoseconds. This clock stops
    /// while the Mac sleeps, like the kernel's CPU-time counters.
    let machTicks: UInt64
    let uptimeNs: UInt64
    let processes: [ProcessCounters]
    /// Every process on the system, readable or not.
    let totalProcessCount: Int
}

enum ProcessMetrics {
    static let limitations: [String] = [
        "Only processes of the current user are listed. Processes owned by root or by system accounts cannot be read without administrator rights; they are counted, not measured.",
        "Memory is the physical footprint, the number Activity Monitor shows. It includes compressed and swapped-out memory, so footprints add up to more than the RAM in use; they must not be subtracted from the system's used memory.",
        "CPU is user plus system time between two reads at least 0.1 s apart; 100 = one core. A process that starts and exits between two reads is not seen.",
        "Power is the kernel's per-process energy estimate (Apple Silicon) and is omitted where no energy counter exists.",
        "Processes are grouped by the outermost .app bundle of their executable, else by executable name; a process whose executable file was deleted or replaced while it runs (after an update) groups by its name. Paths, arguments and user names are not reported."
    ]

    /// Executable path -> names. The group is the outermost ".app" directory in the path, so a
    /// helper nested in an app's bundle belongs to the app; anything else groups by executable
    /// name. Only names leave this function: a path can contain the home folder's name.
    static func identity(path: String) -> (name: String, groupID: String, groupName: String) {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        let name = parts.last.map(String.init) ?? path
        for part in parts.dropLast() where part.count > 4 && part.hasSuffix(".app") {
            let bundle = String(part.dropLast(4))
            return (name, "app:" + bundle, bundle)
        }
        return (name, "exe:" + name, name)
    }

    /// pbi_status of a process that has exited and waits for its parent (SZOMB in sys/proc.h).
    static let zombieStatus: UInt32 = 5

    /// Names for a process whose executable path cannot be read, from the kernel's own copy of
    /// its name (`proc_bsdinfo.pbi_name`, else `pbi_comm`). That happens to a live process
    /// whose executable file was deleted or replaced after it started, as an app update or a
    /// package-manager upgrade does: the kernel answers its usage and its name but no longer
    /// its path. Such a process groups by that name; it cannot join its app's group, because
    /// the bundle is only known from the path. Nil for a zombie (it has exited: no memory, no
    /// CPU, only a pid that waits for its parent) and for an empty name.
    static func identity(kernelName: String, status: UInt32) -> (name: String, groupID: String, groupName: String)? {
        guard status != zombieStatus else { return nil }
        // The kernel name is a file name already; keep only the last component regardless.
        let name = kernelName.split(separator: "/").last.map(String.init) ?? ""
        guard !name.isEmpty else { return nil }
        return (name, "exe:" + name, name)
    }

    /// Groups `current`, measures against `baseline` and keeps the first `limit` groups.
    /// Without a baseline every CPU, power and disk value is nil. A process that started after
    /// the baseline sweep contributes everything it has used; a pid that was reused (another
    /// start time) is a new process; a process that was running but not in the baseline
    /// contributes nothing, because its share of the window is unknown.
    static func snapshot(timestamp: Date, current: ProcessSweep, baseline: ProcessSweep?, limit: Int, membersPerGroup: Int, order: ProcessOrder) -> ProcessSnapshot {
        struct Totals {
            let id: String
            let name: String
            var count = 0
            var footprint: UInt64 = 0
            var cpuNs: UInt64 = 0
            var energyNJ: UInt64 = 0
            var diskRead: UInt64 = 0
            var diskWritten: UInt64 = 0
            var measured = false
            var hasEnergy = false
        }
        var intervalNs: UInt64 = 0
        var baselineIndex = [Int32: Int]()
        if let baseline, current.uptimeNs > baseline.uptimeNs {
            intervalNs = current.uptimeNs - baseline.uptimeNs
            baselineIndex.reserveCapacity(baseline.processes.count)
            for (index, process) in baseline.processes.enumerated() { baselineIndex[process.pid] = index }
        }
        var slots = [String: Int](minimumCapacity: current.processes.count)
        var totals: [Totals] = []
        totals.reserveCapacity(current.processes.count)
        var slotOfProcess = [Int](repeating: 0, count: current.processes.count)
        var cpuNsOfProcess = [UInt64?](repeating: nil, count: current.processes.count)
        var footprintSum: UInt64 = 0
        var cpuSum: UInt64 = 0
        for (index, process) in current.processes.enumerated() {
            let slot: Int
            if let existing = slots[process.groupID] {
                slot = existing
            } else {
                slot = totals.count
                slots[process.groupID] = slot
                totals.append(Totals(id: process.groupID, name: process.groupName))
            }
            slotOfProcess[index] = slot
            totals[slot].count += 1
            totals[slot].footprint = SystemMetrics.saturatingAdd(totals[slot].footprint, process.footprintBytes)
            footprintSum = SystemMetrics.saturatingAdd(footprintSum, process.footprintBytes)
            guard intervalNs > 0, let baseline else { continue }
            if let old = baselineIndex[process.pid], baseline.processes[old].startAbstime == process.startAbstime {
                let previous = baseline.processes[old]
                totals[slot].measured = true
                if process.cpuTimeNs >= previous.cpuTimeNs {
                    let used = process.cpuTimeNs - previous.cpuTimeNs
                    cpuNsOfProcess[index] = used
                    totals[slot].cpuNs = SystemMetrics.saturatingAdd(totals[slot].cpuNs, used)
                    cpuSum = SystemMetrics.saturatingAdd(cpuSum, used)
                }
                if let now = process.energyNJ, now >= previous.energyNJ ?? 0 {
                    totals[slot].energyNJ = SystemMetrics.saturatingAdd(totals[slot].energyNJ, now - (previous.energyNJ ?? 0))
                    totals[slot].hasEnergy = true
                }
                if process.diskReadBytes >= previous.diskReadBytes {
                    totals[slot].diskRead = SystemMetrics.saturatingAdd(totals[slot].diskRead, process.diskReadBytes - previous.diskReadBytes)
                }
                if process.diskWrittenBytes >= previous.diskWrittenBytes {
                    totals[slot].diskWritten = SystemMetrics.saturatingAdd(totals[slot].diskWritten, process.diskWrittenBytes - previous.diskWrittenBytes)
                }
            } else if process.startAbstime >= baseline.machTicks {
                totals[slot].measured = true
                cpuNsOfProcess[index] = process.cpuTimeNs
                totals[slot].cpuNs = SystemMetrics.saturatingAdd(totals[slot].cpuNs, process.cpuTimeNs)
                cpuSum = SystemMetrics.saturatingAdd(cpuSum, process.cpuTimeNs)
                if let now = process.energyNJ {
                    totals[slot].energyNJ = SystemMetrics.saturatingAdd(totals[slot].energyNJ, now)
                    totals[slot].hasEnergy = true
                }
                totals[slot].diskRead = SystemMetrics.saturatingAdd(totals[slot].diskRead, process.diskReadBytes)
                totals[slot].diskWritten = SystemMetrics.saturatingAdd(totals[slot].diskWritten, process.diskWrittenBytes)
            }
        }
        let seconds = Double(intervalNs) / 1_000_000_000
        func percent(_ cpuNs: UInt64) -> Double { Double(cpuNs) / Double(intervalNs) * 100 }
        func cpuPercent(_ total: Totals) -> Double? {
            intervalNs > 0 && total.measured ? percent(total.cpuNs) : nil
        }
        func powerWatts(_ total: Totals) -> Double? {
            intervalNs > 0 && total.measured && total.hasEnergy ? Double(total.energyNJ) / 1_000_000_000 / seconds : nil
        }
        // Most groups are cut from the list, so order small keys and build only the groups
        // that are kept. Sorting whole groups cost more than the kernel calls of a sweep.
        struct Key {
            let slot: Int
            let footprint: UInt64
            let metric: Double?
        }
        var keys: [Key] = []
        keys.reserveCapacity(totals.count)
        for (slot, total) in totals.enumerated() {
            let metric: Double?
            switch order {
            case .memory: metric = nil
            case .cpu: metric = cpuPercent(total)
            case .power: metric = powerWatts(total)
            }
            keys.append(Key(slot: slot, footprint: total.footprint, metric: metric))
        }
        // The rule of precedes(_:_:order:) for groups, on the keys.
        keys.sort { a, b in
            if let result = descending(a.metric, b.metric) { return result }
            if a.footprint != b.footprint { return a.footprint > b.footprint }
            return totals[a.slot].id < totals[b.slot].id
        }
        let kept = keys.prefix(max(0, limit))
        // Members only for the groups that are kept: one more pass over the processes.
        var rank = [Int](repeating: -1, count: totals.count)
        for (position, key) in kept.enumerated() { rank[key.slot] = position }
        var members = [[ProcessEntry]](repeating: [], count: kept.count)
        if membersPerGroup > 0 {
            for (index, process) in current.processes.enumerated() where rank[slotOfProcess[index]] >= 0 {
                members[rank[slotOfProcess[index]]].append(ProcessEntry(pid: process.pid, name: process.name, footprintBytes: process.footprintBytes,
                                                                        cpuPercent: intervalNs > 0 ? cpuNsOfProcess[index].map(percent) : nil))
            }
        }
        let groups = kept.enumerated().map { position, key -> ProcessGroup in
            let total = totals[key.slot]
            let measured = intervalNs > 0 && total.measured
            let listed = members[position].sorted { precedes($0, $1, order: order) }.prefix(max(0, membersPerGroup))
            return ProcessGroup(id: total.id, name: total.name, processCount: total.count, footprintBytes: total.footprint,
                                cpuPercent: cpuPercent(total), powerWatts: powerWatts(total),
                                diskReadBytesPerSecond: measured ? Double(total.diskRead) / seconds : nil,
                                diskWriteBytesPerSecond: measured ? Double(total.diskWritten) / seconds : nil,
                                processes: Array(listed))
        }
        return ProcessSnapshot(timestamp: timestamp, groups: groups, groupCount: totals.count,
                               readableProcessCount: current.processes.count,
                               unreadableProcessCount: max(0, current.totalProcessCount - current.processes.count),
                               readableFootprintBytes: footprintSum,
                               readableCPUPercent: intervalNs > 0 ? percent(cpuSum) : nil,
                               intervalSeconds: intervalNs > 0 ? seconds : nil,
                               limitations: limitations)
    }

    /// Group order: the chosen metric, then the larger footprint, then the id, so equal rows
    /// never swap places between reads.
    static func precedes(_ a: ProcessGroup, _ b: ProcessGroup, order: ProcessOrder) -> Bool {
        switch order {
        case .memory: break
        case .cpu: if let result = descending(a.cpuPercent, b.cpuPercent) { return result }
        case .power: if let result = descending(a.powerWatts, b.powerWatts) { return result }
        }
        if a.footprintBytes != b.footprintBytes { return a.footprintBytes > b.footprintBytes }
        return a.id < b.id
    }

    /// Member order: by CPU when the groups are ordered by CPU or power, else by footprint.
    static func precedes(_ a: ProcessEntry, _ b: ProcessEntry, order: ProcessOrder) -> Bool {
        if order != .memory, let result = descending(a.cpuPercent, b.cpuPercent) { return result }
        if a.footprintBytes != b.footprintBytes { return a.footprintBytes > b.footprintBytes }
        return a.pid < b.pid
    }

    /// Larger first, nil last; nil when the two are equal and the next criterion decides.
    static func descending(_ a: Double?, _ b: Double?) -> Bool? {
        switch (a, b) {
        case let (x?, y?): return x == y ? nil : x > y
        case (_?, nil): return true
        case (nil, _?): return false
        case (nil, nil): return nil
        }
    }

    /// Mach ticks -> nanoseconds without overflow (the product needs up to 128 bits).
    /// Apple Silicon's timebase is 125/3; on Intel it is 1/1.
    static func nanoseconds(ticks: UInt64, numer: UInt64, denom: UInt64) -> UInt64 {
        if numer == denom || denom == 0 { return ticks }
        let (high, low) = ticks.multipliedFullWidth(by: numer)
        return high >= denom ? UInt64.max : denom.dividingFullWidth((high, low)).quotient
    }

    /// The unit of the CPU and start times the kernel gives for a process. It is the clock's
    /// (`mach_timebase_info`), except in the Intel build under Rosetta: there the clock is
    /// already in nanoseconds, but a process's times can still be the hardware's 24 MHz ticks,
    /// 41.7 ns each. Told apart by this process's own CPU time, which getrusage gives in
    /// seconds, so nothing is assumed about a macOS version.
    static func usageTimebase(clock: (numer: UInt64, denom: UInt64), translated: Bool, ownTicks: UInt64,
                              ownNanoseconds: UInt64) -> (numer: UInt64, denom: UInt64) {
        guard translated, clock.numer == clock.denom, ownTicks > 0, ownNanoseconds / ownTicks >= 10 else { return clock }
        return (125, 3)
    }
}

/// Keeps the baseline between sweeps and applies the minimum-interval rule: a sweep that
/// follows its baseline by less than `SystemMetrics.minimumDeltaInterval` gets no CPU, power
/// or disk values and does not replace the baseline. A value type without system calls.
struct ProcessAccounting {
    private(set) var baseline: ProcessSweep?

    mutating func reset() {
        baseline = nil
    }

    mutating func snapshot(of current: ProcessSweep, timestamp: Date, limit: Int, membersPerGroup: Int, order: ProcessOrder) -> ProcessSnapshot {
        var window = DeltaWindow.establish
        if let baseline, current.uptimeNs >= baseline.uptimeNs {
            window = SystemMetrics.deltaWindow(now: Double(current.uptimeNs - baseline.uptimeNs) / 1_000_000_000, baseline: 0)
        }
        let snapshot = ProcessMetrics.snapshot(timestamp: timestamp, current: current, baseline: window.elapsed == nil ? nil : baseline,
                                               limit: limit, membersPerGroup: membersPerGroup, order: order)
        if window.replacesBaseline { baseline = current }
        return snapshot
    }
}

/// Lists the current user's processes with public libproc calls only: no root, no
/// entitlement, no task ports, no subprocess. Own one instance on a serial queue; the class
/// is not Sendable and must not be called concurrently.
///
/// A read lists the pids of the caller's user, asks the kernel for each one's resource usage
/// and resolves the executable path only for processes it has not seen before (falling back to
/// the kernel's name for the process when the file is gone). Paths never leave the reader:
/// they are reduced to names at once and not kept.
public final class ProcessReader {
    private struct Identity {
        var start: UInt64
        /// exec() keeps pid and start time but changes the image UUID.
        var uuid: (UInt64, UInt64)
        var name: String
        var groupID: String
        var groupName: String
        var seen: UInt32
    }

    private var pids = [pid_t](repeating: 0, count: 1024)
    /// PROC_PIDPATHINFO_MAXSIZE (4 * MAXPATHLEN) is a macro expression Swift does not import.
    private var pathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    private var cache = [pid_t: Identity]()
    private var generation: UInt32 = 0
    private var flavor = RUSAGE_INFO_V6
    private let uid = geteuid()
    /// The clock's unit, and the unit of the times in a process's usage (`usageTimebase`).
    let clock: (numer: UInt64, denom: UInt64)
    let usage: (numer: UInt64, denom: UInt64)
    private var accounting = ProcessAccounting()

    public init() {
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let clock = (numer: UInt64(max(timebase.numer, 1)), denom: UInt64(max(timebase.denom, 1)))
        self.clock = clock
        guard Sysctl.int32("sysctl.proc_translated") == 1 else {
            usage = clock
            return
        }
        var info = rusage_info_v4()
        let read = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        usage = ProcessMetrics.usageTimebase(clock: clock, translated: true,
                                             ownTicks: read == 0 ? info.ri_user_time &+ info.ri_system_time : 0,
                                             ownNanoseconds: Self.ownCPUNanoseconds())
    }

    /// This process's CPU time as getrusage gives it, in nanoseconds.
    static func ownCPUNanoseconds() -> UInt64 {
        var own = rusage()
        guard getrusage(RUSAGE_SELF, &own) == 0 else { return 0 }
        let seconds = UInt64(max(0, own.ru_utime.tv_sec)) + UInt64(max(0, own.ru_stime.tv_sec))
        let microseconds = UInt64(max(0, own.ru_utime.tv_usec)) + UInt64(max(0, own.ru_stime.tv_usec))
        return seconds * 1_000_000_000 + microseconds * 1_000
    }

    /// The CPU time of a process as the sweeps take it, in nanoseconds.
    func cpuNanoseconds(of pid: pid_t) -> UInt64? {
        var info = rusage_info_v6()
        return readUsage(pid, &info) ? cpuNanoseconds(info) : nil
    }

    private func cpuNanoseconds(_ info: rusage_info_v6) -> UInt64 {
        ProcessMetrics.nanoseconds(ticks: info.ri_user_time &+ info.ri_system_time, numer: usage.numer, denom: usage.denom)
    }

    /// Forgets the baseline and the cached names, for example when the process list is no
    /// longer shown. The next read reports memory only.
    public func reset() {
        cache.removeAll(keepingCapacity: false)
        accounting.reset()
    }

    /// One sweep, grouped. `limit` groups are kept after ordering by `order`, each with at
    /// most `membersPerGroup` member processes; the totals always cover every readable process.
    public func read(limit: Int = 15, membersPerGroup: Int = 3, order: ProcessOrder = .memory) -> ProcessSnapshot {
        accounting.snapshot(of: sweep(), timestamp: Date(), limit: limit, membersPerGroup: membersPerGroup, order: order)
    }

    private func sweep() -> ProcessSweep {
        generation &+= 1
        let ticks = mach_absolute_time()
        // Count every process first. proc_listallpids(nil, 0) over-reports, so list for real.
        var total = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        while total >= pids.count, pids.count < 65_536 {
            pids = [pid_t](repeating: 0, count: pids.count * 2)
            total = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        }
        // Only the caller's own user is readable; asking about the rest just costs failing calls.
        let bytes = Int(proc_listpids(UInt32(PROC_UID_ONLY), uid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        let count = min(max(0, bytes) / MemoryLayout<pid_t>.size, pids.count)
        var samples: [ProcessCounters] = []
        samples.reserveCapacity(count)
        var info = rusage_info_v6()
        for index in 0..<count {
            let pid = pids[index]
            // A process that exited since the listing fails here and is skipped.
            guard pid > 0, readUsage(pid, &info) else { continue }
            let uuid = withUnsafeBytes(of: info.ri_uuid) {
                ($0.loadUnaligned(fromByteOffset: 0, as: UInt64.self), $0.loadUnaligned(fromByteOffset: 8, as: UInt64.self))
            }
            var identity: Identity
            if let cached = cache[pid], cached.start == info.ri_proc_start_abstime, cached.uuid == uuid {
                identity = cached
            } else {
                guard let parsed = Self.names(of: pid, pathBuffer: &pathBuffer) else { continue }
                identity = Identity(start: info.ri_proc_start_abstime, uuid: uuid, name: parsed.name, groupID: parsed.groupID, groupName: parsed.groupName, seen: generation)
            }
            identity.seen = generation
            cache[pid] = identity
            // The energy counter exists from RUSAGE_INFO_V6 on and stays 0 where the hardware has none.
            let energy = flavor == RUSAGE_INFO_V6 && info.ri_energy_nj > 0 ? info.ri_energy_nj : nil
            samples.append(ProcessCounters(pid: pid, startAbstime: info.ri_proc_start_abstime, name: identity.name,
                                           groupID: identity.groupID, groupName: identity.groupName,
                                           footprintBytes: info.ri_phys_footprint,
                                           cpuTimeNs: cpuNanoseconds(info),
                                           energyNJ: energy,
                                           diskReadBytes: info.ri_diskio_bytesread, diskWrittenBytes: info.ri_diskio_byteswritten))
        }
        // Drop the names of processes that are gone.
        if cache.count > samples.count {
            let live = generation
            cache = cache.filter { $0.value.seen == live }
        }
        let uptime = ProcessMetrics.nanoseconds(ticks: ticks, numer: clock.numer, denom: clock.denom)
        // The sweep's time in the unit of the start times it is compared with.
        let sameUnit = clock.numer == usage.numer && clock.denom == usage.denom
        let started = sameUnit ? ticks : ProcessMetrics.nanoseconds(ticks: uptime, numer: usage.denom, denom: usage.numer)
        return ProcessSweep(machTicks: started, uptimeNs: uptime,
                            processes: samples, totalProcessCount: max(total, samples.count))
    }

    /// Names from the executable path; when there is no path, from the kernel's name for the
    /// process (see `ProcessMetrics.identity(kernelName:status:)`). Nil for a zombie and for a
    /// process that exited since it was listed. Runs once per new process, not on every sweep.
    /// `GPUAppReader` names its processes with it too, so both lists group alike.
    static func names(of pid: pid_t, pathBuffer: inout [CChar]) -> (name: String, groupID: String, groupName: String)? {
        if proc_pidpath(pid, &pathBuffer, UInt32(pathBuffer.count)) > 0 {
            let path = pathBuffer.withUnsafeBufferPointer { $0.baseAddress.map { String(cString: $0) } ?? "" }
            let parsed = ProcessMetrics.identity(path: path)
            return parsed.name.isEmpty ? nil : parsed
        }
        // Zombies answer the usage call too (footprint 0) and have no path either: the status
        // tells them apart from a live process whose executable file is gone.
        var bsd = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bsd, size) == size else { return nil }
        let name = withUnsafeBytes(of: bsd.pbi_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let command = withUnsafeBytes(of: bsd.pbi_comm) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return ProcessMetrics.identity(kernelName: name.isEmpty ? command : name, status: bsd.pbi_status)
    }

    /// rusage_info_v6 extends v4 without moving its fields, so one buffer serves both flavors.
    private func readUsage(_ pid: pid_t, _ info: inout rusage_info_v6) -> Bool {
        let flavorNow = flavor
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, flavorNow, $0) }
        }
        if result == 0 { return true }
        if errno == EINVAL, flavor == RUSAGE_INFO_V6 {
            // A kernel without V6: use V4 from now on (no energy counter).
            flavor = RUSAGE_INFO_V4
            return readUsage(pid, &info)
        }
        return false
    }
}
