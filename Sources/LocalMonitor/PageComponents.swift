import SwiftUI

// Pieces the four pages share, composed from the DS components.

extension View {
    /// Clicking copies `text` ("CPU 23%") and the footer says so; the tooltip says the click
    /// copies (`help`, "Click to copy" unless the value says what it copies).
    func copyOnClick(_ text: String?, _ ui: PanelUIState, help: String = L10n.clickToCopy) -> some View {
        contentShape(Rectangle())
            .onTapGesture { if let text { ui.copy(text) } }
            .help(text == nil ? "" : help)
            .accessibilityActions { if let text { Button(L10n.copy) { ui.copy(text) } } }
    }
}

/// `DSTileRow` with a click-to-copy on each tile (the DS row has no per-tile action). Same
/// measures: 97 pt pitch, 1 pt rules, 13 pt inset, the last tile takes the rest of its row.
struct CopyTileRow: View, Equatable {
    let tiles: [DSTile]
    var perRow = 4
    let ui: PanelUIState
    /// The tile pitch: 97 pt, or a block's width shared by its tiles.
    var pitch = DSGrid.tilePitch
    @DSTheme() private var palette

    static func == (lhs: CopyTileRow, rhs: CopyTileRow) -> Bool {
        lhs.tiles == rhs.tiles && lhs.perRow == rhs.perRow && lhs.pitch == rhs.pitch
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
                                .frame(minWidth: pitch,
                                       maxWidth: index == row.count - 1 ? .infinity : pitch,
                                       alignment: .leading)
                                .overlay(alignment: .leading) {
                                    if index > 0 { Rectangle().fill(palette.color(.rule)).frame(width: 1) }
                                }
                                .copyOnClick(tile.label + " " + tile.value.spoken, ui, help: tile.help ?? L10n.clickToCopy)
                        }
                    }
                }
            }
        }
    }
}

/// A header whose meta is replaced by the read-out of the hovered sample. Observes only the
/// hover state, so pointer movement re-evaluates this row and the crosshair, nothing else.
/// The read-out is rebuilt from the stored plot position and the chart's current samples on
/// every render (`reading`), so it follows each new sample under a resting pointer.
struct HoverSectionHeader<Accessory: View>: View {
    let label: String
    let meta: [DSMetaItem]
    let chart: ChartHoverState.Chart
    /// The reading at a plot position of the chart's current window.
    let reading: (Int) -> DSChartReading?
    let readout: (DSChartReading) -> [DSMetaItem]
    @ObservedObject var hover: ChartHoverState
    let accessory: Accessory

    init(_ label: String, meta: [DSMetaItem], chart: ChartHoverState.Chart, hover: ChartHoverState,
         reading: @escaping (Int) -> DSChartReading?, readout: @escaping (DSChartReading) -> [DSMetaItem],
         @ViewBuilder accessory: () -> Accessory) {
        self.label = label
        self.meta = meta
        self.chart = chart
        self.hover = hover
        self.reading = reading
        self.readout = readout
        self.accessory = accessory()
    }

    var body: some View {
        if let slot = hover.slot(chart), let current = reading(slot) {
            DSSectionHeader(label, meta: readout(current)) { accessory }
        } else {
            DSSectionHeader(label, meta: meta) { accessory }
        }
    }
}

extension HoverSectionHeader where Accessory == EmptyView {
    init(_ label: String, meta: [DSMetaItem], chart: ChartHoverState.Chart, hover: ChartHoverState,
         reading: @escaping (Int) -> DSChartReading?, readout: @escaping (DSChartReading) -> [DSMetaItem]) {
        self.init(label, meta: meta, chart: chart, hover: hover, reading: reading, readout: readout) { EmptyView() }
    }
}

/// The crosshair overlay of one chart, observing the hover state so the chart itself (an
/// Equatable view keyed on its samples) is not re-evaluated while the pointer moves. It stores
/// the hovered plot position, never the reading.
struct HoverOverlay: View {
    let chart: ChartHoverState.Chart
    @ObservedObject var hover: ChartHoverState
    let make: (_ hoveredSlot: Int?, _ onHover: @escaping (DSChartReading?) -> Void) -> DSChartCrosshair

    var body: some View {
        make(hover.slot(chart)) { [hover, chart] reading in hover.set(chart, slot: reading?.slot) }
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
                line(detail)
            }
            if !steps.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            DSType.text("\(index + 1)", .meta, .ink3, in: palette).frame(width: 10, alignment: .trailing)
                            line(step)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A detail or step that names a key ("Press ⌘R to read again.") draws the key as a
    /// keycap, the same as the footer's, when it fits on one line; any other is plain text that
    /// wraps.
    @ViewBuilder
    private func line(_ text: String) -> some View {
        if let parts = KeycapText.split(text) {
            ViewThatFits(in: .horizontal) {
                keycapLine(parts)
                plain(text)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: text))
        } else {
            plain(text)
        }
    }

    /// In ink2 under the ink1 title, as in the mockup.
    private func plain(_ text: String) -> some View {
        DSType.text(text, .name, .ink2, in: palette).fixedSize(horizontal: false, vertical: true)
    }

    private func keycapLine(_ parts: (before: String, key: String, after: String)) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if !parts.before.isEmpty { DSType.text(parts.before, .name, .ink2, in: palette).dsSingleLine() }
            DSType.text(parts.key, .keycap, .ink2, in: palette)
                .dsSingleLine()
                .padding(.horizontal, 5)
                .frame(height: 16)
                .overlay(RoundedRectangle(cornerRadius: 3.5).strokeBorder(palette.color(.rule), lineWidth: 1))
            if !parts.after.isEmpty { DSType.text(parts.after, .name, .ink2, in: palette).dsSingleLine() }
        }
    }
}

/// Finds the key a sentence names, so it can be drawn as a keycap.
enum KeycapText {
    static let keys = ["⌘R"]

    /// The text before the key (trailing space removed), the key, and the text after it
    /// (leading space removed); nil when the sentence names no key.
    static func split(_ text: String) -> (before: String, key: String, after: String)? {
        for key in keys {
            guard let range = text.range(of: key) else { continue }
            let before = String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let after = String(text[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            return (before, key, after)
        }
        return nil
    }
}
