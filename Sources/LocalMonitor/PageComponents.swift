import SwiftUI

// Pieces the four pages share, composed from the DS components.

extension View {
    /// Clicking copies `text` ("CPU 23%") and the footer says so for a second.
    func copyOnClick(_ text: String?, _ ui: PanelUIState) -> some View {
        contentShape(Rectangle())
            .onTapGesture { if let text { ui.copy(text) } }
            .accessibilityAction(named: Text(verbatim: L10n.copy)) { if let text { ui.copy(text) } }
    }
}

/// `DSTileRow` with a click-to-copy on each tile (the DS row has no per-tile action). Same
/// measures: 97 pt pitch, 1 pt rules, 13 pt inset, the last tile takes the rest of its row.
struct CopyTileRow: View, Equatable {
    let tiles: [DSTile]
    var perRow = 4
    let ui: PanelUIState
    @DSTheme() private var palette

    static func == (lhs: CopyTileRow, rhs: CopyTileRow) -> Bool {
        lhs.tiles == rhs.tiles && lhs.perRow == rhs.perRow
    }

    var body: some View {
        let rows = DSTileRow.rows(tiles, perRow: perRow)
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: 0) {
                        ForEach(Array(row.enumerated()), id: \.element.id) { index, tile in
                            DSStatTile(tile: tile)
                                .padding(.leading, index == 0 ? 0 : 13)
                                .frame(minWidth: DSGrid.tilePitch,
                                       maxWidth: index == row.count - 1 ? .infinity : DSGrid.tilePitch,
                                       alignment: .leading)
                                .overlay(alignment: .leading) {
                                    if index > 0 { Rectangle().fill(palette.color(.rule)).frame(width: 1) }
                                }
                                .copyOnClick(tile.label + " " + tile.value.spoken, ui)
                        }
                    }
                }
            }
        }
    }
}

/// A header whose meta is replaced by the read-out of the hovered sample. Observes only the
/// hover state, so pointer movement re-evaluates this row and the crosshair, nothing else.
struct HoverSectionHeader<Accessory: View>: View {
    let label: String
    let meta: [DSMetaItem]
    let chart: ChartHoverState.Chart
    let readout: (DSChartReading) -> String
    @ObservedObject var hover: ChartHoverState
    let accessory: Accessory

    init(_ label: String, meta: [DSMetaItem], chart: ChartHoverState.Chart, hover: ChartHoverState,
         readout: @escaping (DSChartReading) -> String, @ViewBuilder accessory: () -> Accessory) {
        self.label = label
        self.meta = meta
        self.chart = chart
        self.hover = hover
        self.readout = readout
        self.accessory = accessory()
    }

    var body: some View {
        if let reading = hover.reading(chart) {
            DSSectionHeader(label, meta: [.reading(nil, readout(reading), strong: true)]) { accessory }
        } else {
            DSSectionHeader(label, meta: meta) { accessory }
        }
    }
}

extension HoverSectionHeader where Accessory == EmptyView {
    init(_ label: String, meta: [DSMetaItem], chart: ChartHoverState.Chart, hover: ChartHoverState,
         readout: @escaping (DSChartReading) -> String) {
        self.init(label, meta: meta, chart: chart, hover: hover, readout: readout) { EmptyView() }
    }
}

/// The crosshair overlay of one chart, observing the hover state so the chart itself (an
/// Equatable view keyed on its samples) is not re-evaluated while the pointer moves.
struct HoverOverlay: View {
    let chart: ChartHoverState.Chart
    @ObservedObject var hover: ChartHoverState
    let make: (_ hovered: Int?, _ onHover: @escaping (DSChartReading?) -> Void) -> DSChartCrosshair

    var body: some View {
        make(hover.reading(chart)?.index) { [hover, chart] reading in hover.set(chart, reading) }
    }
}

/// A statement in place of a page's content: a title, an optional sentence and numbered steps.
struct PageStatement: View, Equatable {
    let title: String
    var tone: DSTone = .normal
    var detail: String? = nil
    var steps: [String] = []
    @DSTheme() private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            DSType.text(title, .deviceName, tone.textInk, in: palette)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let detail {
                DSType.text(detail, .name, .ink2, in: palette)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !steps.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            DSType.text("\(index + 1)", .meta, .ink3, in: palette).frame(width: 10, alignment: .trailing)
                            DSType.text(step, .name, .ink1, in: palette).fixedSize(horizontal: false, vertical: true)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
