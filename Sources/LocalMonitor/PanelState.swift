import AppKit
import Combine

// Session-only UI state of the panel. Views hold no @State: everything a click changes lives
// in one of these app-owned objects, so the harness and the checks can drive it, and a view
// observes only the object whose state it draws.

/// Pin, click-to-copy feedback and the panel's view toggles.
@MainActor
final class PanelUIState: ObservableObject {
    /// The popover stays open when it loses focus (`AppDelegate` applies it).
    @Published private(set) var pinned = false
    /// What was copied last, shown in the footer for `feedbackDuration`.
    @Published private(set) var copied: String?
    static let feedbackDuration: TimeInterval = 1
    private let pasteboard: (String) -> Void
    private var feedbackReset: DispatchWorkItem?

    /// `pasteboard` replaces the general pasteboard in the checks.
    init(pasteboard: ((String) -> Void)? = nil) {
        self.pasteboard = pasteboard ?? { text in
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }
    }

    func setPinned(_ pinned: Bool) {
        if pinned != self.pinned { self.pinned = pinned }
    }

    /// Copies "label value" as plain text and says so in the footer for a second.
    func copy(_ text: String) {
        guard !text.isEmpty else { return }
        pasteboard(text)
        copied = text
        feedbackReset?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.copied = nil
                self?.feedbackReset = nil
            }
        }
        feedbackReset = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.feedbackDuration, execute: work)
    }
}

/// The plot position under the pointer on each chart. A chart's section header swaps its meta
/// for the read-out of the sample at that position, rebuilt from the chart's current samples
/// on every render: a resting pointer follows each new sample (the window shifts under it)
/// instead of keeping the value it first saw.
@MainActor
final class ChartHoverState: ObservableObject {
    enum Chart: Hashable {
        case cpu, memory, network, batteryPower
    }

    @Published private(set) var slots: [Chart: Int] = [:]

    func set(_ chart: Chart, slot: Int?) {
        guard slots[chart] != slot else { return }
        slots[chart] = slot
    }

    func slot(_ chart: Chart) -> Int? { slots[chart] }

    /// Forgets every pointer position. A chart that leaves the screen under a resting pointer
    /// (the panel closes, ⌘1–⌘4) gets no "ended" hover phase, and its header would show the
    /// frozen read-out instead of its meta when it comes back.
    func clear() {
        if !slots.isEmpty { slots = [:] }
    }
}

/// The System tab's per-core block: segmented bars now, or the heat strip of the window. It
/// also keeps the "Top" lines it built (not published), once per process snapshot: the
/// processes change every third system sample, and sorting a few hundred groups twice on
/// every sample is wasted work.
@MainActor
final class SystemPageState: ObservableObject {
    @Published private(set) var showsCoreHistory = false
    private var topsCache: (store: ObjectIdentifier, revision: Int, tops: SystemTops)?
    /// How many times the "Top" lines were built (the checks count them).
    private(set) var topBuilds = 0

    func setCoreHistory(_ shows: Bool) {
        if shows != showsCoreHistory { showsCoreHistory = shows }
    }

    func tops(from store: ProcessStore) -> SystemTops {
        let key = ObjectIdentifier(store)
        if let cache = topsCache, cache.store == key, cache.revision == store.revision { return cache.tops }
        let tops = SystemPageModel.tops(store.snapshot, carriedCPU: store.carriedCPU)
        topsCache = (store: key, revision: store.revision, tops: tops)
        topBuilds += 1
        return tops
    }
}

/// The app row under the pointer and the row selected with the keyboard or a treemap click.
/// A small object of its own: a hover change re-renders the rows, the attribution bar and the
/// treemap that observe it, not the page that builds the table.
@MainActor
final class MemoryHighlightState: ObservableObject {
    @Published private(set) var hoveredID: String?
    @Published private(set) var selectedID: String?

    func setHovered(_ id: String?) {
        if id != hoveredID { hoveredID = id }
    }

    func select(_ id: String?) {
        if id != selectedID { selectedID = id }
    }

    /// The row drawn highlighted: the hovered one, else the selected one.
    var activeID: String? { hoveredID ?? selectedID }
}

/// The Memory tab's table and treemap: sort, expansion, keyboard selection, the list | map
/// toggle and the frozen order while the pointer is over the table. It also keeps the last
/// app list and table it built (not published), so a sample of the system store, which does
/// not change the process list, does not rebuild them.
@MainActor
final class MemoryPageState: ObservableObject {
    enum ViewMode: Int {
        case list, map
    }

    /// The order stays frozen at most this long under a resting pointer.
    nonisolated static let freezeLimit: TimeInterval = 6
    @Published private(set) var list = DSProcessListState()
    @Published private(set) var mode = ViewMode.list
    let highlight = MemoryHighlightState()
    private var release: DispatchWorkItem?
    private let freezeLimit: TimeInterval
    private var appsCache: (store: ObjectIdentifier, revision: Int, apps: [DSProcessApp])?
    private var tableCache: (store: ObjectIdentifier, revision: Int, list: DSProcessListState, content: DSProcessTableContent)?
    /// How many times the app list and the table were built (the checks count them).
    private(set) var appBuilds = 0
    private(set) var tableBuilds = 0

    init(freezeLimit: TimeInterval = MemoryPageState.freezeLimit) {
        self.freezeLimit = freezeLimit
    }

    var hoveredID: String? { highlight.hoveredID }
    var selectedID: String? { highlight.selectedID }

    /// The rows of the store's current process snapshot, built once per snapshot.
    func apps(from store: ProcessStore) -> [DSProcessApp] {
        let key = ObjectIdentifier(store)
        if let cache = appsCache, cache.store == key, cache.revision == store.revision { return cache.apps }
        let apps = store.snapshot.map { MemoryPageModel.apps($0, carriedCPU: store.carriedCPU) } ?? []
        appsCache = (store: key, revision: store.revision, apps: apps)
        appBuilds += 1
        return apps
    }

    /// The table of the store's current snapshot in the current sort and expansion, built once
    /// per snapshot and list state.
    func table(from store: ProcessStore) -> DSProcessTableContent {
        let key = ObjectIdentifier(store)
        if let cache = tableCache, cache.store == key, cache.revision == store.revision, cache.list == list {
            return cache.content
        }
        let content = MemoryPageModel.table(apps: apps(from: store), state: list,
                                            unreadableCount: store.snapshot?.unreadableProcessCount ?? 0)
        tableCache = (store: key, revision: store.revision, list: list, content: content)
        tableBuilds += 1
        return content
    }

    func setMode(_ mode: ViewMode) {
        if mode != self.mode { self.mode = mode }
    }

    func sort(_ key: DSProcessSortKey, apps: [DSProcessApp]) {
        list.clickHeader(key, apps: apps)
    }

    func toggle(_ id: String) {
        list.toggle(id)
    }

    func setHovered(_ id: String?) {
        highlight.setHovered(id)
    }

    /// The pointer entered or left the table. Entering freezes the order for at most
    /// `freezeLimit`; leaving releases it at once.
    func tableHover(_ inside: Bool, apps: [DSProcessApp]) {
        release?.cancel()
        release = nil
        if inside {
            if !list.isFrozen { list.freeze(apps: apps) }
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.releaseOrder() }
            }
            release = work
            DispatchQueue.main.asyncAfter(deadline: .now() + freezeLimit, execute: work)
        } else {
            releaseOrder()
            setHovered(nil)
        }
    }

    func releaseOrder() {
        release?.cancel()
        release = nil
        if list.isFrozen { list.release() }
    }

    /// A click on a table row: an app row becomes the selection (so ↑ ↓ ← → start from it)
    /// and an expandable row opens or closes.
    func tap(_ row: DSProcessRow) {
        if row.kind == .app { highlight.select(row.id) }
        if let id = row.toggleID { list.toggle(id) }
    }

    /// Selects an app (a treemap cell that was clicked).
    func select(_ id: String) {
        highlight.select(id)
    }

    /// ↑ / ↓: moves the selection through the visible app rows.
    func moveSelection(by step: Int, rows: [DSProcessRow]) {
        let ids = rows.filter { $0.kind == .app }.map { $0.id }
        guard !ids.isEmpty else { return }
        let current = selectedID.flatMap { ids.firstIndex(of: $0) }
        let next = current.map { min(ids.count - 1, max(0, $0 + step)) } ?? (step > 0 ? 0 : ids.count - 1)
        highlight.select(ids[next])
    }

    /// → expands the selected app, ← collapses it.
    func setSelectedExpanded(_ expanded: Bool) {
        guard let selectedID else { return }
        if expanded { list.expand(selectedID) } else { list.collapse(selectedID) }
    }
}
