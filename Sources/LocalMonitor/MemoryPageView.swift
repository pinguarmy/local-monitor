import SwiftUI
import AppKit
import SystemCore

/// Memory tab: used memory with its trace, the kernel's composition ("By kind"), the readable
/// footprints per app ("By app") and the process table or its treemap.
///
/// The app rows and the table are built once per process snapshot (and sort or expansion
/// change) and kept in `MemoryPageState`, so a system sample, which re-evaluates this view,
/// does not fold and sort a few hundred processes again. Hover and keyboard selection live in
/// `MemoryHighlightState`, observed only by the rows, the attribution bar and the treemap.
@MainActor
struct MemoryPageView: View {
    @ObservedObject var store: SystemStore
    @ObservedObject var processes: ProcessStore
    @ObservedObject var state: MemoryPageState
    let hover: ChartHoverState
    let ui: PanelUIState
    /// The chart range, shared with the System tab.
    @ObservedObject var range: ChartRangeState = ChartRangeState()
    /// The thread count of the note under the table or the map: read as the page is drawn with
    /// each sample, not observed (the activity readings change on every read).
    var activity: ActivityStore? = nil

    /// The treemap's size: what is left of the 550 pt viewport under the header, the "By
    /// kind" bar and the "By app" header, with room for a three-line caption in both
    /// languages (checked in `runMemoryLayoutChecks`).
    static let treemapSize = CGSize(width: DSGrid.column, height: 250)

    var body: some View {
        let apps = state.apps(from: processes)
        let selected = range.range
        let page = MemoryPageModel.make(snapshot: store.snapshot, history: store.window(selected), processes: processes.snapshot,
                                        apps: apps, carried: store.carried, range: selected)
        let content = state.table(from: processes)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(MemorySection.allCases, id: \.self) { section in
                MemorySectionView(section: section, page: page, apps: apps, content: content, isSampling: store.isSampling,
                                  processes: processes, state: state, hover: hover, ui: ui, range: range, activity: activity)
            }
        }
    }
}

/// The sections of the Memory tab, in its order; each is also a block of a custom layout.
enum MemorySection: CaseIterable {
    /// Memory used with its trace and range (or the statement before the first sample).
    case used
    /// By kind and By app, with the list | map toggle.
    case apps
    /// The process table (list view only).
    case table
}

/// One section of the Memory tab. `ruled` false leaves the rule above it to the grid of a
/// custom layout.
@MainActor
struct MemorySectionView: View {
    let section: MemorySection
    let page: MemoryPage
    let apps: [DSProcessApp]
    let content: DSProcessTableContent
    let isSampling: Bool
    let processes: ProcessStore
    let state: MemoryPageState
    let hover: ChartHoverState
    let ui: PanelUIState
    let range: ChartRangeState
    var ruled = true
    var activity: ActivityStore? = nil

    var body: some View {
        switch section {
        case .used:
            if let header = page.header {
                MemoryHeaderView(header: header, hover: hover, ui: ui, range: range)
            } else {
                DSSection(showsRule: false) { PageStatement(title: isSampling ? L10n.sampling : L10n.systemNotSampled) }
            }
        case .apps:
            if page.composition != nil || !content.isEmpty {
                DSSection(showsRule: ruled) {
                    if let composition = page.composition {
                        DSSectionHeader(L10n.byKindSection, meta: [.note(L10n.byKindNote)]
                                            + [SystemPageModel.reservedItem(composition)].compactMap { $0 })
                        DSCompositionBar(composition: composition).equatable()
                    }
                    if !content.isEmpty {
                        DSSectionHeader(L10n.byAppSection, meta: byAppMeta) {
                            DSViewToggle(labels: [DSStrings.viewList, DSStrings.viewMap], selection: state.mode.rawValue) {
                                state.setMode(MemoryPageState.ViewMode(rawValue: $0) ?? .list)
                            }
                        }
                        .padding(.top, page.composition == nil ? 0 : 12)
                        switch state.mode {
                        case .list:
                            AttributionBarHost(content: content, highlight: state.highlight)
                        case .map:
                            // The map is the By-app view itself: it sits under its header and
                            // toggle, in the same section, with no rule between them.
                            TreemapHost(items: MemoryPageModel.treemapItems(apps), state: state, highlight: state.highlight)
                            DSCaption(text: MemoryPageModel.processNote(processes.snapshot, threads: activity?.readings.threads))
                                .padding(.top, 6)
                        }
                    }
                }
            }
        case .table:
            if !content.isEmpty && state.mode == .list {
                DSSection(showsRule: ruled) {
                    ProcessTableView(content: content, apps: apps, state: state, ui: ui, processes: processes, activity: activity)
                }
            }
        }
    }

    /// The footprint, and over the table that its CPU % column is of one core (Activity
    /// Monitor's convention, so its rows and their "Others" can add up past 100).
    private var byAppMeta: [DSMetaItem] {
        let cpu: [DSMetaItem] = state.mode == .list ? [.note(L10n.cpuPerCore)] : []
        guard let bytes = page.readableBytes, let total = MonitorFormat.bytes(bytes) else { return cpu }
        return [.reading(L10n.footprintKey, total)] + cpu
    }
}

/// The attribution bar; the segment of the hovered or selected app stays at full opacity.
@MainActor
private struct AttributionBarHost: View {
    let content: DSProcessTableContent
    @ObservedObject var highlight: MemoryHighlightState

    var body: some View {
        DSAttributionBar(apps: content.listedBytes, other: content.otherBytes, highlighted: highlightedIndex).equatable()
    }

    private var highlightedIndex: Int? {
        guard let id = highlight.activeID else { return nil }
        return content.rows.first { $0.id == id && $0.kind == .app }?.appIndex
    }
}

/// The treemap with the outline of the highlighted app: the hovered one, else the selected one.
/// A click selects an app (it stays outlined, and the list shows it selected); the view stays
/// the map, which only its toggle changes.
@MainActor
struct TreemapHost: View {
    let items: [DSTreemapItem]
    let state: MemoryPageState
    @ObservedObject var highlight: MemoryHighlightState
    /// A treemap block's own size.
    var size = MemoryPageView.treemapSize

    var body: some View {
        DSTreemapPanel(items: items, size: size,
                       hoveredID: highlight.activeID,
                       onHover: { [state] in state.setHovered($0) },
                       onSelect: { [state] id in
                           guard id != DSProcessList.otherID else { return }
                           state.select(id)
                       })
    }
}

@MainActor
private struct MemoryHeaderView: View {
    let header: MemoryPage.Header
    let hover: ChartHoverState
    let ui: PanelUIState
    let range: ChartRangeState

    var body: some View {
        DSSection(showsRule: false) {
            ChartRangeRow(state: range, since: SystemPageModel.since(times: header.times, values: header.samples,
                                                                     range: header.range)) { [hover] in hover.clear() }
            HoverSectionHeader(L10n.memoryUsedSection, meta: header.meta, chart: .memory, hover: hover,
                               reading: { [header] slot in Self.crosshair(header, slot: slot)?.reading },
                               readout: { [header] in
                                   ChartTime.readoutItems($0, times: header.times, unit: .memory, range: header.range)
                               })
            HStack(alignment: .top, spacing: 8) {
                DSReadout(value: header.value, unit: "GB", sub: header.sub, width: 132)
                    .equatable()
                    .frame(width: 132, alignment: .leading)
                    .copyOnClick(header.value.map { "\(L10n.memoryUsedLabel) \($0) GB" }, ui)
                if let total = header.totalBytes {
                    DSScopeTrace(samples: header.samples, scale: .memory(totalBytes: total), size: .memory,
                                 axis: header.axis, capacity: header.capacity, label: L10n.memoryUsedChart)
                        .equatable()
                        .overlay {
                            HoverOverlay(chart: .memory, hover: hover) { [header] slot, onHover in
                                Self.crosshair(header, slot: slot, onHover: onHover) ?? DSChartCrosshair.scope(samples: [], onHover: onHover)
                            }
                        }
                }
            }
            if !header.activity.isEmpty {
                DSMetaLine(items: header.activity).equatable().padding(.top, 6)
            }
        }
    }

    static func crosshair(_ header: MemoryPage.Header, slot: Int?,
                          onHover: @escaping (DSChartReading?) -> Void = { _ in }) -> DSChartCrosshair? {
        guard let total = header.totalBytes else { return nil }
        return DSChartCrosshair.scope(samples: header.samples, scale: .memory(totalBytes: total), size: .memory,
                                      capacity: header.capacity, hoveredSlot: slot, onHover: onHover)
    }
}

/// The per-app table, composed from the DS header and row views because the DS table has no
/// context menu and no keyboard selection: ↑ / ↓ select, → / ← expand and collapse, a row's
/// context menu copies its name or PIDs and opens Activity Monitor.
@MainActor
private struct ProcessTableView: View {
    let content: DSProcessTableContent
    let apps: [DSProcessApp]
    let state: MemoryPageState
    let ui: PanelUIState
    let processes: ProcessStore
    let activity: ActivityStore?
    @Environment(\.blockKeysEnabled) private var keysEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DSProcessHeaderRow(sort: state.list.sort) { [state, apps] in state.sort($0, apps: apps) }
            ForEach(content.rows) { row in
                ProcessRowHost(row: row, state: state, highlight: state.highlight, ui: ui, processes: processes)
            }
            if let other = content.other {
                DSRule().padding(.top, 3)
                ProcessRowHost(row: other, state: state, highlight: state.highlight, ui: ui, processes: processes)
            }
            if content.footnote != nil {
                DSCaption(text: MemoryPageModel.processNote(processes.snapshot, threads: activity?.readings.threads))
                    .padding(.top, 5)
            }
        }
        .onHover { [state, apps] in state.tableHover($0, apps: apps) }
        .background { if keysEnabled { keyboard } }
    }

    /// Hidden buttons carrying the arrow keys; they act on the visible app rows.
    private var keyboard: some View {
        ZStack {
            Button("") { state.moveSelection(by: -1, rows: content.rows) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("") { state.moveSelection(by: 1, rows: content.rows) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("") { state.setSelectedExpanded(true) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("") { state.setSelectedExpanded(false) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") {
                if let id = state.selectedID,
                   let target = MemoryPageModel.copyTarget(rowID: id, kind: .app, snapshot: processes.snapshot) {
                    ui.copy(target.name)
                }
            }
            .keyboardShortcut("c", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// Whether an instrument's own keys (the process table's arrows) act: not while developer
/// mode's edit mode has the arrows.
private struct BlockKeysEnabledKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var blockKeysEnabled: Bool {
        get { self[BlockKeysEnabledKey.self] }
        set { self[BlockKeysEnabledKey.self] = newValue }
    }
}

/// One table row. It observes the highlight, so a hover change re-renders the rows and not
/// the table that built them.
@MainActor
private struct ProcessRowHost: View {
    let row: DSProcessRow
    let state: MemoryPageState
    @ObservedObject var highlight: MemoryHighlightState
    let ui: PanelUIState
    let processes: ProcessStore

    var body: some View {
        DSProcessRowView(row: row, hovered: highlight.hoveredID == row.id || highlight.selectedID == row.id)
            .equatable()
            .onTapGesture { [state, row] in state.tap(row) }
            .onHover { [state, highlight, row] inside in
                if inside { state.setHovered(row.id) } else if highlight.hoveredID == row.id { state.setHovered(nil) }
            }
            .contextMenu { menu }
            .accessibilityActions {
                // Only a row that opens offers it.
                if let id = row.toggleID {
                    Button(DSStrings.disclosureAction(isExpanded: row.isExpanded)) { state.toggle(id) }
                }
            }
    }

    @ViewBuilder
    private var menu: some View {
        if let target = MemoryPageModel.copyTarget(rowID: row.id, kind: row.kind, snapshot: processes.snapshot) {
            Button(L10n.copyName) { ui.copy(target.name) }
            if !target.pids.isEmpty {
                Button(L10n.copyPIDs) { ui.copy(target.pids.map { String($0) }.joined(separator: " ")) }
            }
            Divider()
        }
        Button(L10n.openActivityMonitor) { ActivityMonitor.open() }
    }
}

/// Activity Monitor, opened by its bundle identifier.
enum ActivityMonitor {
    static let bundleIdentifier = "com.apple.ActivityMonitor"

    static func open() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
}
