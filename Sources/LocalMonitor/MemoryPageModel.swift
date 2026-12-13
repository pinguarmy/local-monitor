import Foundation
import SystemCore

/// What the Memory tab shows. Footprints are attributed per app and scaled to their own sum:
/// a footprint includes compressed and swapped pages, so the apps can add up to more than the
/// kernel's "used" and there is no "system = used − apps" remainder (FINAL-SPEC O1).
struct MemoryPage: Equatable {
    struct Header: Equatable {
        /// "5.71" next to "GB".
        var value: String?
        var sub: String?
        var meta: [DSMetaItem]
        /// Swap and page traffic per second, only the parts that are not zero.
        var activity: [DSMetaItem]
        var samples: [Double?]
        var times: [Date]
        var totalBytes: Double?
        /// Samples across the trace, its time labels and the range they come from.
        var capacity: Int = SystemHistory.defaultCapacity
        var axis: DSTimeAxis = .twoMinutes
        var range: ChartRange = .twoMinutes
    }

    var header: Header?
    var composition: DSComposition?
    /// One app per row, in the reader's order; the table sorts them itself.
    var apps: [DSProcessApp]
    var unreadableCount: Int
    /// Sum of the readable footprints, for the "By app" header.
    var readableBytes: Double?

    static let empty = MemoryPage(apps: [], unreadableCount: 0)
}

enum MemoryPageModel {
    /// The note under the table or the map: the footprint sentence, then how many processes and
    /// threads there are and how many processes could not be read ("607 processes · 3,210
    /// threads · 286 processes of other accounts cannot be read."). Threads are the activity
    /// reader's; without a process read, the footprint sentence alone.
    static func processNote(_ processes: ProcessSnapshot?, threads: String?) -> String {
        guard let processes, processes.readableProcessCount > 0 else { return DSStrings.footprintNote }
        let count = L10n.processCountNote(processes: processes.readableProcessCount + processes.unreadableProcessCount,
                                          threads: threads, unreadable: processes.unreadableProcessCount)
        return DSStrings.footprintNote + L10n.sentenceGap + count
    }

    /// Cells of the treemap before the rest is merged into one "other" cell.
    /// Apps the map names before its remainder tile: the table's first page, so switching
    /// between list and map keeps which apps are named and what the rest is called.
    static let treemapLimit = DSProcessList.defaultVisible

    static func make(snapshot: SystemSnapshot?, history: SystemHistory, processes: ProcessSnapshot?,
                     carried: DeltaValues = .none) -> MemoryPage {
        make(snapshot: snapshot, history: history, processes: processes, apps: processes.map { MemoryPageModel.apps($0) } ?? [],
             carried: carried)
    }

    /// The same with the app rows already built from `processes` (the view keeps them per
    /// process snapshot, see `MemoryPageState.apps(from:)`). `carried` supplies the memory
    /// activity across a sampling restart (`SnapshotContinuity`).
    /// `history` is the window of `range`.
    static func make(snapshot: SystemSnapshot?, history: SystemHistory, processes: ProcessSnapshot?,
                     apps: [DSProcessApp], carried: DeltaValues = .none, range: ChartRange = .twoMinutes) -> MemoryPage {
        var page = MemoryPage.empty
        if let memory = snapshot?.memory {
            page.header = header(memory, history: history,
                                 activity: memory.activity ?? SnapshotContinuity.displayed(snapshot, carried: carried).memoryActivity,
                                 range: range)
            page.composition = SystemPageModel.composition(memory)
        }
        if let processes {
            page.apps = apps
            page.unreadableCount = processes.unreadableProcessCount
            page.readableBytes = processes.readableFootprintBytes > 0 ? Double(processes.readableFootprintBytes) : nil
        }
        return page
    }

    static func header(_ memory: MemoryStats, history: SystemHistory, activity: MemoryActivity? = nil,
                       range: ChartRange = .twoMinutes) -> MemoryPage.Header {
        let total = memory.totalBytes > 0 ? Double(memory.totalBytes) : nil
        let used = Double(memory.usedBytes)
        var sub: String?
        if let total, let totalText = DSFormat.gigabytes(total), let percent = DSFormat.percent(used / total * 100) {
            sub = L10n.ofTotal(totalText + " GB", percent: percent)
        }
        var meta: [DSMetaItem] = []
        if let pressure = SystemPageModel.pressureItem(memory.pressure) { meta.append(pressure) }
        if let swapUsed = memory.swapUsedBytes, let usedText = DSFormat.gigabytes(Double(swapUsed)) {
            if let swapTotal = memory.swapTotalBytes, swapTotal > 0, let totalText = DSFormat.gigabytes(Double(swapTotal)) {
                meta.append(DSMetaItem(key: L10n.swapKey, values: [.init(text: usedText, strong: true), .init(text: "/ \(totalText) GB")]))
            } else {
                meta.append(DSMetaItem(key: L10n.swapKey, values: [.init(text: usedText + " GB", strong: true)]))
            }
        }
        // The compression ratio leads the activity line, and the rate of compressions follows it
        // named for what it counts ("compression 2.1× · 40 pages/s") instead of as its own group.
        let activity = activity ?? memory.activity
        var activityItems: [DSMetaItem] = []
        var rates = Self.activity(activity)
        if let ratio = memory.compressionRatio, ratio.isFinite, ratio >= 1 {
            activityItems.append(.reading(L10n.compressionKey, String(format: "%.1f×", ratio)))
            if let pages = activity.flatMap({ rateNumber($0.compressionsPerSecond) }) {
                activityItems.append(.reading(nil, L10n.pagesPerSecond(pages)))
                rates.removeAll { $0.key == L10n.compressKey }
            }
        }
        activityItems += rates
        return MemoryPage.Header(value: DSFormat.gigabytes(used), sub: sub, meta: meta,
                                 activity: activityItems, samples: ChartTime.display(history.memoryUsedBytes.values),
                                 times: history.memoryUsedBytes.timestamps,
                                 totalBytes: total, capacity: history.memoryUsedBytes.capacity, axis: range.axis, range: range)
    }

    /// "swap in 0.4/s out 1.2/s · pages in 12/s out 3/s · compress 120/s", each rate only when
    /// it is not zero. In Chinese the groups have no key: "换入 0.4/s 换出 1.2/s · 页入 12/s".
    static func activity(_ activity: MemoryActivity?) -> [DSMetaItem] {
        guard let activity else { return [] }
        func rate(_ value: Double) -> String? { rateNumber(value).map { $0 + "/s" } }
        var items: [DSMetaItem] = []
        let swap = [(L10n.swapInKey, rate(activity.swapInsPerSecond)), (L10n.swapOutKey, rate(activity.swapOutsPerSecond))]
            .compactMap { pair in pair.1.map { pair.0 + " " + $0 } }
        if !swap.isEmpty { items.append(DSMetaItem(key: L10n.activityGroupKey(L10n.swapKey), values: swap.map { .init(text: $0) })) }
        let pages = [(L10n.pageInKey, rate(activity.pageInsPerSecond)), (L10n.pageOutKey, rate(activity.pageOutsPerSecond))]
            .compactMap { pair in pair.1.map { pair.0 + " " + $0 } }
        if !pages.isEmpty { items.append(DSMetaItem(key: L10n.activityGroupKey(L10n.pagesKey), values: pages.map { .init(text: $0) })) }
        if let compress = rate(activity.compressionsPerSecond) {
            items.append(DSMetaItem(key: L10n.compressKey, values: [.init(text: compress)]))
        }
        return items
    }

    /// "0.4", "12", "1,240": an activity rate per second without its unit; nil when it rounds
    /// to zero.
    static func rateNumber(_ value: Double) -> String? {
        guard value.isFinite, value >= 0.05 else { return nil }
        return value >= 10 ? MonitorFormat.grouped(Int(min(value, 1e15).rounded())) : String(format: "%.1f", value)
    }

    /// Whether a process group of the reader is an app ("app:<bundle id>") rather than an
    /// executable ("exe:<name>": a helper, daemon, agent or command-line tool).
    static func isApp(_ id: String) -> Bool { id.hasPrefix("app:") }

    /// The name a row shows. A well-known Apple helper named in reverse DNS gets a readable
    /// label ("com.apple.WebKit.WebContent" → "WebKit (Web Content)", `helperLabel`); any other
    /// executable so named drops a leading "com.apple." ("CoreServices.UIAgent"), so it fits
    /// the name column. Ids and copied names keep the executable's own name.
    static func displayName(_ name: String, isApp: Bool) -> String {
        guard !isApp else { return name }
        if let label = helperLabel(name) { return label }
        let prefix = "com.apple."
        guard name.hasPrefix(prefix), name.count > prefix.count else { return name }
        return String(name.dropFirst(prefix.count))
    }

    /// Readable labels for Apple helper executables that run outside any app bundle, matched
    /// on whole name components ("com.apple.WebKit.WebContent" and
    /// "com.apple.WebKit.WebContent.CaptivePortal", not "com.apple.WebKit.WebContentX"). Only
    /// the executable name is used: nothing is looked up.
    static func helperLabel(_ name: String) -> String? {
        // Every known name is under "com.apple."; most of the few hundred executables of a
        // process read are not, and they are rejected here without touching the table.
        guard name.hasPrefix(applePrefix) else { return nil }
        for entry in knownHelpers where name == entry.prefix || name.hasPrefix(entry.dotted) {
            return L10n.tr(en: entry.en, zh: entry.zh)
        }
        return nil
    }

    private static let applePrefix = "com.apple."

    /// Built once: `helperLabel` runs for every group and member of each process read.
    private static let knownHelpers: [(prefix: String, dotted: String, en: String, zh: String)] = [
        ("com.apple.WebKit.WebContent", "WebKit (Web Content)", "WebKit（网页内容）"),
        ("com.apple.WebKit.Networking", "WebKit (Networking)", "WebKit（网络）"),
        ("com.apple.WebKit.GPU", "WebKit (GPU)", "WebKit（GPU）"),
        ("com.apple.WebKit.Model", "WebKit (Model)", "WebKit（模型）"),
        ("com.apple.Virtualization.VirtualMachine", "Virtualization (Virtual Machine)", "虚拟化（虚拟机）"),
        ("com.apple.appkit.xpc.openAndSavePanelService", "Open and Save Panel", "打开与存储面板"),
        ("com.apple.quicklook.ThumbnailsAgent", "Quick Look (Thumbnails)", "快速查看（缩略图）"),
        ("com.apple.dock.extra", "Dock (Extra)", "程序坞（扩展）"),
    ].map { (prefix: $0.0, dotted: $0.0 + ".", en: $0.1, zh: $0.2) }

    /// One `DSProcessApp` per group of the snapshot; its members are folded by name into the
    /// rows shown when the app is expanded ("Renderer × 12"). `carriedCPU` stands in for the
    /// CPU of a group that has none yet (`ProcessStore.carriedCPU`).
    static func apps(_ snapshot: ProcessSnapshot, carriedCPU: [String: Double] = [:]) -> [DSProcessApp] {
        snapshot.groups.map { group in
            let groupIsApp = isApp(group.id)
            var byName: [String: DSProcessGroup] = [:]
            var order: [String] = []
            for entry in group.processes {
                if var existing = byName[entry.name] {
                    existing.count += 1
                    existing.memoryBytes = (existing.memoryBytes ?? 0) + Double(entry.footprintBytes)
                    if let cpu = entry.cpuPercent { existing.cpuPercent = (existing.cpuPercent ?? 0) + cpu }
                    byName[entry.name] = existing
                } else {
                    order.append(entry.name)
                    byName[entry.name] = DSProcessGroup(id: entry.name, name: displayName(entry.name, isApp: false), count: 1,
                                                        cpuPercent: entry.cpuPercent,
                                                        memoryBytes: Double(entry.footprintBytes))
                }
            }
            // A single process named like its app adds nothing when expanded.
            let groups = order.compactMap { byName[$0] }
            let disclosed = groups.count == 1 && groups[0].count == 1 ? [] : groups
            return DSProcessApp(id: group.id, name: displayName(group.name, isApp: groupIsApp), processCount: group.processCount,
                                cpuPercent: group.cpuPercent ?? carriedCPU[group.id], memoryBytes: Double(group.footprintBytes),
                                groups: disclosed, watts: group.powerWatts)
        }
    }

    /// The table for one sample: `DSProcessList.content` with two corrections of this page.
    ///
    /// - Bars are scaled to the largest listed row (FINAL-SPEC O1), not to the bucket: on a
    ///   real Mac "Other" holds a few hundred groups and outweighs any app several times over,
    ///   which would shrink every app bar to a sliver. A bucket beyond that scale is drawn as
    ///   a broken bar (`DSProcessRow.barOverflows`), never as long as the largest app's.
    /// - The bucket is "Others" (and so is what VoiceOver reads for it on the attribution
    ///   bar): on a real Mac it always holds helpers and tools as well as apps.
    static func table(apps: [DSProcessApp], state: DSProcessListState, unreadableCount: Int) -> DSProcessTableContent {
        var content = DSProcessList.content(apps: apps, state: state, unreadableCount: unreadableCount)
        func fraction(_ bytes: Double?, _ scale: Double) -> Double? {
            guard let bytes, bytes.isFinite, scale > 0 else { return nil }
            return min(1, max(0, bytes / scale))
        }
        if let scale = content.rows.filter({ $0.kind == .app }).compactMap({ $0.memoryBytes }).filter({ $0.isFinite }).max(),
           scale > 0 {
            for index in content.rows.indices {
                content.rows[index].barFraction = fraction(content.rows[index].memoryBytes, scale)
            }
            if let other = content.other {
                content.other?.barFraction = fraction(other.memoryBytes, scale)
                content.other?.barOverflows = (other.memoryBytes ?? 0) > scale
            }
        }
        if content.other != nil { content.other?.name = L10n.otherProcesses }
        return content
    }

    /// What a row's context menu copies: the row's own name and the PIDs behind that row. An
    /// app row copies the app's name and every PID of the app; a process-group row ("Renderer
    /// × 12") copies its process name and only the PIDs of the processes with that name.
    struct CopyTarget: Equatable {
        var name: String
        var pids: [Int32]
    }

    static func copyTarget(rowID: String, kind: DSProcessRow.Kind, snapshot: ProcessSnapshot?) -> CopyTarget? {
        guard let snapshot else { return nil }
        switch kind {
        case .app:
            guard let group = snapshot.groups.first(where: { $0.id == rowID }) else { return nil }
            return CopyTarget(name: group.name, pids: group.processes.map { $0.pid })
        case .group:
            for group in snapshot.groups where rowID.hasPrefix(group.id + "/") {
                let name = String(rowID.dropFirst(group.id.count + 1))
                let pids = group.processes.filter { $0.name == name }.map { $0.pid }
                if !pids.isEmpty { return CopyTarget(name: name, pids: pids) }
            }
            return nil
        case .groupMore, .other:
            return nil
        }
    }

    /// The treemap: the largest apps by footprint, then one cell for the rest.
    static func treemapItems(_ apps: [DSProcessApp]) -> [DSTreemapItem] {
        let sorted = DSProcessList.sorted(apps, by: DSProcessSort())
        var items = sorted.prefix(treemapLimit).compactMap { app -> DSTreemapItem? in
            guard let bytes = app.memoryBytes, bytes > 0 else { return nil }
            return DSTreemapItem(id: app.id, name: app.name, bytes: bytes)
        }
        let remainder = sorted.dropFirst(treemapLimit)
        let rest = remainder.compactMap { $0.memoryBytes }.reduce(0, +)
        if rest > 0 {
            items.append(DSTreemapItem(id: DSProcessList.otherID, name: L10n.otherProcesses, bytes: rest, isOther: true))
        }
        return items
    }
}
