import SwiftUI
import AppKit

/// The panel in developer mode: the standard header and footer around the custom layout's
/// tabs and its grid of blocks. In the popover the grid has four columns; in the window as
/// many as its width holds (`CustomGrid.columns`).
@MainActor
struct CustomPanel: View {
    /// The panel's coordinates, top left at the header's: where edit mode measures blocks,
    /// drags and the library.
    static let space = "customPanel"
    let battery: BatteryModel
    let monitor: MonitorModel
    let launchAtLogin: LaunchAtLogin
    let menuBar: MenuBarSettings
    let ui: PanelUIState
    let pages: PanelPageStates
    @ObservedObject var custom: CustomPanelState
    @ObservedObject var layout: CustomLayoutStore
    /// Nil in the window, which has nothing to pin.
    let togglePin: (() -> Void)?
    let quit: () -> Void
    var columns = 4
    var inWindow = false
    /// The whole grid at its natural height (harness renders), without the scroll view.
    var fullHeight = false

    var body: some View {
        let context = BlockContext(monitor: monitor, battery: battery, pages: pages, ui: ui, showMemory: showMemory)
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(page: monitor.page, lowPower: monitor.lowPower, system: monitor.systemStore, battery: battery,
                        devices: monitor.deviceStore, extras: monitor.extrasStore, ui: ui, demand: layout.demand,
                        openWindow: inWindow ? nil : custom.openWindow)
                .frame(height: MonitorPanel.headerHeight)
            CustomTabStrip(custom: custom, layout: layout, values: monitor.tabValues, columns: columns, select: select)
                .frame(height: MonitorPanel.tabHeight)
            if fullHeight {
                CustomGridView(tab: layout.tab, columns: columns, context: context, custom: custom)
            } else {
                ScrollView {
                    CustomGridView(tab: layout.tab, columns: columns, context: context, custom: custom)
                }
                // A new identity per tab: the scroll view starts at the top on every switch.
                .id(layout.tab.id)
                .frame(maxHeight: .infinity)
            }
            if custom.showsLibrary {
                BlockLibrary(custom: custom, columns: columns).frame(height: inWindow ? 300 : 250)
            }
            PanelFooter(page: monitor.page, monitor: monitor, battery: battery, launchAtLogin: launchAtLogin, menuBar: menuBar,
                        ui: ui, togglePin: togglePin, quit: quit, caption: caption, custom: custom)
                .frame(height: MonitorPanel.footerHeight)
        }
        .coordinateSpace(name: Self.space)
        .onPreferenceChange(BlockFramesKey.self) { frames in
            MainActor.assumeIsolated { custom.report(frames: frames, inWindow: inWindow) }
        }
        .environment(\.customPanelInWindow, inWindow)
        .background(CustomPanelShortcuts(custom: custom, layout: layout, columns: columns, select: select))
        .transaction { $0.animation = nil }
    }

    /// What the footer says: a note, edit mode, or what the visible tab's blocks read (shorter
    /// forms for when the long one does not fit).
    private var caption: [String] {
        if let note = custom.note { return [note] }
        if custom.editing { return [L10n.editingLayout] }
        let sources = layout.demand.sources.map { L10n.readSource($0) }
        guard !sources.isEmpty else { return [L10n.readsNothing] }
        return [L10n.reads(sources), sources.joined(separator: "·"), L10n.reads(count: sources.count)]
    }

    private func select(_ index: Int) {
        guard index != layout.selectedTab else { return }
        pages.pointerLeft()
        layout.select(tab: index)
    }

    private func showMemory() {
        if let index = layout.layout.tabs.firstIndex(where: { tab in tab.items.contains { $0.kind.category == .tab(.memory) } }) {
            select(index)
        }
    }
}

// MARK: - Tabs

/// The layout's tabs in the strip's cells. In edit mode: a double click renames a tab, × deletes
/// it (not the last one) and + adds one.
@MainActor
private struct CustomTabStrip: View {
    @ObservedObject var custom: CustomPanelState
    @ObservedObject var layout: CustomLayoutStore
    /// The standard tabs' values, for the tabs made from them (`LayoutTab.stripValue`).
    @ObservedObject var values: TabValuesStore
    let columns: Int
    let select: (Int) -> Void
    @DSTheme() private var palette

    /// Whether every cell has room for its whole name and value. Measured, not left to the
    /// layout: a field being typed in must not change which strip is drawn.
    private var fits: Bool {
        let tabs = layout.layout.tabs
        let addKey: CGFloat = custom.editing && tabs.count < CustomLayout.maxTabs ? 26 : 0
        let room = CustomGrid.panelWidth(columns: columns) - 2 * DSGrid.inset - addKey
        var needed: CGFloat = 0
        for (index, tab) in tabs.enumerated() {
            let shown = tab.stripValue(values.values)
            needed += DSTabCell.width(label: tab.title, value: shown.value, valueField: shown.field,
                                      selected: index == layout.selectedTab)
        }
        return needed <= room
    }

    var body: some View {
        let tabs = layout.layout.tabs
        let compact = !fits
        HStack(spacing: 0) {
            ForEach(Array(tabs.enumerated()), id: \.element.id) { index, tab in
                cell(index, tab, deletable: tabs.count > 1, compact: compact)
            }
            if custom.editing && tabs.count < CustomLayout.maxTabs {
                Button { layout.addTab() } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(palette.color(.ink2))
                        .frame(width: 26, height: 30)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: L10n.addTab))
                .help(L10n.addTab)
            }
        }
        .padding(.horizontal, DSGrid.inset)
        .background(alignment: .bottom) { DSRule() }
    }

    @ViewBuilder
    private func cell(_ index: Int, _ tab: LayoutTab, deletable: Bool, compact: Bool) -> some View {
        let selected = index == layout.selectedTab
        if custom.renaming == index {
            RenameField(custom: custom)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .overlay(alignment: .bottom) { Rectangle().fill(palette.color(.accent)).frame(height: 2) }
        } else {
            let shown = tab.stripValue(values.values)
            let label = DSTabCell(label: tab.title, value: compact ? nil : shown.value, selected: selected,
                                  valueField: compact ? nil : shown.field, truncates: compact)
                .help(compact ? tab.title : "")
                .overlay(alignment: .topTrailing) {
                    if custom.editing && deletable {
                        EditKey(text: "×") { layout.deleteTab(index) }
                            .padding(.top, 2)
                            .accessibilityLabel(Text(verbatim: L10n.deleteTab(tab.title)))
                    }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            if custom.editing {
                label
                    .onTapGesture(count: 2) { custom.beginRename(index) }
                    .onTapGesture { select(index) }
                    .accessibilityAction(named: Text(verbatim: L10n.renameTab)) { custom.beginRename(index) }
            } else {
                label.onTapGesture { select(index) }
            }
        }
    }
}

/// The text field of a tab being renamed: it takes the keyboard when it appears, Return keeps
/// the name, Escape (or leaving it) keeps the old one.
private struct RenameField: NSViewRepresentable {
    let custom: CustomPanelState

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: custom.renameText)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.alignment = .center
        let style = DSTextRole.tabLabelSelected.style
        field.font = NSFont.systemFont(ofSize: style.size, weight: style.weight.nsWeight)
        field.delegate = context.coordinator
        field.setAccessibilityLabel(L10n.renameTab)
        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
            field.currentEditor()?.selectAll(nil)
        }
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(custom: custom) }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        let custom: CustomPanelState
        /// The tab this field names: when it goes after another tab's rename began, it says nothing.
        private let tab: UUID?
        private var finished = false

        init(custom: CustomPanelState) {
            self.custom = custom
            tab = custom.renamingTab
        }

        func controlTextDidChange(_ notification: Notification) {
            if let field = notification.object as? NSTextField { custom.renameText = field.stringValue }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): finish(commit: true)
            case #selector(NSResponder.cancelOperation(_:)): finish(commit: false)
            default: return false
            }
            return true
        }

        func controlTextDidEndEditing(_ notification: Notification) { finish(commit: true) }

        private func finish(commit: Bool) {
            guard !finished else { return }
            finished = true
            guard custom.renamingTab == tab else { return }
            custom.endRename(commit: commit)
        }
    }
}

// MARK: - Grid

/// Whether the custom panel is the window's, for the drags in it.
private struct CustomPanelInWindowKey: EnvironmentKey {
    static let defaultValue = false
}

private extension EnvironmentValues {
    var customPanelInWindow: Bool {
        get { self[CustomPanelInWindowKey.self] }
        set { self[CustomPanelInWindowKey.self] = newValue }
    }
}

/// Where each block of the visible tab is in the panel, and the library, while editing.
private struct BlockFramesKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

/// The visible tab's blocks on the grid, densely packed (`GridPacker`), separated by rules.
@MainActor
private struct CustomGridView: View {
    let tab: LayoutTab
    let columns: Int
    let context: BlockContext
    @ObservedObject var custom: CustomPanelState

    var body: some View {
        let sizes = tab.items.map { $0.size }
        // Where every block is with every section shown, as edit mode draws them; outside it
        // the grid leaves out a section that has nothing to show (`BlockGridLayout`).
        let placements = GridPacker.pack(sizes, columns: columns)
        VStack(alignment: .leading, spacing: 0) {
            if tab.items.isEmpty && !custom.editing {
                DSSection(showsRule: false) { PageStatement(title: L10n.emptyTab, detail: L10n.emptyTabDetail) }
            }
            BlockGridLayout(sizes: sizes, columns: columns) {
                ForEach(Array(tab.items.enumerated()), id: \.element.id) { index, item in
                    BlockCell(item: item, placement: placements[index], columns: columns, context: context, custom: custom)
                        .layoutValue(key: BlockGridLayout.PartKey.self, value: .block(index))
                    GridRule().layoutValue(key: BlockGridLayout.PartKey.self, value: .top(index))
                    GridRule().layoutValue(key: BlockGridLayout.PartKey.self, value: .left(index))
                }
            }
            if custom.editing {
                AddBlockRow(custom: custom)
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// A 1 pt rule of the grid, as long as the layout makes it (nothing when it is not drawn).
private struct GridRule: View {
    @DSTheme() private var palette

    var body: some View {
        Rectangle().fill(palette.color(.rule)).accessibilityHidden(true)
    }
}

/// Places the blocks of a tab: compact blocks on the columns (`CustomGrid.x`) and on rows of
/// `CustomGrid.rowHeight`; sections on their group of columns (or the row), as high as the
/// highest of their row needs. A section with nothing to show takes no place (edit mode keeps a
/// row for it): the blocks are packed in rows as if it were not on the tab, so it leaves no
/// hole beside another section. A rule runs above every block that has something above it,
/// the block below it, and left of every block after the first column.
struct BlockGridLayout: Layout {
    let sizes: [BlockSize]
    let columns: Int

    enum Part: Equatable {
        case block(Int), top(Int), left(Int)
    }

    struct PartKey: LayoutValueKey {
        static let defaultValue = Part.block(-1)
    }

    /// How far a section's 16 pt inset reaches into the gutter beside another, so its content
    /// keeps the gap's 6 pt from the rule.
    static let sectionReach = DSGrid.inset - CustomGrid.gap

    /// Where each block goes (`GridPacker`, in rows): a section `heights` gives as 0 has
    /// nothing to show and is left out (nil), and the next section takes its place.
    static func placements(_ sizes: [BlockSize], heights: [CGFloat], columns: Int) -> [GridPlacement?] {
        let empty = sizes.indices.filter { sizes[$0].isSection && !(heights.indices.contains($0) && heights[$0] > 0) }
        return GridPacker.pack(sizes, columns: columns, hidden: Set(empty))
    }

    /// Every block's place (nil: a section left out) and frame, where the rule above it runs
    /// (nil: none) and the grid's height for `width`. A section's row also holds the 1 pt rule
    /// above it, as on the standard tabs; a compact block starts below its rule too, so both
    /// are 10 pt under it.
    func frames(width: CGFloat, subviews: Subviews)
        -> (placements: [GridPlacement?], frames: [CGRect], rules: [CGFloat?], height: CGFloat) {
        var heights = [CGFloat](repeating: 0, count: sizes.count)
        for subview in subviews {
            guard case .block(let index) = subview[PartKey.self], sizes.indices.contains(index),
                  sizes[index].isSection else { continue }
            heights[index] = subview.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
        }
        let placements = Self.placements(sizes, heights: heights, columns: columns)
        let rows = placements.compactMap { $0.map { $0.row + $0.height } }.max() ?? 0
        var sections = [CGFloat?](repeating: nil, count: rows)
        for (index, placement) in placements.enumerated() {
            guard let placement, placement.isSection else { continue }
            sections[placement.row] = max(sections[placement.row] ?? 0, heights[index])
        }
        var tops = [CGFloat](repeating: 0, count: rows + 1)
        for row in 0..<rows {
            let rule: CGFloat = tops[row] > 0 ? 1 : 0
            tops[row + 1] = tops[row] + (sections[row].map { $0 + rule } ?? CustomGrid.rowHeight)
        }
        var frames: [CGRect] = []
        var rules: [CGFloat?] = []
        for placement in placements {
            guard let placement else {
                frames.append(.zero)
                rules.append(nil)
                continue
            }
            let y = tops[placement.row]
            let height = tops[placement.row + placement.height] - y
            let end = placement.column + placement.width
            // A section reaches the panel's edges, as on the standard tabs.
            let left = placement.isSection && placement.column == 0 ? 0 : CustomGrid.x(placement.column, of: columns)
            let right = placement.isSection && end >= columns ? width : CustomGrid.x(end, of: columns)
            let rule: CGFloat = y > 0 ? 1 : 0
            frames.append(CGRect(x: left, y: y + rule, width: right - left, height: height - rule))
            rules.append(y > 0 ? y : nil)
        }
        return (placements, frames, rules, tops[rows])
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? CustomGrid.panelWidth(columns: columns)
        return CGSize(width: width, height: frames(width: width, subviews: subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (placements, frames, rules, _) = frames(width: bounds.width, subviews: subviews)
        for subview in subviews {
            var frame = CGRect.zero
            switch subview[PartKey.self] {
            case .block(let index) where frames.indices.contains(index):
                frame = frames[index]
                if let placement = placements[index], placement.isSection {
                    // Drawn at the popover's width: beside another section it reaches into the gutter.
                    let lead = placement.column > 0 ? Self.sectionReach : 0
                    let trail = placement.column + placement.width < columns ? Self.sectionReach : 0
                    frame = CGRect(x: frame.minX - lead, y: frame.minY, width: frame.width + lead + trail, height: frame.height)
                }
            case .top(let index) where frames.indices.contains(index):
                if let placement = placements[index], let y = rules[index] {
                    let block = frames[index]
                    let left = placement.column == 0 ? 0 : block.minX
                    let right = placement.column + placement.width >= columns ? bounds.width : block.maxX
                    frame = CGRect(x: left, y: y, width: right - left, height: 1)
                }
            case .left(let index) where frames.indices.contains(index):
                if let placement = placements[index], placement.column > 0 {
                    let block = frames[index]
                    frame = CGRect(x: block.minX - 0.5, y: block.minY, width: 1, height: block.height)
                }
            default:
                break
            }
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(frame.size))
        }
    }
}

/// One block on the grid with its inset, and its edit controls in edit mode.
@MainActor
private struct BlockCell: View {
    let item: LayoutItem
    let placement: GridPlacement
    let columns: Int
    let context: BlockContext
    @ObservedObject var custom: CustomPanelState

    var body: some View {
        let lead: CGFloat = placement.column > 0 ? CustomGrid.gap : 0
        let trail: CGFloat = placement.column + placement.width < columns ? CustomGrid.gap : 0
        let end = CustomGrid.x(placement.column + placement.width, of: columns)
        let room = end - CustomGrid.x(placement.column, of: columns) - lead - trail
        // A section's frame reaches into the gutter beside another (`BlockGridLayout`); its
        // outline and its place for a drop end at the rule.
        let reach = BlockGridLayout.sectionReach
        let outset: (lead: CGFloat, trail: CGFloat) = placement.isSection ? (lead > 0 ? reach : 0, trail > 0 ? reach : 0) : (0, 0)
        Group {
            if placement.isSection {
                // A section is drawn as on the popover's tabs, also in a wider window. In edit
                // mode it moves down to make room for its keys above its header: beside another
                // section the right end of a header has no room next to it.
                BlockView(item: item, size: .section, room: room, context: context)
                    .frame(width: CustomGrid.panelWidth(columns: 4), alignment: .topLeading)
                    .padding(.top, custom.editing ? CustomGrid.sectionKeyRoom : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            } else {
                BlockView(item: item, size: BlockSize(width: placement.width, height: placement.height), room: room,
                          context: context)
                    .frame(width: room, alignment: .topLeading)
                    .padding(.leading, lead)
                    .padding(.top, CustomGrid.topPadding)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .allowsHitTesting(!custom.editing)
        // The arrows move the focused block while editing, not a selection in its table.
        .environment(\.blockKeysEnabled, !custom.editing)
        // An empty section keeps a row while editing, so it can still be moved or removed.
        .frame(minHeight: custom.editing && placement.isSection ? CustomGrid.rowHeight : 0, alignment: .top)
        .overlay {
            if custom.editing {
                BlockEditChrome(item: item, placement: placement, columns: columns, custom: custom)
                    .background {
                        GeometryReader { proxy in
                            Color.clear.preference(key: BlockFramesKey.self,
                                                   value: [item.id: proxy.frame(in: .named(CustomPanel.space))])
                        }
                    }
                    .padding(.leading, outset.lead)
                    .padding(.trailing, outset.trail)
            }
        }
    }
}

/// A small keycap-like button of edit mode: the size badge, ×, Done.
@MainActor
private struct EditKey: View {
    let text: String
    let action: () -> Void
    @DSTheme() private var palette

    var body: some View {
        Button(action: action) {
            DSType.text(text, .keycap, .ink1, in: palette)
                .dsSingleLine()
                .padding(.horizontal, 4)
                .frame(minWidth: 16)
                .frame(height: 16)
                .background(RoundedRectangle(cornerRadius: 3.5).fill(palette.material.color))
                .overlay(RoundedRectangle(cornerRadius: 3.5).strokeBorder(palette.color(DSKeycapHint.borderInk), lineWidth: 1))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Edit mode on a block: a dashed outline (accent on the focused block), ⌖ that shows its
/// reading in the menu bar (`BlockKind.menuBarStyle`), the size badge that steps through the
/// block's sizes, × to remove it, the corner grip that resizes to the nearest size it takes, a
/// click to focus it and a drag to move it.
@MainActor
private struct BlockEditChrome: View {
    @Environment(\.customPanelInWindow) private var inWindow
    let item: LayoutItem
    let placement: GridPlacement
    let columns: Int
    @ObservedObject var custom: CustomPanelState
    @DSTheme() private var palette

    var body: some View {
        let layout = custom.layout
        let focused = custom.focused == item.id
        let keys = focused || custom.hovered == item.id
        let sizes = CustomLayoutStore.sizes(item.kind, columns: columns)
        let resizable = sizes.count > 1 || !sizes.contains(item.size)
        // 4 pt outside a compact block's content, also where it reaches the grid's edge.
        let lead: CGFloat = placement.isSection || placement.column > 0 ? 2 : -4
        let trail: CGFloat = placement.isSection || placement.column + placement.width < columns ? 2 : -4
        RoundedRectangle(cornerRadius: 3)
            .strokeBorder(palette.color(focused ? .accent : .ink3), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            .padding(.vertical, 2)
            .padding(.leading, lead)
            .padding(.trailing, trail)
            .contentShape(Rectangle())
            .onHover { custom.hover(item.id, $0) }
            .onTapGesture { custom.focused = item.id }
            .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(CustomPanel.space))
                .onChanged {
                    custom.edits(inWindow: inWindow)
                    custom.drag(item.id, to: $0.location)
                }
                .onEnded { _ in custom.endGesture() })
            .overlay(alignment: .topTrailing) {
                // Only on the focused block and the one under the pointer, so the others read.
                if keys {
                    HStack(spacing: 4) {
                        if let style = item.kind.menuBarStyle, let menuBar = MenuBarSettings.forPinKeys {
                            EditKey(text: "⌖") { menuBar.pin(style) }
                                .accessibilityLabel(Text(verbatim: L10n.menuBarPin))
                                .help(L10n.menuBarPin)
                        }
                        if resizable {
                            EditKey(text: L10n.blockSize(item.size)) { layout.cycleSize(item.id, columns: columns) }
                                .accessibilityLabel(Text(verbatim: L10n.nextSize))
                        }
                        EditKey(text: "×") { layout.remove(item.id) }
                            .accessibilityLabel(Text(verbatim: L10n.removeBlock))
                    }
                    .padding(6)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if resizable {
                    ResizeGrip()
                        .frame(width: 14, height: 14)
                        .padding(4)
                        .contentShape(Rectangle())
                        // Measured in the panel: the grip moves with the size it sets.
                        .highPriorityGesture(DragGesture(minimumDistance: 2, coordinateSpace: .named(CustomPanel.space))
                            .onChanged { custom.resize(item.id, translation: $0.translation, columns: columns) }
                            .onEnded { _ in custom.endGesture() })
                        .accessibilityHidden(true)
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text(verbatim: L10n.blockSpoken(item.kind.name, size: item.size)))
            .accessibilityAction(named: Text(verbatim: L10n.moveEarlier)) { layout.move(item.id, by: -1) }
            .accessibilityAction(named: Text(verbatim: L10n.moveLater)) { layout.move(item.id, by: 1) }
            .accessibilityAction(named: Text(verbatim: L10n.nextSize)) { layout.cycleSize(item.id, columns: columns) }
            .accessibilityAction(named: Text(verbatim: L10n.removeBlock)) { layout.remove(item.id) }
    }
}

/// Two short diagonals in the accent: the corner a block is resized by.
private struct ResizeGrip: View {
    @DSTheme() private var palette

    var body: some View {
        let accent = palette.color(.accent)
        Canvas { context, size in
            var path = Path()
            path.move(to: CGPoint(x: size.width - 1, y: size.height - 9))
            path.addLine(to: CGPoint(x: size.width - 9, y: size.height - 1))
            path.move(to: CGPoint(x: size.width - 1, y: size.height - 5))
            path.addLine(to: CGPoint(x: size.width - 5, y: size.height - 1))
            context.stroke(path, with: .color(accent), lineWidth: 1.25)
        }
    }
}

/// Under the blocks in edit mode: opens the block library.
@MainActor
private struct AddBlockRow: View {
    @ObservedObject var custom: CustomPanelState
    @DSTheme() private var palette

    var body: some View {
        Button { custom.showLibrary(!custom.showsLibrary) } label: {
            HStack(spacing: 6) {
                Image(systemName: "plus").font(.system(size: 10, weight: .semibold))
                DSType.text(L10n.addBlock, .hint, .ink2, in: palette).dsSingleLine()
            }
            .foregroundColor(palette.color(.ink2))
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(palette.color(.ink3),
                                                                     style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, DSGrid.inset)
        .padding(.vertical, 10)
        .accessibilityLabel(Text(verbatim: L10n.addBlock))
    }
}

// MARK: - Library

/// Every block by group, with its sizes: + adds one at the end of the tab, or drag it onto
/// the grid where it should go (in the panel, as a block is moved: it shows where it lands).
@MainActor
private struct BlockLibrary: View {
    @Environment(\.customPanelInWindow) private var inWindow
    let custom: CustomPanelState
    let columns: Int
    @DSTheme() private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DSRule()
            DSSectionHeader(L10n.blockLibrary, meta: [.note(L10n.libraryHint)]) {
                EditKey(text: L10n.done) { custom.showLibrary(false) }
            }
            .padding(.horizontal, DSGrid.inset)
            .padding(.top, 8)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(BlockCategory.all, id: \.self) { category in
                        DSType.text(L10n.blockCategory(category), .tileLabel, .ink3, in: palette)
                            .dsSingleLine()
                            .padding(.top, 8)
                            .padding(.bottom, 2)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(BlockKind.allCases.filter { $0.category == category }, id: \.self) { kind in
                            row(kind)
                        }
                    }
                }
                .padding(.horizontal, DSGrid.inset)
                .padding(.bottom, 8)
            }
        }
        .background(palette.material.color)
        .background {
            GeometryReader { proxy in
                Color.clear.preference(key: BlockFramesKey.self,
                                       value: [CustomPanelState.libraryFrame: proxy.frame(in: .named(CustomPanel.space))])
            }
        }
    }

    private func row(_ kind: BlockKind) -> some View {
        let sizes = CustomLayoutStore.sizes(kind, columns: columns).map { L10n.blockSize($0) }.joined(separator: " · ")
        return HStack(spacing: 8) {
            DSType.text(kind.name, .name, .ink1, in: palette).lineLimit(1)
            Spacer(minLength: 8)
            DSType.text(sizes, .meta, .ink3, in: palette).dsSingleLine()
            EditKey(text: "+") { custom.add(kind) }
                .accessibilityLabel(Text(verbatim: L10n.addBlock + " " + kind.name))
        }
        .frame(height: 22)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .named(CustomPanel.space))
            .onChanged { [custom, inWindow] in
                custom.edits(inWindow: inWindow)
                custom.dragNew(kind, to: $0.location)
            }
            .onEnded { [custom] _ in custom.endGesture() })
    }
}

// MARK: - Keyboard

/// Invisible buttons that carry the panel's keys in developer mode: ⌘1…⌘8 for the tabs, ⌘E for
/// edit mode; while editing, Escape, ⌘Z / ⇧⌘Z (`UndoKeys`), and for the focused block the
/// arrows (move), + and - (size) and Delete or ⌦ (remove).
@MainActor
private struct CustomPanelShortcuts: View {
    @ObservedObject var custom: CustomPanelState
    @ObservedObject var layout: CustomLayoutStore
    let columns: Int
    let select: (Int) -> Void

    var body: some View {
        ZStack {
            ForEach(0..<min(layout.layout.tabs.count, 8), id: \.self) { index in
                Button("") { select(index) }.keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            }
            Button("") { custom.setEditing(!custom.editing) }.keyboardShortcut("e", modifiers: .command)
            if custom.editing && custom.renaming == nil {
                Button("") { custom.setEditing(false) }.keyboardShortcut(.escape, modifiers: [])
                if let id = custom.focused {
                    // A new identity per focused block: a shortcut keeps the action it was made
                    // with, so without it the keys would act on the block focused first.
                    Group {
                        Button("") { layout.move(id, by: -1) }.keyboardShortcut(.leftArrow, modifiers: [])
                        Button("") { layout.move(id, by: -1) }.keyboardShortcut(.upArrow, modifiers: [])
                        Button("") { layout.move(id, by: 1) }.keyboardShortcut(.rightArrow, modifiers: [])
                        Button("") { layout.move(id, by: 1) }.keyboardShortcut(.downArrow, modifiers: [])
                        Button("") { layout.cycleSize(id, by: 1, columns: columns) }.keyboardShortcut("=", modifiers: [])
                        Button("") { layout.cycleSize(id, by: 1, columns: columns) }.keyboardShortcut("+", modifiers: [])
                        Button("") { layout.cycleSize(id, by: -1, columns: columns) }.keyboardShortcut("-", modifiers: [])
                        // The Delete key types DEL (U+007F), which `.delete` (U+0008) does not match.
                        Button("") { layout.remove(id) }.keyboardShortcut(KeyEquivalent("\u{7F}"), modifiers: [])
                        Button("") { layout.remove(id) }.keyboardShortcut(.deleteForward, modifiers: [])
                    }
                    .id(id)
                }
            }
        }
        .opacity(0)
        .overlay {
            if custom.editing && custom.renaming == nil { UndoKeys(layout: layout) }
        }
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// ⌘Z and ⇧⌘Z while editing, told apart by the key event itself: SwiftUI matches a ⌘Z press to
/// a ⇧⌘Z shortcut as well, and which of the two then acts changes from one launch to the next.
private struct UndoKeys: NSViewRepresentable {
    let layout: CustomLayoutStore

    func makeNSView(context: Context) -> KeyView { KeyView() }
    func updateNSView(_ view: KeyView, context: Context) { view.layout = layout }

    final class KeyView: NSView {
        weak var layout: CustomLayoutStore?

        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
            guard let layout, event.charactersIgnoringModifiers?.lowercased() == "z",
                  modifiers.subtracting(.shift) == .command else { return super.performKeyEquivalent(with: event) }
            if modifiers.contains(.shift) { layout.redo() } else { layout.undo() }
            return true
        }
    }
}
