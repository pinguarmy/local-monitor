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
        var totalBytes: Double?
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
    /// Cells of the treemap before the rest is merged into one "other" cell.
    static let treemapLimit = 12

    static func make(snapshot: SystemSnapshot?, history: SystemHistory, processes: ProcessSnapshot?) -> MemoryPage {
        var page = MemoryPage.empty
        if let memory = snapshot?.memory {
            page.header = header(memory, history: history)
            page.composition = SystemPageModel.composition(memory)
        }
        if let processes {
            page.apps = apps(processes)
            page.unreadableCount = processes.unreadableProcessCount
            page.readableBytes = processes.readableFootprintBytes > 0 ? Double(processes.readableFootprintBytes) : nil
        }
        return page
    }

    static func header(_ memory: MemoryStats, history: SystemHistory) -> MemoryPage.Header {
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
        // The compression ratio leads the activity line: the header line has room for two items.
        var activityItems: [DSMetaItem] = []
        if let ratio = memory.compressionRatio, ratio.isFinite, ratio >= 1 {
            activityItems.append(.reading(L10n.compressionKey, String(format: "%.1f×", ratio)))
        }
        activityItems += activity(memory.activity)
        return MemoryPage.Header(value: DSFormat.gigabytes(used), sub: sub, meta: meta,
                                 activity: activityItems, samples: history.memoryUsedBytes.values,
                                 totalBytes: total)
    }

    /// "swap in 0.4/s out 1.2/s · pages in 12/s out 3/s", each pair only when it is not zero.
    static func activity(_ activity: MemoryActivity?) -> [DSMetaItem] {
        guard let activity else { return [] }
        func rate(_ value: Double) -> String? {
            guard value.isFinite, value >= 0.05 else { return nil }
            return (value >= 10 ? String(format: "%.0f", value) : String(format: "%.1f", value)) + "/s"
        }
        var items: [DSMetaItem] = []
        let swap = [(L10n.inKey, rate(activity.swapInsPerSecond)), (L10n.outKey, rate(activity.swapOutsPerSecond))]
            .compactMap { pair in pair.1.map { pair.0 + " " + $0 } }
        if !swap.isEmpty { items.append(DSMetaItem(key: L10n.swapKey, values: swap.map { .init(text: $0) })) }
        let pages = [(L10n.inKey, rate(activity.pageInsPerSecond)), (L10n.outKey, rate(activity.pageOutsPerSecond))]
            .compactMap { pair in pair.1.map { pair.0 + " " + $0 } }
        if !pages.isEmpty { items.append(DSMetaItem(key: L10n.pagesKey, values: pages.map { .init(text: $0) })) }
        return items
    }

    /// One `DSProcessApp` per group of the snapshot; its members are folded by name into the
    /// rows shown when the app is expanded ("Renderer × 12").
    static func apps(_ snapshot: ProcessSnapshot) -> [DSProcessApp] {
        snapshot.groups.map { group in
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
                    byName[entry.name] = DSProcessGroup(id: entry.name, name: entry.name, count: 1, cpuPercent: entry.cpuPercent,
                                                        memoryBytes: Double(entry.footprintBytes))
                }
            }
            // A single process named like its app adds nothing when expanded.
            let groups = order.compactMap { byName[$0] }
            let disclosed = groups.count == 1 && groups[0].count == 1 ? [] : groups
            return DSProcessApp(id: group.id, name: group.name, processCount: group.processCount,
                                cpuPercent: group.cpuPercent, memoryBytes: Double(group.footprintBytes), groups: disclosed)
        }
    }

    /// The treemap: the largest apps by footprint, then one cell for the rest.
    static func treemapItems(_ apps: [DSProcessApp]) -> [DSTreemapItem] {
        let sorted = DSProcessList.sorted(apps, by: DSProcessSort())
        var items = sorted.prefix(treemapLimit).compactMap { app -> DSTreemapItem? in
            guard let bytes = app.memoryBytes, bytes > 0 else { return nil }
            return DSTreemapItem(id: app.id, name: app.name, bytes: bytes)
        }
        let rest = sorted.dropFirst(treemapLimit).compactMap { $0.memoryBytes }.reduce(0, +)
        if rest > 0 {
            items.append(DSTreemapItem(id: DSProcessList.otherID, name: DSStrings.treemapOther, bytes: rest, isOther: true))
        }
        return items
    }
}
