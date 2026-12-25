import AppKit
import Combine

// Developer mode's state: the switch, the stored layout with its edits and undo, and the
// session-only state of edit mode. Views hold no @State (it does not compile in the direct
// build); everything lives in these app-owned objects, as the rest of the panel's state does.

/// "Developer Mode" in the ⋯ menu: off unless the user turned it on. Only an explicit choice is
/// written to UserDefaults (key `DeveloperMode`); `--developer-mode on|off` applies to one run.
@MainActor
final class DeveloperModeSettings: ObservableObject {
    static let defaultsKey = "DeveloperMode"

    @Published private(set) var enabled: Bool
    /// Called after a change (the panel's demand follows it).
    var changed: () -> Void = {}
    private let defaults: UserDefaults
    private let persists: Bool

    init(defaults: UserDefaults = .standard, override: Bool? = nil) {
        self.defaults = defaults
        persists = override == nil
        enabled = override ?? defaults.bool(forKey: Self.defaultsKey)
    }

    func setEnabled(_ enabled: Bool) {
        guard enabled != self.enabled else { return }
        self.enabled = enabled
        if persists { defaults.set(enabled, forKey: Self.defaultsKey) }
        changed()
    }
}

/// The custom layout, stored as JSON in UserDefaults (key `CustomLayout`) after every edit,
/// with the selected tab (for the session) and an undo history in memory.
@MainActor
final class CustomLayoutStore: ObservableObject {
    static let defaultsKey = "CustomLayout"
    /// Snapshots kept for ⌘Z.
    static let undoLimit = 50

    @Published private(set) var layout: CustomLayout
    @Published private(set) var selectedTab = 0
    private(set) var undoStack: [CustomLayout] = []
    private(set) var redoStack: [CustomLayout] = []
    /// Called after the layout or the selected tab changed.
    var changed: () -> Void = {}
    private let defaults: UserDefaults
    private let persists: Bool

    /// `override` (a harness layout) is shown and edited but never stored.
    init(defaults: UserDefaults = .standard, override: CustomLayout? = nil) {
        self.defaults = defaults
        persists = override == nil
        layout = Self.offered(override ?? defaults.data(forKey: Self.defaultsKey).flatMap(CustomLayout.decode) ?? .standard)
    }

    /// `layout` with every block in a size it is offered in here (`sizes`): a stored or pasted
    /// size it is no longer offered in (Cores 4×3 where 4×2 holds this Mac's cores) becomes
    /// the nearest one it is.
    static func offered(_ layout: CustomLayout, facts: MachineFacts = .current) -> CustomLayout {
        var layout = layout
        for tab in layout.tabs.indices {
            for index in layout.tabs[tab].items.indices {
                let item = layout.tabs[tab].items[index]
                layout.tabs[tab].items[index].size = item.size.nearest(in: sizes(item.kind, columns: 12, facts: facts))
            }
        }
        return layout
    }

    private var tabIndex: Int { min(max(0, selectedTab), layout.tabs.count - 1) }
    var tab: LayoutTab { layout.tabs[tabIndex] }
    /// What the selected tab's blocks need read.
    var demand: SamplingDemand { tab.demand }
    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    func select(tab index: Int) {
        guard layout.tabs.indices.contains(index), index != selectedTab else { return }
        selectedTab = index
        changed()
    }

    /// Keeps the layout as it is now for ⌘Z: before an edit, or once before the many small
    /// edits of a drag. A new edit clears what ⇧⌘Z could redo.
    func checkpoint() {
        undoStack.append(layout)
        if undoStack.count > Self.undoLimit { undoStack.removeFirst(undoStack.count - Self.undoLimit) }
        redoStack = []
    }

    /// Applies a change; nothing happens when it changes nothing. `undoable` false for the
    /// moves of a drag, whose checkpoint was taken when it began.
    func edit(undoable: Bool = true, _ change: (inout CustomLayout) -> Void) {
        var next = layout
        change(&next)
        guard next != layout else { return }
        if undoable { checkpoint() }
        apply(next)
    }

    func undo() {
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(layout)
        apply(previous)
    }

    func redo() {
        guard let next = redoStack.popLast() else { return }
        undoStack.append(layout)
        apply(next)
    }

    /// Goes back to the last checkpoint with nothing to redo: a block dragged out of the
    /// library and then off the grid again was never added.
    func discard() {
        guard let previous = undoStack.popLast() else { return }
        apply(previous)
    }

    private func apply(_ next: CustomLayout) {
        layout = next
        if selectedTab >= next.tabs.count { selectedTab = next.tabs.count - 1 }
        if persists { defaults.set(next.json, forKey: Self.defaultsKey) }
        changed()
    }

    // MARK: Blocks of the selected tab

    func item(_ id: UUID) -> LayoutItem? { tab.items.first { $0.id == id } }
    func index(of id: UUID) -> Int? { tab.items.firstIndex { $0.id == id } }

    /// Adds a block in the first size offered for it, at the end or before `index`.
    @discardableResult
    func add(_ kind: BlockKind, at index: Int? = nil) -> UUID? {
        guard tab.items.count < CustomLayout.maxItems else { return nil }
        let item = LayoutItem(kind, size: Self.sizes(kind, columns: 4).first)
        let tab = tabIndex
        edit { layout in
            let count = layout.tabs[tab].items.count
            layout.tabs[tab].items.insert(item, at: min(max(0, index ?? count), count))
        }
        return item.id
    }

    func remove(_ id: UUID) {
        let tab = tabIndex
        edit { $0.tabs[tab].items.removeAll { $0.id == id } }
    }

    func move(_ id: UUID, to index: Int, undoable: Bool = true) {
        let tab = tabIndex
        edit(undoable: undoable) { layout in
            guard let from = layout.tabs[tab].items.firstIndex(where: { $0.id == id }) else { return }
            let item = layout.tabs[tab].items.remove(at: from)
            layout.tabs[tab].items.insert(item, at: min(max(0, index), layout.tabs[tab].items.count))
        }
    }

    /// Moves a block one place earlier (-1) or later (1).
    func move(_ id: UUID, by step: Int) {
        guard let index = index(of: id) else { return }
        move(id, to: index + step)
    }

    func resize(_ id: UUID, to size: BlockSize, undoable: Bool = true) {
        let tab = tabIndex
        edit(undoable: undoable) { layout in
            guard let index = layout.tabs[tab].items.firstIndex(where: { $0.id == id }),
                  layout.tabs[tab].items[index].kind.sizes.contains(size) else { return }
            layout.tabs[tab].items[index].size = size
        }
    }

    /// The next (or previous) size the block takes on a grid `columns` wide; from a size that
    /// is not offered here, the first that is.
    func cycleSize(_ id: UUID, by step: Int = 1, columns: Int) {
        guard let item = item(id) else { return }
        let sizes = Self.sizes(item.kind, columns: columns)
        let current = sizes.firstIndex(of: item.size)
        guard let next = current.map({ sizes[($0 + step + sizes.count) % sizes.count] }) ?? sizes.first else { return }
        resize(id, to: next)
    }

    /// The sizes offered for a kind on a grid `columns` wide: those that fit it, and for the
    /// core bars only the shortest that holds a bar for each of this Mac's cores (a taller
    /// one would only add empty rows; a layout from another Mac keeps its size).
    static func sizes(_ kind: BlockKind, columns: Int, facts: MachineFacts = .current) -> [BlockSize] {
        let sizes = kind.sizes.filter { $0.isSection || $0.width <= columns }
        guard kind == .cores, let tallest = sizes.last else { return sizes }
        let height = CoresBlock.barsHeight(facts)
        return [sizes.first { BlockMetrics.body(rows: $0.height) >= height } ?? tallest]
    }

    func setRange(_ id: UUID, _ range: ChartRange) {
        let tab = tabIndex
        edit { layout in
            guard let index = layout.tabs[tab].items.firstIndex(where: { $0.id == id }) else { return }
            layout.tabs[tab].items[index].range = range
        }
    }

    // MARK: Tabs

    func addTab() {
        guard layout.tabs.count < CustomLayout.maxTabs else { return }
        edit { $0.tabs.append(LayoutTab()) }
        select(tab: layout.tabs.count - 1)
    }

    /// An empty name gives a standard tab its own name back.
    func renameTab(_ index: Int, to name: String) {
        guard layout.tabs.indices.contains(index) else { return }
        let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(CustomLayout.maxNameLength))
        let name = trimmed == layout.tabs[index].page?.label ? "" : trimmed
        edit { $0.tabs[index].name = name }
    }

    /// Deletes a tab; the last one stays.
    func deleteTab(_ index: Int) {
        guard layout.tabs.count > 1, layout.tabs.indices.contains(index) else { return }
        if index < selectedTab { selectedTab -= 1 }
        edit { $0.tabs.remove(at: index) }
    }

    // MARK: Whole layout

    func reset() { edit { $0 = .standard } }

    /// Replaces the layout with one read from `text`; false (and no change) when it is not one.
    func paste(_ text: String) -> Bool {
        guard let layout = CustomLayout.decode(Data(text.utf8)) else { return false }
        edit { $0 = Self.offered(layout) }
        return true
    }
}

/// Developer mode as the panel sees it: the switch, the layout and edit mode. Owned by
/// `PanelPageStates`; the app attaches its `MonitorModel`, whose reads then follow the
/// visible tab's blocks (`demandOverride`) while developer mode is on.
@MainActor
final class CustomPanelState: ObservableObject {
    let developer: DeveloperModeSettings
    let layout: CustomLayoutStore
    @Published private(set) var editing = false
    @Published private(set) var showsLibrary = false
    /// The block the keyboard acts on in edit mode, and the one under the pointer: those two
    /// show their size and remove keys.
    @Published var focused: UUID?
    @Published private(set) var hovered: UUID?
    /// The tab whose name is being edited, and the text so far.
    @Published private(set) var renaming: Int?
    @Published var renameText = ""
    /// The same tab by identity: its place changes when a tab before it is deleted.
    private(set) var renamingTab: UUID?
    /// A note in the footer for a moment ("layout copied").
    @Published private(set) var note: String?
    /// Opens and closes the panel's window (set by the app; nil in previews and checks).
    var openWindow: (() -> Void)?
    var closeWindow: (() -> Void)?
    /// Where the visible tab's blocks are in the panel, and the library (`libraryFrame`), while
    /// editing: drags find their target. Those of the panel being edited, the popover or the
    /// window: both can be open at once (a pinned popover), each with places of its own.
    var frames: [UUID: CGRect] {
        get { panelFrames[editsWindow] ?? [:] }
        set { panelFrames[editsWindow] = newValue }
    }
    private var panelFrames: [Bool: [UUID: CGRect]] = [:]
    /// Whether the drag now, or the last one, is in the window.
    private var editsWindow = false
    static let libraryFrame = UUID()
    private weak var monitor: MonitorModel?
    private var noteReset: DispatchWorkItem?

    init(defaults: UserDefaults = .standard, options: HarnessOptions = HarnessOptions()) {
        developer = DeveloperModeSettings(defaults: defaults, override: options.developerMode)
        layout = CustomLayoutStore(defaults: defaults, override: options.layoutOverride)
        if let tab = options.customTab { layout.select(tab: tab) }
        editing = options.editMode || options.showsLibrary
        showsLibrary = options.showsLibrary
        if editing { focused = layout.tab.items.first?.id }
        developer.changed = { [weak self] in self?.applyDemand() }
        layout.changed = { [weak self] in
            self?.followRenamedTab()
            self?.applyDemand()
        }
    }

    /// From now on the model reads what the visible tab's blocks need while developer mode is
    /// on, and what its own tab needs while it is off.
    func attach(_ monitor: MonitorModel) {
        self.monitor = monitor
        applyDemand()
    }

    private func applyDemand() {
        monitor?.demandOverride = developer.enabled ? layout.demand : nil
        if !developer.enabled {
            setEditing(false)
            closeWindow?()
        }
        if let focused, layout.item(focused) == nil { self.focused = nil }
    }

    /// Edit mode starts on the visible tab's first block, so the keyboard has one to act on.
    func setEditing(_ editing: Bool) {
        if editing {
            if focused == nil { focused = layout.tab.items.first?.id }
        } else {
            showsLibrary = false
            focused = nil
            hovered = nil
            renaming = nil
            renamingTab = nil
            // A drag that edit mode ended under the pointer (Escape) gets no end of its own.
            gesture = nil
        }
        if editing != self.editing { self.editing = editing }
    }

    /// The pointer over a block. Ignored during a drag, which passes over other blocks: their
    /// keys would come and go under it.
    func hover(_ id: UUID, _ inside: Bool) {
        guard gesture == nil else { return }
        if inside {
            if hovered != id { hovered = id }
        } else if hovered == id {
            hovered = nil
        }
    }

    func showLibrary(_ shows: Bool) {
        if shows { setEditing(true) }
        if shows != showsLibrary { showsLibrary = shows }
    }

    func beginRename(_ index: Int) {
        guard layout.layout.tabs.indices.contains(index) else { return }
        // Another tab's name being edited is kept, as when its field loses the keyboard.
        if renaming != nil && renaming != index { endRename(commit: true) }
        renameText = layout.layout.tabs[index].title
        renamingTab = layout.layout.tabs[index].id
        renaming = index
    }

    func endRename(commit: Bool) {
        if commit, let index = renaming { layout.renameTab(index, to: renameText) }
        renaming = nil
        renamingTab = nil
    }

    /// The tab being renamed after the layout changed: at its new place, or gone.
    private func followRenamedTab() {
        guard let renamingTab else { return }
        let index = layout.layout.tabs.firstIndex { $0.id == renamingTab }
        if index != renaming { renaming = index }
        if index == nil { self.renamingTab = nil }
    }

    func show(note: String) {
        self.note = note
        noteReset?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.note = nil }
        }
        noteReset = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    // MARK: Edit gestures

    /// A panel laid its blocks out. With one panel open its places are the ones to use.
    func report(frames: [UUID: CGRect], inWindow: Bool) {
        panelFrames[inWindow] = frames.isEmpty ? nil : frames
        if gesture == nil, panelFrames[editsWindow] == nil, panelFrames[inWindow] != nil { editsWindow = inWindow }
    }

    /// A drag moves in this panel.
    func edits(inWindow: Bool) { editsWindow = inWindow }

    private var gesture: (id: UUID, start: BlockSize, target: UUID?, changed: Bool)?

    /// Adds a block from the library and focuses it.
    func add(_ kind: BlockKind) {
        if let id = layout.add(kind) { focused = id }
    }

    /// A block dragged out of the library to `location` in the panel. Over the grid it is
    /// there already, before the block under the pointer (after it past that block's middle) or
    /// at the end, and then moves like a dragged block; off the grid again it is taken back.
    /// What the pointer lets go of stays: one undo step.
    func dragNew(_ kind: BlockKind, to location: CGPoint) {
        let library = frames[Self.libraryFrame]?.minY ?? .infinity
        let overGrid = location.y > MonitorPanel.headerHeight + MonitorPanel.tabHeight && location.y < library
        if let id = gesture?.id {
            if overGrid { return drag(id, to: location) }
            layout.discard()
            gesture = nil
            return
        }
        guard overGrid else { return }
        let target = frames.first { $0.value.contains(location) && layout.index(of: $0.key) != nil }
        var index: Int?
        if let target, let position = layout.index(of: target.key) {
            let wide = target.value.width >= CustomGrid.pitch * 3.5
            let after = wide ? location.y > target.value.midY : location.x > target.value.midX
            index = position + (after ? 1 : 0)
        }
        guard let id = layout.add(kind, at: index), let size = layout.item(id)?.size else { return }
        focused = id
        gesture = (id, size, target?.key, true)
    }

    /// A block dragged over another takes its place; the others reflow as it goes. One undo
    /// step for the whole drag.
    func drag(_ id: UUID, to location: CGPoint) {
        if gesture?.id != id { gesture = (id, layout.item(id)?.size ?? .section, nil, false) }
        if focused != id { focused = id }
        // Back over its own place: the block it last took the place of can be its target again.
        if frames[id]?.contains(location) == true {
            gesture?.target = nil
            return
        }
        guard let target = frames.first(where: { $0.key != id && $0.value.contains(location) })?.key,
              target != gesture?.target, let index = layout.index(of: target) else { return }
        gesture?.target = target
        changing()
        layout.move(id, to: index, undoable: false)
    }

    /// The corner grip: the size the drag points at, snapped to the nearest the block takes.
    func resize(_ id: UUID, translation: CGSize, columns: Int) {
        guard let item = layout.item(id) else { return }
        if gesture?.id != id { gesture = (id, item.size, nil, false) }
        guard let start = gesture?.start else { return }
        let width = CGFloat(start.width) + translation.width / CustomGrid.pitch
        let height = CGFloat(start.height) + translation.height / CustomGrid.rowHeight
        guard let best = BlockSize.nearest(CustomLayoutStore.sizes(item.kind, columns: columns), width: width, height: height),
              best != item.size else { return }
        changing()
        layout.resize(id, to: best, undoable: false)
    }

    /// The pointer may have left the block it was over while the drag hid that.
    func endGesture() {
        gesture = nil
        if hovered != nil { hovered = nil }
    }

    /// The first change of a gesture keeps the layout for ⌘Z.
    private func changing() {
        guard gesture?.changed == false else { return }
        gesture?.changed = true
        layout.checkpoint()
    }

    func copyLayout(to pasteboard: NSPasteboard = .general) {
        pasteboard.clearContents()
        pasteboard.setString(String(decoding: layout.layout.json, as: UTF8.self), forType: .string)
        show(note: L10n.layoutCopied)
    }

    /// Takes the layout on the pasteboard; anything else leaves the layout as it was.
    func pasteLayout(from pasteboard: NSPasteboard = .general) {
        show(note: layout.paste(pasteboard.string(forType: .string) ?? "") ? L10n.layoutPasted : L10n.notALayout)
    }
}

/// The developer-mode flags of a harness run (renders, sampling test, bench); none is stored.
extension HarnessOptions {
    /// `--developer-mode on|off`; on for `--edit-gesture-test`.
    var developerMode: Bool? {
        switch value(after: "--developer-mode") {
        case "on": return true
        case "off": return false
        default: return editGestureTest ? true : nil
        }
    }

    /// `--layout-file <path>` (JSON, as Copy Layout writes it) or `--layout-preset default`;
    /// Default for `--edit-gesture-test`, which edits a layout that is never stored.
    var layoutOverride: CustomLayout? {
        if let path = value(after: "--layout-file") {
            return (try? Data(contentsOf: URL(fileURLWithPath: path))).flatMap(CustomLayout.decode)
        }
        return value(after: "--layout-preset") == "default" || editGestureTest ? .standard : nil
    }

    /// `--edit-gesture-test [directory]` (`CustomGestureTest.swift`).
    var editGestureTest: Bool { arguments.contains("--edit-gesture-test") }

    /// `--custom-tab N`: the Nth tab, 1 for the first (as ⌘1).
    var customTab: Int? { value(after: "--custom-tab").flatMap { Int($0) }.map { $0 - 1 } }
    var editMode: Bool { arguments.contains("--edit-mode") }
    /// `--library`: edit mode with the block library open.
    var showsLibrary: Bool { arguments.contains("--library") }
    /// `--window-columns N`: renders the panel as its window, N columns wide (4 to 12).
    var windowColumns: Int? { value(after: "--window-columns").flatMap { Int($0) }.map { min(12, max(4, $0)) } }
}
