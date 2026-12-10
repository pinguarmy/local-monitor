import SwiftUI
import AppKit
import SystemCore

/// Memory tab: used memory with its trace, the kernel's composition ("By kind"), the readable
/// footprints per app ("By app") and the process table or its treemap.
@MainActor
struct MemoryPageView: View {
    @ObservedObject var store: SystemStore
    @ObservedObject var processes: ProcessStore
    @ObservedObject var state: MemoryPageState
    let hover: ChartHoverState
    let ui: PanelUIState

    var body: some View {
        let page = MemoryPageModel.make(snapshot: store.snapshot, history: store.history, processes: processes.snapshot)
        let content = DSProcessList.content(apps: page.apps, state: state.list, unreadableCount: page.unreadableCount)
        VStack(alignment: .leading, spacing: 0) {
            if let header = page.header {
                MemoryHeaderView(header: header, hover: hover, ui: ui)
            } else {
                DSSection(showsRule: false) { PageStatement(title: store.isSampling ? L10n.sampling : L10n.systemNotSampled) }
            }
            if page.composition != nil || !content.isEmpty {
                DSSection {
                    if let composition = page.composition {
                        DSSectionHeader(L10n.byKindSection, meta: [.note(L10n.byKindNote)])
                        DSCompositionBar(composition: composition).equatable()
                    }
                    if !content.isEmpty {
                        DSSectionHeader(L10n.byAppSection, meta: byAppMeta(page)) {
                            DSViewToggle(labels: [DSStrings.viewList, DSStrings.viewMap], selection: state.mode.rawValue) {
                                state.setMode(MemoryPageState.ViewMode(rawValue: $0) ?? .list)
                            }
                        }
                        .padding(.top, page.composition == nil ? 0 : 12)
                        if state.mode == .list {
                            DSAttributionBar(apps: content.listedBytes, other: content.otherBytes,
                                             highlighted: highlightedIndex(content)).equatable()
                        }
                    }
                }
            }
            if !content.isEmpty {
                DSSection {
                    switch state.mode {
                    case .list:
                        ProcessTableView(content: content, apps: page.apps, state: state, ui: ui,
                                         snapshot: processes.snapshot)
                    case .map:
                        DSTreemapPanel(items: MemoryPageModel.treemapItems(page.apps),
                                       size: CGSize(width: DSGrid.column, height: 300),
                                       hoveredID: state.hoveredID,
                                       onHover: { state.setHovered($0) },
                                       onSelect: { id in
                                           guard id != DSProcessList.otherID else { return }
                                           state.select(id)
                                           state.setMode(.list)
                                       })
                        DSCaption(text: content.footnote ?? DSStrings.footprintNote).padding(.top, 6)
                    }
                }
            }
        }
    }

    private func byAppMeta(_ page: MemoryPage) -> [DSMetaItem] {
        guard let bytes = page.readableBytes, let total = MonitorFormat.bytes(bytes) else { return [] }
        return [.reading(L10n.footprintKey, total)]
    }

    /// The attribution segment of the hovered app row stays at full opacity.
    private func highlightedIndex(_ content: DSProcessTableContent) -> Int? {
        guard let id = state.hoveredID ?? state.selectedID else { return nil }
        return content.rows.first { $0.id == id && $0.kind == .app }?.appIndex
    }
}

@MainActor
private struct MemoryHeaderView: View {
    let header: MemoryPage.Header
    let hover: ChartHoverState
    let ui: PanelUIState

    var body: some View {
        DSSection(showsRule: false) {
            HoverSectionHeader(L10n.memoryUsedSection, meta: header.meta, chart: .memory, hover: hover,
                               readout: { DSChartHover.readout($0, interval: SamplingPolicy.systemSampleInterval, unit: .memory) })
            HStack(alignment: .top, spacing: 8) {
                DSReadout(value: header.value, unit: "GB", sub: header.sub, width: 132)
                    .equatable()
                    .frame(width: 132, alignment: .leading)
                    .copyOnClick(header.value.map { "\(L10n.memoryUsedLabel) \($0) GB" }, ui)
                if let total = header.totalBytes {
                    DSScopeTrace(samples: header.samples, scale: .memory(totalBytes: total), size: .memory,
                                 label: L10n.memoryUsedChart)
                        .equatable()
                        .overlay {
                            HoverOverlay(chart: .memory, hover: hover) { hovered, onHover in
                                DSChartCrosshair.scope(samples: header.samples, scale: .memory(totalBytes: total), size: .memory,
                                                       hovered: hovered, onHover: onHover)
                            }
                        }
                }
            }
            if !header.activity.isEmpty {
                DSMetaLine(items: header.activity).equatable().padding(.top, 6)
            }
        }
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
    let snapshot: ProcessSnapshot?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DSProcessHeaderRow(sort: state.list.sort) { state.sort($0, apps: apps) }
            ForEach(content.rows) { row in rowView(row) }
            if let other = content.other {
                DSRule().padding(.top, 3)
                rowView(other)
            }
            if let footnote = content.footnote {
                DSCaption(text: footnote).padding(.top, 5)
            }
        }
        .onHover { state.tableHover($0, apps: apps) }
        .background(keyboard)
    }

    private func rowView(_ row: DSProcessRow) -> some View {
        DSProcessRowView(row: row, hovered: state.hoveredID == row.id || state.selectedID == row.id)
            .equatable()
            .onTapGesture { if let id = row.toggleID { state.toggle(id) } }
            .onHover { inside in
                if inside { state.setHovered(row.id) } else if state.hoveredID == row.id { state.setHovered(nil) }
            }
            .contextMenu { menu(for: row) }
            .accessibilityAction(named: Text(verbatim: row.isExpanded ? DSStrings.collapsed : DSStrings.expanded)) {
                if let id = row.toggleID { state.toggle(id) }
            }
    }

    /// The app a row belongs to (a process group row names its app first).
    private func group(for row: DSProcessRow) -> ProcessGroup? {
        guard row.kind != .other else { return nil }
        let appID = row.kind == .app ? row.id : String(row.id.split(separator: "/").first ?? "")
        return snapshot?.groups.first { $0.id == appID }
    }

    @ViewBuilder
    private func menu(for row: DSProcessRow) -> some View {
        if let group = group(for: row) {
            Button(L10n.copyName) { ui.copy(group.name) }
            let pids = group.processes.map { String($0.pid) }
            if !pids.isEmpty {
                Button(L10n.copyPIDs) { ui.copy(pids.joined(separator: " ")) }
            }
            if let watts = group.powerWatts, watts.isFinite, watts > 0, let text = DSFormat.watts(watts) {
                Button(L10n.approximatePower(text)) {}.disabled(true)
            }
            Divider()
        }
        Button(L10n.openActivityMonitor) { ActivityMonitor.open() }
    }

    /// Hidden buttons carrying the arrow keys; they act on the visible app rows.
    private var keyboard: some View {
        ZStack {
            Button("") { state.moveSelection(by: -1, rows: content.rows) }.keyboardShortcut(.upArrow, modifiers: [])
            Button("") { state.moveSelection(by: 1, rows: content.rows) }.keyboardShortcut(.downArrow, modifiers: [])
            Button("") { state.setSelectedExpanded(true) }.keyboardShortcut(.rightArrow, modifiers: [])
            Button("") { state.setSelectedExpanded(false) }.keyboardShortcut(.leftArrow, modifiers: [])
            Button("") {
                if let id = state.selectedID, let group = snapshot?.groups.first(where: { $0.id == id }) { ui.copy(group.name) }
            }
            .keyboardShortcut("c", modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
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
