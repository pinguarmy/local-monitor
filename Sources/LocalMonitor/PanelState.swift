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

/// The sample under the pointer on each chart. A chart's section header swaps its meta for
/// the read-out of that sample while the pointer is on it.
@MainActor
final class ChartHoverState: ObservableObject {
    enum Chart: Hashable {
        case cpu, memory, network, batteryPower
    }

    @Published private(set) var readings: [Chart: DSChartReading] = [:]

    func set(_ chart: Chart, _ reading: DSChartReading?) {
        guard readings[chart] != reading else { return }
        readings[chart] = reading
    }

    func reading(_ chart: Chart) -> DSChartReading? { readings[chart] }
}

/// The System tab's per-core block: segmented bars now, or the heat strip of the window.
@MainActor
final class SystemPageState: ObservableObject {
    @Published private(set) var showsCoreHistory = false

    func setCoreHistory(_ shows: Bool) {
        if shows != showsCoreHistory { showsCoreHistory = shows }
    }
}

/// The Memory tab's table and treemap: sort, expansion, keyboard selection, the list | map
/// toggle and the frozen order while the pointer is over the table.
@MainActor
final class MemoryPageState: ObservableObject {
    enum ViewMode: Int {
        case list, map
    }

    /// The order stays frozen at most this long under a resting pointer.
    nonisolated static let freezeLimit: TimeInterval = 6
    @Published private(set) var list = DSProcessListState()
    @Published private(set) var mode = ViewMode.list
    @Published private(set) var hoveredID: String?
    @Published private(set) var selectedID: String?
    private var release: DispatchWorkItem?
    private let freezeLimit: TimeInterval

    init(freezeLimit: TimeInterval = MemoryPageState.freezeLimit) {
        self.freezeLimit = freezeLimit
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
        if id != hoveredID { hoveredID = id }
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

    /// Selects an app (a treemap cell that was clicked).
    func select(_ id: String) {
        if id != selectedID { selectedID = id }
    }

    /// ↑ / ↓: moves the selection through the visible app rows.
    func moveSelection(by step: Int, rows: [DSProcessRow]) {
        let ids = rows.filter { $0.kind == .app }.map { $0.id }
        guard !ids.isEmpty else { return }
        let current = selectedID.flatMap { ids.firstIndex(of: $0) }
        let next = current.map { min(ids.count - 1, max(0, $0 + step)) } ?? (step > 0 ? 0 : ids.count - 1)
        selectedID = ids[next]
    }

    /// → expands the selected app, ← collapses it.
    func setSelectedExpanded(_ expanded: Bool) {
        guard let selectedID else { return }
        if expanded { list.expand(selectedID) } else { list.collapse(selectedID) }
    }
}
