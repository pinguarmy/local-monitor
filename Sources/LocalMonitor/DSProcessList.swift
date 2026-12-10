import Foundation

// The list logic of the per-app table, free of SwiftUI: sorting with stable ties, the set of
// expanded apps, an order that stays frozen while the pointer is over the table, and the rows
// that result. The page owns a `DSProcessListState` and feeds it the user's actions.

/// A group of processes inside an app ("Renderer × 12"); the page does the grouping.
struct DSProcessGroup: Equatable, Identifiable {
    /// Unique within its app.
    let id: String
    let name: String
    /// Processes in the group; more than one is shown as "name × count".
    var count: Int = 1
    /// Activity Monitor convention: 100 is one core.
    var cpuPercent: Double? = nil
    /// Footprint in bytes.
    var memoryBytes: Double? = nil
}

/// One app as the table takes it. A reading that was not obtained is nil and its cell is empty.
struct DSProcessApp: Equatable, Identifiable {
    /// Stable across samples (a bundle identifier or the name): expansion and the frozen order
    /// are kept by it. Unique: a second app with the same id is dropped.
    let id: String
    let name: String
    var processCount: Int? = nil
    /// Activity Monitor convention: 100 is one core.
    var cpuPercent: Double? = nil
    /// Footprint in bytes.
    var memoryBytes: Double? = nil
    /// The app's process groups; an app without groups has nothing to disclose.
    var groups: [DSProcessGroup] = []
    /// Average power of the app's processes in watts; shown on the expanded row ("≈ 1.8 W").
    var watts: Double? = nil
}

enum DSProcessSortKey: Equatable {
    case memory, cpu
}

struct DSProcessSort: Equatable {
    var key: DSProcessSortKey = .memory
    var ascending = false

    /// A click on a column header: the active column reverses, another column becomes active
    /// with the largest value first.
    func clicking(_ clicked: DSProcessSortKey) -> DSProcessSort {
        clicked == key ? DSProcessSort(key: key, ascending: !ascending) : DSProcessSort(key: clicked, ascending: false)
    }
}

/// What the user has done to the table in this session. Nothing here is persisted.
struct DSProcessListState: Equatable {
    var sort = DSProcessSort()
    /// Ids of the expanded apps.
    var expanded: Set<String> = []
    /// "Other apps" was opened: twelve more apps are listed.
    var showsMore = false
    /// App ids in the order they had when the pointer entered the table. While it is set the
    /// rows keep this order (their values still update), so a row never moves under the cursor.
    var frozenOrder: [String]? = nil

    var isFrozen: Bool { frozenOrder != nil }

    mutating func toggle(_ id: String) {
        if id == DSProcessList.otherID {
            showsMore.toggle()
        } else if expanded.contains(id) {
            expanded.remove(id)
        } else {
            expanded.insert(id)
        }
    }

    mutating func expand(_ id: String) {
        if id == DSProcessList.otherID { showsMore = true } else { expanded.insert(id) }
    }

    mutating func collapse(_ id: String) {
        if id == DSProcessList.otherID { showsMore = false } else { expanded.remove(id) }
    }

    /// The pointer entered the table: remember the order the rows have now.
    mutating func freeze(apps: [DSProcessApp]) {
        frozenOrder = DSProcessList.ordered(apps, state: self).map { $0.id }
    }

    /// The pointer left the table (or the page's 6 s limit passed): rows sort again.
    mutating func release() {
        frozenOrder = nil
    }

    /// A header click re-sorts at once, even with the pointer over the table: the user asked
    /// for a new order, so the frozen one is replaced by it.
    mutating func clickHeader(_ key: DSProcessSortKey, apps: [DSProcessApp]) {
        sort = sort.clicking(key)
        if isFrozen {
            frozenOrder = DSProcessList.sorted(apps, by: sort).map { $0.id }
        }
    }
}

/// One row of the table, ready to draw.
struct DSProcessRow: Equatable, Identifiable {
    enum Kind: Equatable {
        /// An app: 20 pt.
        case app
        /// A process group of an expanded app: 17 pt, with tree guides.
        case group
        /// "4 more": the groups beyond the three largest.
        case groupMore
        /// "Other apps · N more": 22 pt, after a rule.
        case other
    }

    let id: String
    let kind: Kind
    /// The app this row toggles: its own id for an app, `DSProcessList.otherID` for the bucket.
    var toggleID: String? = nil
    /// Position among the listed apps, starting at 0; the key of the attribution bar segment.
    var appIndex: Int? = nil
    /// Rank in the order shown, starting at 1.
    var rank: Int? = nil
    var name: String
    /// A quieter suffix of the name ("· 21 more").
    var detail: String? = nil
    /// The end of `name` that counts a group (" × 12"): drawn quieter than the name itself.
    var countSuffix: String? = nil
    var processCount: Int? = nil
    var cpuPercent: Double? = nil
    var memoryBytes: Double? = nil
    /// The row's memory relative to the largest row of the table, 0…1.
    var barFraction: Double? = nil
    /// The row holds more than the bars' scale (a bucket bar clamped at full length): its bar
    /// is drawn broken, never as long as a row that fills the scale (`DSProcessColumns.barFill`).
    var barOverflows = false
    var isExpandable = false
    var isExpanded = false
    /// The last group row of an app: its tree guide ends at the stub.
    var isLastChild = false

    /// A CPU value of 25 % of a core or more is emphasised.
    var isHot: Bool {
        guard kind == .app, let cpuPercent, cpuPercent.isFinite else { return false }
        return cpuPercent >= 25
    }

    static func height(_ kind: Kind) -> CGFloat {
        switch kind {
        case .app: return 20
        case .group, .groupMore: return 17
        case .other: return 22
        }
    }

    /// "Google Chrome, 1.02 GB, 18 processes, 38.6 percent CPU, collapsed"
    var spoken: String {
        var parts = [detail.map { "\(name) \($0)" } ?? name]
        if let memoryBytes, let memory = DSFormat.memory(memoryBytes) { parts.append(memory.spaced) }
        if let processCount { parts.append(DSStrings.processesSpoken(processCount)) }
        if let cpuPercent, let cpu = DSFormat.oneDecimal(cpuPercent) { parts.append(DSStrings.cpuSpoken(cpu)) }
        if isExpandable { parts.append(isExpanded ? DSStrings.expanded : DSStrings.collapsed) }
        return parts.joined(separator: DSStrings.listSeparator)
    }
}

/// Everything the table draws for one sample.
struct DSProcessTableContent: Equatable {
    /// App rows with the group rows of the expanded ones.
    var rows: [DSProcessRow] = []
    /// The "Other apps" bucket; nil when every app is listed.
    var other: DSProcessRow? = nil
    /// The caption under the table; nil without apps.
    var footnote: String? = nil
    /// Footprints of the listed apps in the order shown, and of the bucket: what the
    /// attribution bar and the treemap take.
    var listedBytes: [Double] = []
    var otherBytes: Double? = nil

    var isEmpty: Bool { rows.isEmpty && other == nil }
}

enum DSProcessList {
    /// Apps listed before "Other apps".
    static let defaultVisible = 8
    /// Apps added when "Other apps" is opened.
    static let moreStep = 12
    /// Process groups shown under an expanded app before "n more".
    static let groupLimit = 3
    static let otherID = "ds.other-apps"

    private static func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }

    private static func sum(_ values: [Double?]) -> Double? {
        let present = values.compactMap { finite($0) }
        return present.isEmpty ? nil : present.reduce(0, +)
    }

    /// Sorts by the active column. An app without that reading goes last in either direction.
    /// Ties are broken by the other column (largest first), then by name and id, so the order
    /// is the same for the same data however the input was ordered: rows with equal values
    /// (many apps sit at 0.0 % CPU) never swap between samples.
    static func sorted(_ apps: [DSProcessApp], by sort: DSProcessSort) -> [DSProcessApp] {
        func primary(_ app: DSProcessApp) -> Double? {
            finite(sort.key == .memory ? app.memoryBytes : app.cpuPercent)
        }
        func secondary(_ app: DSProcessApp) -> Double {
            finite(sort.key == .memory ? app.cpuPercent : app.memoryBytes) ?? -.infinity
        }
        return apps.sorted { a, b in
            switch (primary(a), primary(b)) {
            case (nil, .some): return false
            case (.some, nil): return true
            case (.some(let x), .some(let y)) where x != y: return sort.ascending ? x < y : x > y
            default: break
            }
            let (sa, sb) = (secondary(a), secondary(b))
            if sa != sb { return sa > sb }
            let (na, nb) = (a.name.lowercased(), b.name.lowercased())
            if na != nb { return na < nb }
            if a.name != b.name { return a.name < b.name }
            return a.id < b.id
        }
    }

    /// The order shown: sorted, or the frozen order with apps that appeared since appended in
    /// sorted order and apps that quit removed. An id given twice is listed once (its first
    /// place in the sorted order): rows are identified by id, and a repeated id would make
    /// SwiftUI reuse one row for two.
    static func ordered(_ apps: [DSProcessApp], state: DSProcessListState) -> [DSProcessApp] {
        var unique = Set<String>()
        let sortedApps = sorted(apps, by: state.sort).filter { unique.insert($0.id).inserted }
        guard let frozen = state.frozenOrder else { return sortedApps }
        var byID: [String: DSProcessApp] = [:]
        for app in sortedApps where byID[app.id] == nil { byID[app.id] = app }
        var seen = Set<String>()
        var result: [DSProcessApp] = []
        for id in frozen {
            if let app = byID[id], seen.insert(id).inserted { result.append(app) }
        }
        for app in sortedApps where !seen.contains(app.id) {
            seen.insert(app.id)
            result.append(app)
        }
        return result
    }

    /// Group rows of an expanded app: the three largest groups, then "n more" for the rest.
    static func groupRows(of app: DSProcessApp, scale: Double) -> [DSProcessRow] {
        let groups = app.groups.enumerated().sorted { a, b in
            let (ma, mb) = (finite(a.element.memoryBytes) ?? -.infinity, finite(b.element.memoryBytes) ?? -.infinity)
            return ma != mb ? ma > mb : a.offset < b.offset
        }.map { $0.element }
        func fraction(_ bytes: Double?) -> Double? {
            guard let bytes = finite(bytes), scale > 0 else { return nil }
            return min(1, max(0, bytes / scale))
        }
        var rows = groups.prefix(groupLimit).map { group in
            DSProcessRow(id: "\(app.id)/\(group.id)", kind: .group,
                         name: group.count > 1 ? DSStrings.grouped(group.name, count: group.count) : group.name,
                         countSuffix: group.count > 1 ? DSStrings.groupCount(group.count) : nil,
                         cpuPercent: finite(group.cpuPercent), memoryBytes: finite(group.memoryBytes),
                         barFraction: fraction(group.memoryBytes))
        }
        let rest = groups.dropFirst(groupLimit)
        if !rest.isEmpty {
            let memory = sum(rest.map { $0.memoryBytes })
            rows.append(DSProcessRow(id: "\(app.id)/more", kind: .groupMore,
                                     name: DSStrings.more(rest.reduce(0) { $0 + max(1, $1.count) }),
                                     cpuPercent: sum(rest.map { $0.cpuPercent }), memoryBytes: memory,
                                     barFraction: fraction(memory)))
        }
        if !rows.isEmpty { rows[rows.count - 1].isLastChild = true }
        return rows
    }

    /// The rows for one sample.
    ///
    /// Bars are scaled to the largest row including the "Other apps" bucket, so no row is ever
    /// off the scale. There is no "System" row and no total: a footprint includes the
    /// process's compressed and swapped pages, so footprints do not add up to RAM in use. The
    /// footnote says so, and names the processes that could not be read when there are any.
    static func content(apps: [DSProcessApp], state: DSProcessListState, unreadableCount: Int = 0) -> DSProcessTableContent {
        let all = ordered(apps, state: state)
        guard !all.isEmpty else { return DSProcessTableContent() }
        let limit = defaultVisible + (state.showsMore ? moreStep : 0)
        let listed = Array(all.prefix(limit))
        let rest = Array(all.dropFirst(limit))
        let otherMemory = sum(rest.map { $0.memoryBytes })
        let scale = max(listed.compactMap { finite($0.memoryBytes) }.max() ?? 0, otherMemory ?? 0)

        var rows: [DSProcessRow] = []
        for (index, app) in listed.enumerated() {
            let expandable = !app.groups.isEmpty
            let expanded = expandable && state.expanded.contains(app.id)
            let memory = finite(app.memoryBytes)
            rows.append(DSProcessRow(id: app.id, kind: .app, toggleID: expandable ? app.id : nil, appIndex: index,
                                     rank: index + 1, name: app.name,
                                     detail: expanded ? DSStrings.approximatePower(app.watts) : nil,
                                     processCount: app.processCount,
                                     cpuPercent: finite(app.cpuPercent), memoryBytes: memory,
                                     barFraction: memory.flatMap { scale > 0 ? min(1, max(0, $0 / scale)) : nil },
                                     isExpandable: expandable, isExpanded: expanded))
            if expanded { rows.append(contentsOf: groupRows(of: app, scale: scale)) }
        }

        var other: DSProcessRow?
        if !rest.isEmpty || (state.showsMore && all.count > defaultVisible) {
            let counts = rest.compactMap { $0.processCount }
            other = DSProcessRow(id: otherID, kind: .other, toggleID: otherID, name: DSStrings.otherApps,
                                 detail: rest.isEmpty ? nil : "· " + DSStrings.more(rest.count),
                                 processCount: counts.isEmpty ? nil : counts.reduce(0, +),
                                 cpuPercent: sum(rest.map { $0.cpuPercent }), memoryBytes: otherMemory,
                                 barFraction: otherMemory.flatMap { scale > 0 ? min(1, max(0, $0 / scale)) : nil },
                                 isExpandable: true, isExpanded: state.showsMore)
        }

        return DSProcessTableContent(rows: rows, other: other, footnote: footnote(unreadableCount: unreadableCount),
                                     listedBytes: listed.map { finite($0.memoryBytes) ?? 0 }, otherBytes: otherMemory)
    }

    /// The caption under the table. The second sentence is dropped when every process was read.
    static func footnote(unreadableCount: Int) -> String {
        guard unreadableCount > 0 else { return DSStrings.footprintNote }
        let joint = L10n.language == .english ? " " : ""
        return DSStrings.footprintNote + joint + DSStrings.unreadableNote(unreadableCount)
    }
}
