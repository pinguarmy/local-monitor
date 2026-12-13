import Foundation
import Darwin
import IOKit

// GPU time per app. Every process that uses the GPU holds connections (user clients) to the
// accelerator in the IORegistry; the driver names each one's process ("IOUserClientCreator" =
// "pid 412, WindowServer") and publishes the GPU time it has used so far ("AppUsage", one
// entry per graphics API with "accumulatedGPUTime" in nanoseconds). An app's share of a window
// is its GPU time over the window's length. Apple Silicon; other GPUs publish no such time.
// Only the current user's processes are listed, named and grouped like the process list;
// other users' processes (WindowServer, system services) are only counted.

/// One app's, or one executable's, GPU time over a window.
public struct GPUAppUsage: Codable, Sendable, Equatable, Identifiable {
    /// The same id as the app's `ProcessGroup`: "app:" plus the bundle name, or "exe:" plus the
    /// executable name. Contains no path.
    public let id: String
    public let name: String
    /// The group's processes that used the GPU in the window.
    public let processCount: Int
    /// GPU time over the window's length, in percent: 100 means the GPU worked for this app the
    /// whole time. Work that overlaps on the GPU can make the apps add up to more than the
    /// GPU's own utilization.
    public let gpuPercent: Double

    public init(id: String, name: String, processCount: Int, gpuPercent: Double) {
        self.id = id
        self.name = name
        self.processCount = processCount
        self.gpuPercent = gpuPercent
    }
}

public struct GPUAppSnapshot: Codable, Sendable, Equatable {
    public let timestamp: Date
    /// False when no GPU connection publishes its time (Intel and AMD graphics); then nothing
    /// else is known.
    public let isSupported: Bool
    /// The current user's apps that used the GPU in the window, busiest first, at most the
    /// number asked for. Empty on the first read: it is the baseline.
    public let apps: [GPUAppUsage]
    /// Apps that used the GPU in the window, before the list was cut.
    public let appCount: Int
    /// Processes of other users holding a GPU connection: counted, never named or measured.
    public let otherUserProcessCount: Int
    /// The window; nil on the first read and for a read too soon after the previous one.
    public let intervalSeconds: Double?
    public let limitations: [String]

    public init(timestamp: Date, isSupported: Bool, apps: [GPUAppUsage], appCount: Int, otherUserProcessCount: Int,
                intervalSeconds: Double?, limitations: [String]) {
        self.timestamp = timestamp
        self.isSupported = isSupported
        self.apps = apps
        self.appCount = appCount
        self.otherUserProcessCount = otherUserProcessCount
        self.intervalSeconds = intervalSeconds
        self.limitations = limitations
    }
}

/// One GPU connection of one process.
struct GPUClient: Equatable {
    /// The registry's number for the connection; never reused while the Mac is up, and a
    /// connection opened later always has a larger one.
    let entryID: UInt64
    let pid: Int32
    /// Everything the connection has used so far, in nanoseconds; 0 before its first GPU work.
    let gpuTimeNs: UInt64
    let isCurrentUser: Bool
    /// The process's group, for the current user's processes only.
    let groupID: String?
    let groupName: String?
}

struct GPUClientSweep {
    /// System uptime, which stops while the Mac sleeps, like the GPU.
    let uptime: Double
    let clients: [GPUClient]
}

enum GPUAppMetrics {
    static let limitations: [String] = [
        "GPU time comes from the GPU driver's own counter for each process's GPU connection (Apple Silicon); a share is GPU time over the window, and overlapping GPU work can make the shares add up to more than the GPU's utilization.",
        "Only the current user's processes are listed, grouped by app like the process list; processes of other users (WindowServer, system services) are counted, not measured. Paths are never reported."
    ]

    /// "pid 412, WindowServer" -> 412. Nil for anything else.
    static func creatorPID(_ value: Any?) -> Int32? {
        guard let text = value as? String, text.hasPrefix("pid "), let comma = text.firstIndex(of: ",") else { return nil }
        guard let pid = Int32(text[text.index(text.startIndex, offsetBy: 4)..<comma]), pid > 0 else { return nil }
        return pid
    }

    /// The connection's GPU time: "accumulatedGPUTime" added up over the entries of "AppUsage".
    /// 0 for an empty list; nil when the value is not a list (the driver publishes none).
    static func gpuTime(appUsage value: Any?) -> UInt64? {
        guard let entries = value as? [Any] else { return nil }
        var total: UInt64 = 0
        for case let entry as [String: Any] in entries {
            if let time = SystemMetrics.unsignedNumber(entry["accumulatedGPUTime"]) { total = SystemMetrics.saturatingAdd(total, time) }
        }
        return total
    }

    /// Groups the current user's connections and measures them against `baseline`. A connection
    /// in both sweeps counts its difference; one opened after the baseline (a larger registry
    /// number than any there) counts everything it used; any other counts nothing, because its
    /// share of the window is unknown. Without a baseline nothing is measured.
    static func snapshot(timestamp: Date, current: GPUClientSweep, baseline: GPUClientSweep?, limit: Int) -> GPUAppSnapshot {
        let others = Set(current.clients.filter { !$0.isCurrentUser }.map { $0.pid }).count
        guard let baseline, current.uptime > baseline.uptime else {
            return GPUAppSnapshot(timestamp: timestamp, isSupported: true, apps: [], appCount: 0, otherUserProcessCount: others,
                                  intervalSeconds: nil, limitations: limitations)
        }
        var before = [UInt64: UInt64](minimumCapacity: baseline.clients.count)
        for client in baseline.clients { before[client.entryID] = client.gpuTimeNs }
        let newest = baseline.clients.map { $0.entryID }.max()
        var totals: [String: (name: String, pids: Set<Int32>, nanoseconds: UInt64)] = [:]
        for client in current.clients where client.isCurrentUser {
            guard let id = client.groupID, let name = client.groupName else { continue }
            var used: UInt64 = 0
            if let old = before[client.entryID] {
                used = client.gpuTimeNs >= old ? client.gpuTimeNs - old : 0
            } else if let newest, client.entryID > newest {
                used = client.gpuTimeNs
            }
            guard used > 0 else { continue }
            var total = totals[id] ?? (name: name, pids: [], nanoseconds: 0)
            total.pids.insert(client.pid)
            total.nanoseconds = SystemMetrics.saturatingAdd(total.nanoseconds, used)
            totals[id] = total
        }
        let seconds = current.uptime - baseline.uptime
        let apps = totals.map { id, total in
            GPUAppUsage(id: id, name: total.name, processCount: total.pids.count,
                        gpuPercent: Double(total.nanoseconds) / 1_000_000_000 / seconds * 100)
        }.sorted { $0.gpuPercent != $1.gpuPercent ? $0.gpuPercent > $1.gpuPercent : $0.id < $1.id }
        return GPUAppSnapshot(timestamp: timestamp, isSupported: true, apps: Array(apps.prefix(max(0, limit))), appCount: apps.count,
                              otherUserProcessCount: others, intervalSeconds: seconds, limitations: limitations)
    }
}

/// Reads `GPUAppSnapshot`: one registry property per GPU connection, 0.35 to 0.4 ms of CPU with
/// 40 to 70 connections (M2, M5 Pro), plus the owner and name of each connection the first time
/// it is seen (1.4 ms for the first read).
/// Own one instance on a serial queue; the class is not Sendable and must not be called
/// concurrently.
public final class GPUAppReader {
    private struct Owner {
        let pid: Int32
        let isCurrentUser: Bool
        let groupID: String?
        let groupName: String?
        var seen: UInt32
    }

    private var owners = [UInt64: Owner]()
    private var generation: UInt32 = 0
    private var baseline: GPUClientSweep?
    private var pids = [pid_t](repeating: 0, count: 2048)
    private var pathBuffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    private let uid = geteuid()

    public init() {}

    /// Forgets the baseline and the names; the next read measures nothing.
    public func reset() {
        baseline = nil
        owners.removeAll()
    }

    /// The `limit` busiest apps since the previous read (at least `SystemReader.minimumDeltaInterval` before).
    public func read(limit: Int = 15) -> GPUAppSnapshot {
        let timestamp = Date()
        let uptime = ProcessInfo.processInfo.systemUptime
        guard let clients = sweep() else {
            baseline = nil
            return GPUAppSnapshot(timestamp: timestamp, isSupported: false, apps: [], appCount: 0, otherUserProcessCount: 0,
                                  intervalSeconds: nil, limitations: GPUAppMetrics.limitations)
        }
        let current = GPUClientSweep(uptime: uptime, clients: clients)
        let window = SystemMetrics.deltaWindow(now: uptime, baseline: baseline?.uptime)
        let snapshot = GPUAppMetrics.snapshot(timestamp: timestamp, current: current, baseline: window.elapsed == nil ? nil : baseline,
                                              limit: limit)
        if window.replacesBaseline { baseline = current }
        return snapshot
    }

    /// Every GPU connection now; nil when no accelerator publishes GPU time per connection.
    private func sweep() -> [GPUClient]? {
        generation &+= 1
        var accelerators: io_iterator_t = IO_OBJECT_NULL
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &accelerators) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(accelerators) }
        var clients: [GPUClient] = []
        var published = false
        var userPIDs: Set<pid_t>?
        while case let accelerator = IOIteratorNext(accelerators), accelerator != IO_OBJECT_NULL {
            defer { IOObjectRelease(accelerator) }
            var children: io_iterator_t = IO_OBJECT_NULL
            guard IORegistryEntryGetChildIterator(accelerator, kIOServicePlane, &children) == KERN_SUCCESS else { continue }
            defer { IOObjectRelease(children) }
            while case let child = IOIteratorNext(children), child != IO_OBJECT_NULL {
                defer { IOObjectRelease(child) }
                guard let id = IORegistry.entryID(child), let time = GPUAppMetrics.gpuTime(appUsage: IORegistry.property(child, "AppUsage")) else { continue }
                published = true
                guard let owner = owner(of: child, id: id, userPIDs: &userPIDs) else { continue }
                clients.append(GPUClient(entryID: id, pid: owner.pid, gpuTimeNs: time, isCurrentUser: owner.isCurrentUser,
                                         groupID: owner.groupID, groupName: owner.groupName))
            }
        }
        // Forget the connections that are gone.
        if owners.count > clients.count {
            let live = generation
            owners = owners.filter { $0.value.seen == live }
        }
        return published ? clients : nil
    }

    /// Who opened a connection, looked up once per connection. `userPIDs` is listed at most
    /// once per sweep, and only when a new connection appeared.
    private func owner(of client: io_registry_entry_t, id: UInt64, userPIDs: inout Set<pid_t>?) -> Owner? {
        if var known = owners[id] {
            known.seen = generation
            owners[id] = known
            return known
        }
        guard let pid = GPUAppMetrics.creatorPID(IORegistry.property(client, "IOUserClientCreator")) else { return nil }
        if userPIDs == nil { userPIDs = currentUserPIDs() }
        var owner = Owner(pid: pid, isCurrentUser: userPIDs?.contains(pid) ?? false, groupID: nil, groupName: nil, seen: generation)
        if owner.isCurrentUser {
            // A process that exited since the listing has no name and is skipped.
            guard let names = ProcessReader.names(of: pid, pathBuffer: &pathBuffer) else { return nil }
            owner = Owner(pid: pid, isCurrentUser: true, groupID: names.groupID, groupName: names.groupName, seen: generation)
        }
        owners[id] = owner
        return owner
    }

    private func currentUserPIDs() -> Set<pid_t> {
        var bytes = Int(proc_listpids(UInt32(PROC_UID_ONLY), uid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        while bytes >= pids.count * MemoryLayout<pid_t>.size, pids.count < 65_536 {
            pids = [pid_t](repeating: 0, count: pids.count * 2)
            bytes = Int(proc_listpids(UInt32(PROC_UID_ONLY), uid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        }
        return Set(pids.prefix(min(max(0, bytes) / MemoryLayout<pid_t>.size, pids.count)))
    }
}
