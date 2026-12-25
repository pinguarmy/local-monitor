import SwiftUI
import AppKit

// Chrome primitives of the panel: sections, header rows, readouts, tiles, ladders, the tab
// strip and the footer hints. They take plain values only, so a page maps its data onto them
// and none of them knows a store or a snapshot.

extension View {
    /// The conventions every instrument follows: it never animates implicitly and VoiceOver
    /// reads it as one element with a label and a sentence.
    func dsInstrument(label: String, value: String) -> some View {
        transaction { $0.animation = nil }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: label))
            .accessibilityValue(Text(verbatim: value))
    }
}

// MARK: - Section

/// A 1 pt separator in the rule colour.
struct DSRule: View, Equatable {
    var ink: DSInk = .rule
    @DSTheme() private var palette

    var body: some View {
        Rectangle()
            .fill(palette.color(ink))
            .frame(height: 1)
            .accessibilityHidden(true)
    }
}

/// A section of a page: a 1 pt rule on top, then the content on the 16 pt inset with 10 pt
/// above and 11 pt below. There are no cards; rules are the only separators.
struct DSSection<Content: View>: View {
    private let showsRule: Bool
    private let topPadding: CGFloat
    private let bottomPadding: CGFloat
    private let content: Content

    /// `showsRule` is false for the first section of a page, which sits under the tab strip.
    init(showsRule: Bool = true,
         topPadding: CGFloat = DSGrid.sectionTopPadding,
         bottomPadding: CGFloat = DSGrid.sectionBottomPadding,
         @ViewBuilder content: () -> Content) {
        self.showsRule = showsRule
        self.topPadding = topPadding
        self.bottomPadding = bottomPadding
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsRule { DSRule() }
            VStack(alignment: .leading, spacing: 0) { content }
                .padding(.top, topPadding)
                .padding(.bottom, bottomPadding)
                .padding(.horizontal, DSGrid.inset)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Level ladder

/// A coarse level out of a few steps (memory pressure: 3, thermal state: 4).
struct DSLadderLevel: Equatable {
    let steps: Int
    /// Lit steps, counted from the left.
    let level: Int

    init(steps: Int, level: Int) {
        self.steps = min(8, max(1, steps))
        self.level = min(self.steps, max(0, level))
    }

    static func pressure(level: Int) -> DSLadderLevel { DSLadderLevel(steps: 3, level: level) }
    static func thermal(level: Int) -> DSLadderLevel { DSLadderLevel(steps: 4, level: level) }

    /// One lit step is the normal state and stays neutral; two warn; three or more are critical.
    var tone: DSTone {
        if level >= 3 { return .critical }
        if level == 2 { return .warning }
        return .normal
    }

    /// Ink of the lit steps.
    var litInk: DSInk { tone.fillInk(normal: .strong) }

    static let stepWidth: CGFloat = 7
    static let stepHeight: CGFloat = 4
    static let stepGap: CGFloat = 2

    var size: CGSize {
        CGSize(width: CGFloat(steps) * (Self.stepWidth + Self.stepGap) - Self.stepGap, height: Self.stepHeight)
    }
}

/// The steps of a ladder alone; `DSLevelLadder` adds the word that must always follow them.
struct DSLadderMark: View, Equatable {
    let level: DSLadderLevel
    @DSTheme() private var palette

    var body: some View {
        // The renderer runs outside `body`, so it gets values, never the environment.
        let colors = palette
        let ladder = level
        Canvas { context, _ in
            var track = Path()
            var lit = Path()
            for index in 0..<ladder.steps {
                let rect = CGRect(x: CGFloat(index) * (DSLadderLevel.stepWidth + DSLadderLevel.stepGap), y: 0,
                                  width: DSLadderLevel.stepWidth, height: DSLadderLevel.stepHeight)
                if index < ladder.level {
                    lit.addPath(.dsRounded(rect, radius: 0.75))
                } else {
                    track.addPath(.dsRounded(rect, radius: 0.75))
                }
            }
            context.fill(track, with: .color(colors.track.color))
            context.fill(lit, with: .color(colors.color(ladder.litInk)))
        }
        .frame(width: ladder.size.width, height: ladder.size.height)
        .transaction { $0.animation = nil }
        .accessibilityHidden(true)
    }
}

/// A level ladder followed by its word. A status colour never stands alone: the steps may turn
/// warn or crit, the word says what the state is. With no level nothing is drawn.
struct DSLevelLadder: View, Equatable {
    enum Style: Equatable {
        /// In a header meta line: the word in SF Mono 10, ink2.
        case meta
        /// As a tile value: the word in SF Pro 12 medium, ink1.
        case tile
    }

    let level: DSLadderLevel?
    let word: String
    var style: Style = .tile
    /// What the ladder measures, for VoiceOver ("Thermal state"); the word is the value.
    var label: String = ""
    @DSTheme() private var palette

    var body: some View {
        if let level {
            HStack(alignment: .center, spacing: style == .tile ? 7 : 5) {
                DSLadderMark(level: level)
                DSType.text(word, style == .tile ? .word : .meta, style == .tile ? .ink1 : .ink2, in: palette)
                    .dsSingleLine()
            }
            .dsInstrument(label: label, value: word)
        }
    }
}

// MARK: - Section header

/// A small SF Symbol in a meta line: sized to the 10 pt meta text, in one ink, hidden from
/// VoiceOver (the line's words say the same).
struct DSMetaSymbol: View, Equatable {
    let name: String
    var ink: DSInk = .accent
    @DSTheme() private var palette

    /// Point size of the symbol: a little under the meta text so it sits inside its caps.
    static let size: CGFloat = 9

    var body: some View {
        Image(systemName: name)
            .font(.system(size: Self.size, weight: .semibold))
            .foregroundColor(palette.color(ink))
            .accessibilityHidden(true)
    }
}

/// One item of a header's meta line: an optional key, an optional ladder and values.
/// Items are separated by " · "; an item that is not in the array takes its separator with it,
/// which is how a missing reading closes up.
struct DSMetaItem: Equatable {
    struct Value: Equatable {
        let text: String
        /// The one emphasised reading of the line: ink1, medium.
        var strong = false
    }

    /// Drawn in ink3 ("load 1·5·15 m", "pressure").
    var key: String? = nil
    var ladder: DSLadderLevel? = nil
    /// Drawn in ink2, two spaces apart (see `DSMetaLine.joiner`).
    var values: [Value] = []
    /// An SF Symbol drawn first, before the key, as a mark ("bolt.fill" before "Charging").
    /// It is not read aloud: the words carry the meaning.
    var symbol: String? = nil
    /// The symbol's ink. A mark may take the accent; text never does.
    var symbolInk: DSInk = .accent

    /// A reading led by a symbol: "⚡ Charging" with the bolt in the accent.
    static func symbolReading(_ symbol: String, _ value: String, strong: Bool = false, ink: DSInk = .accent) -> DSMetaItem {
        DSMetaItem(values: [Value(text: value, strong: strong)], symbol: symbol, symbolInk: ink)
    }

    /// A key with one reading: "swap 1.21 GB".
    static func reading(_ key: String? = nil, _ value: String, strong: Bool = false) -> DSMetaItem {
        DSMetaItem(key: key, values: [Value(text: value, strong: strong)])
    }

    /// Text only, all in ink3 ("what the kernel says", "updated 14:32:08").
    static func note(_ text: String) -> DSMetaItem {
        DSMetaItem(key: text)
    }

    /// A ladder with its word: "pressure ▮▯▯ normal".
    static func level(_ key: String, _ ladder: DSLadderLevel, word: String) -> DSMetaItem {
        DSMetaItem(key: key, ladder: ladder, values: [Value(text: word)])
    }

    /// The whole item as a sentence fragment.
    var spoken: String {
        ([key].compactMap { $0 } + values.map { $0.text }).joined(separator: " ")
    }
}

/// The meta line of a section header: SF Mono 10, keys ink3, values ink2, strong values ink1.
struct DSMetaLine: View, Equatable {
    let items: [DSMetaItem]
    @DSTheme() private var palette

    /// What VoiceOver reads for the line.
    static func spoken(_ items: [DSMetaItem]) -> String {
        items.map { $0.spoken }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// What goes before a value that follows another value of the same item: two spaces, so
    /// "2.14  1.87  1.62" reads as three numbers; a value that continues the one before it
    /// ("5.71" then "/ 8.00 GB") keeps a single space. A key and its first value are always
    /// one space apart.
    static func joiner(before value: String) -> String {
        value.hasPrefix("/") ? " " : "  "
    }

    /// Space between a leading symbol and the text after it.
    static let symbolGap: CGFloat = 3

    private func valuesText(_ item: DSMetaItem, leadingSpace: Bool) -> Text {
        var text = Text(verbatim: "")
        for (index, value) in item.values.enumerated() {
            let space = index > 0 ? Self.joiner(before: value.text) : (leadingSpace ? " " : "")
            text = text + DSType.text(space + value.text, value.strong ? .metaStrong : .meta,
                                      value.strong ? .ink1 : .ink2, in: palette)
        }
        return text
    }

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                if index > 0 {
                    DSType.text(DSStrings.separator, .meta, .ink3, in: palette).dsSingleLine()
                }
                if let symbol = item.symbol {
                    DSMetaSymbol(name: symbol, ink: item.symbolInk)
                        .padding(.trailing, Self.symbolGap)
                }
                if let key = item.key {
                    DSType.text(key, .meta, .ink3, in: palette).lineLimit(1)
                }
                if let ladder = item.ladder {
                    DSLadderMark(level: ladder)
                        .padding(.leading, item.key == nil ? 0 : 6)
                        .padding(.trailing, item.values.isEmpty ? 0 : 6)
                }
                if !item.values.isEmpty {
                    valuesText(item, leadingSpace: item.key != nil && item.ladder == nil)
                        .lineLimit(1)
                        .layoutPriority(1)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: Self.spoken(items)))
    }
}

/// The header row of a section: label on the left, meta on the right, 16 pt high with 6 pt
/// under it. An accessory (a view toggle) may follow the meta.
struct DSSectionHeader<Accessory: View>: View {
    private let label: String
    private let meta: [DSMetaItem]
    private let bottomGap: CGFloat
    private let accessory: Accessory
    @DSTheme() private var palette

    init(_ label: String, meta: [DSMetaItem] = [], bottomGap: CGFloat = DSGrid.headerGap,
         @ViewBuilder accessory: () -> Accessory) {
        self.label = label
        self.meta = meta
        self.bottomGap = bottomGap
        self.accessory = accessory()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            DSType.text(label, .sectionLabel, .ink2, in: palette)
                .dsSingleLine()
                .layoutPriority(2)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if !meta.isEmpty { DSMetaLine(items: meta) }
            accessory
        }
        .frame(height: DSGrid.headerHeight)
        .padding(.bottom, bottomGap)
    }
}

extension DSSectionHeader where Accessory == EmptyView {
    init(_ label: String, meta: [DSMetaItem] = [], bottomGap: CGFloat = DSGrid.headerGap) {
        self.init(label, meta: meta, bottomGap: bottomGap) { EmptyView() }
    }
}

// MARK: - Readout

/// The big number of a section with its unit on the same baseline and an optional sub-line.
/// Without a value nothing is drawn: a reading that was not obtained has no placeholder.
struct DSReadout: View, Equatable {
    enum Size: Equatable {
        /// 28 pt: CPU, memory.
        case hero
        /// 40 pt: Mac charge.
        case power
        /// 22 pt: charge of a connected device.
        case device

        var role: DSTextRole {
            switch self {
            case .hero: return .hero
            case .power: return .heroPower
            case .device: return .heroDevice
            }
        }

        /// Line box of the number; the page's vertical budget is counted with these.
        var lineHeight: CGFloat {
            switch self {
            case .hero: return 30
            case .power: return 40
            case .device: return 24
            }
        }
    }

    let value: String?
    var unit: String = ""
    var size: Size = .hero
    /// "of 8.00 GB · 71%": SF Mono 10, ink2.
    var sub: String? = nil
    /// Warn or crit colour the number (a low charge); the unit stays ink2.
    var tone: DSTone = .normal
    /// Fixed column width (84 pt beside the CPU scope, 132 pt on Memory); nil hugs the text.
    var width: CGFloat? = nil
    @DSTheme() private var palette

    /// Space between the number and its unit, on top of the unit's own side bearing (about
    /// 0.5 pt): 2.5 to 3 pt in all, as in the mockups ("5.71 GB", "23 %").
    static let unitGap: CGFloat = 2

    /// The stack spacing that gives `unitGap`: the number's tracking also tightens the advance
    /// after its last digit, so that much is given back first.
    static func unitSpacing(_ size: Size) -> CGFloat {
        -size.role.style.tracking + unitGap
    }

    var body: some View {
        if let value {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: Self.unitSpacing(size)) {
                    DSType.text(value, size.role, tone.textInk, in: palette).dsSingleLine()
                    if !unit.isEmpty {
                        DSType.text(unit, .heroUnit, .ink2, in: palette).dsSingleLine()
                    }
                }
                .frame(height: size.lineHeight)
                if let sub {
                    DSType.text(sub, .meta, .ink2, in: palette).dsSingleLine()
                }
            }
            .frame(width: width, alignment: .leading)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: [value + unit, sub].compactMap { $0 }.joined(separator: ", ")))
        }
    }
}

// MARK: - Tiles

/// A run of a tile value: digits in the value style or a unit in the smaller unit style.
struct DSReadingPart: Equatable {
    let text: String
    var isUnit = false
}

enum DSTileValue: Equatable {
    /// Digits and units in SF Mono ("4,563" + " mAh", or "3" "d " "04" "h " "12" "m").
    case reading([DSReadingPart])
    /// A word in SF Pro 12 medium ("Off").
    case word(String)
    /// A ladder followed by its word ("Nominal").
    case ladder(DSLadderLevel, word: String)

    /// A number with an optional unit; the unit is set off by a space.
    static func number(_ number: String, unit: String = "") -> DSTileValue {
        .reading(unit.isEmpty
            ? [DSReadingPart(text: number)]
            : [DSReadingPart(text: number), DSReadingPart(text: " " + unit, isUnit: true)])
    }

    var spoken: String {
        switch self {
        case .reading(let parts): return parts.map { $0.text }.joined()
        case .word(let word): return word
        case .ladder(_, let word): return word
        }
    }
}

/// A label over a value. Build an array with only the tiles whose reading exists.
struct DSTile: Equatable, Identifiable {
    let label: String
    let value: DSTileValue
    var tone: DSTone = .normal
    /// Readings after the value on the same line, in the meta style (a block of a custom
    /// layout: "23 %  load 2.14"); it gives way first when the line is short.
    var detail: String? = nil
    /// The tooltip, where the tile says more than its value (the Uptime tile: since when the
    /// Mac is awake); nil for the row's own.
    var help: String? = nil

    var id: String { label }
}

struct DSStatTile: View, Equatable {
    let tile: DSTile
    @DSTheme() private var palette

    /// Room for a value: the 97 pt pitch less the 13 pt inset after a rule.
    static let valueRoom: CGFloat = DSGrid.tilePitch - 13

    /// Width of a reading in the tile's type (SF Mono 13 medium digits, SF Mono 10 units);
    /// nil for a word or a ladder, which are SF Pro. A value never shrinks to fit: a reading
    /// wider than `valueRoom` needs the last tile of a row (it takes the rest of the row) or a
    /// shorter format.
    static func valueWidth(_ value: DSTileValue) -> CGFloat? {
        guard case .reading(let parts) = value else { return nil }
        let unit = DSTextRole.unit.style
        let number = DSTextRole.value.style
        return parts.reduce(0) { total, part in
            total + (part.isUnit ? DSMono.width(of: part.text, size: unit.size, weight: unit.weight)
                                 : DSMono.width(of: part.text, size: number.size, weight: number.weight))
        }
    }

    private var valueText: Text {
        switch tile.value {
        case .reading(let parts):
            var text = Text(verbatim: "")
            for part in parts {
                text = text + (part.isUnit
                    ? DSType.text(part.text, .unit, .ink2, in: palette)
                    : DSType.text(part.text, .value, tile.tone.textInk, in: palette))
            }
            return text
        case .word(let word):
            return DSType.text(word, .word, tile.tone.textInk, in: palette)
        case .ladder(_, let word):
            return DSType.text(word, .word, .ink1, in: palette)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // No scale factor here: a text that may shrink has a flexible height, and a stack
            // then squeezes it even when there is room.
            DSType.text(tile.label, .tileLabel, .ink3, in: palette)
                .lineLimit(1)
                .fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .center, spacing: 7) {
                if case .ladder(let level, _) = tile.value {
                    DSLadderMark(level: level)
                }
                // One size for every reading: no scale factor, so a long value never shrinks
                // below its neighbours (see `valueWidth`).
                valueText
                    .lineLimit(1)
                    .layoutPriority(1)
                if let detail = tile.detail {
                    DSType.text(detail, .meta, .ink2, in: palette)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(height: 16)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: tile.label))
        .accessibilityValue(Text(verbatim: [tile.value.spoken, tile.detail].compactMap { $0 }.joined(separator: ", ")))
    }
}

/// Tiles on the 97 pt pitch, separated by 1 pt rules with a 12 pt inset. Tiles flow left: a
/// missing tile leaves no hole, and more than `perRow` wrap to a further row. The last tile of
/// a row may use the rest of the row (the uptime tile needs it).
struct DSTileRow: View, Equatable {
    let tiles: [DSTile]
    var perRow = 4
    @DSTheme() private var palette

    /// The tiles split into balanced rows of at most `perRow`: as few rows as `perRow`
    /// allows, filled as evenly as possible, so five tiles are 3 + 2 (not 4 + 1 with one tile
    /// orphaned on its own row) and six are 3 + 3.
    static func rows(_ tiles: [DSTile], perRow: Int) -> [[DSTile]] {
        guard !tiles.isEmpty else { return [] }
        let limit = max(1, perRow)
        let rowCount = (tiles.count + limit - 1) / limit
        let size = (tiles.count + rowCount - 1) / rowCount
        return stride(from: 0, to: tiles.count, by: size).map { Array(tiles[$0..<min(tiles.count, $0 + size)]) }
    }

    var body: some View {
        let rows = Self.rows(tiles, perRow: perRow)
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(alignment: .top, spacing: 0) {
                        // Identified by position: two tiles may carry the same label.
                        ForEach(Array(row.enumerated()), id: \.offset) { index, tile in
                            DSStatTile(tile: tile)
                                .padding(.leading, index == 0 ? 0 : 13)
                                .frame(minWidth: DSGrid.tilePitch,
                                       maxWidth: index == row.count - 1 ? .infinity : DSGrid.tilePitch,
                                       alignment: .leading)
                                .overlay(alignment: .leading) {
                                    if index > 0 {
                                        Rectangle().fill(palette.color(.rule)).frame(width: 1)
                                    }
                                }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Keycap hint

/// A footer hint in the style of a terminal status line: a keycap and what the key does.
/// It is a real button. `inverted` draws the keycap filled, for a mode that is on (Pin).
struct DSKeycapHint: View {
    let key: String
    let label: String
    var inverted = false
    let action: () -> Void
    @DSTheme() private var palette

    /// The keycap's outline: the axis ink, one step stronger than a rule. A rule-coloured
    /// outline on a 16 pt keycap vanished on the dark material.
    static let borderInk: DSInk = .axis

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 5) {
                DSType.text(key, .keycap, inverted ? .surface : .ink2, in: palette)
                    .dsSingleLine()
                    .padding(.horizontal, 5)
                    .frame(height: 16)
                    .background(RoundedRectangle(cornerRadius: 3.5)
                        .fill(inverted ? palette.color(.ink1) : Color.clear))
                    .overlay(RoundedRectangle(cornerRadius: 3.5)
                        .strokeBorder(palette.color(inverted ? .ink1 : Self.borderInk), lineWidth: 1))
                DSType.text(label, .hint, .ink2, in: palette).dsSingleLine()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text(verbatim: inverted ? DSStrings.pinned : ""))
    }
}

// MARK: - Tab strip

struct DSTabItem: Equatable, Identifiable {
    let id: Int
    let label: String
    /// The tab's live value ("23%"); nil when there is none (a Mac without a battery).
    var value: String? = nil
    /// See `DSTabCell.valueField`.
    var valueField: Int? = nil
}

/// One cell of the tab strip: label and live value, 30 pt high. The selected cell has its
/// label in ink1 semibold and a 2 pt accent underline across the whole cell.
struct DSTabCell: View, Equatable {
    let label: String
    var value: String? = nil
    var selected = false
    /// Characters kept for the value whether there is one or not (4 for a percentage, 2 for a
    /// count), so the label never moves when a value comes or goes; nil keeps room only for a
    /// value that is there (tabs that never have one).
    var valueField: Int? = nil
    /// A name longer than the cell is cut with an ellipsis (a strip with more tabs than room).
    var truncates = false
    @DSTheme() private var palette

    /// The space between the label and the value.
    static let valueGap: CGFloat = 6

    /// The width the cell's content needs.
    static func width(label: String, value: String?, valueField: Int?, selected: Bool) -> CGFloat {
        let style = (selected ? DSTextRole.tabLabelSelected : .tabLabel).style
        let font = NSFont.systemFont(ofSize: style.size, weight: style.weight.nsWeight)
        let name = (label as NSString).size(withAttributes: [.font: font, .kern: style.tracking]).width
        guard let field = valueField ?? value.map(valueFieldCharacters) else { return name }
        return name + valueGap + DSMono.width(characters: max(field, value?.count ?? 0), role: .meta)
    }

    /// What VoiceOver reads: "Memory, 71%".
    static func spoken(label: String, value: String?) -> String {
        [label, value].compactMap { $0 }.joined(separator: ", ")
    }

    /// Characters of the value's fixed field: a percentage gets room for "100%", anything else
    /// (the device count) two characters, so the label does not move when the value gains a
    /// digit. A longer value gets its own length.
    static func valueFieldCharacters(_ value: String) -> Int {
        max(value.hasSuffix("%") ? 4 : 2, value.count)
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.valueGap) {
            DSType.text(label, selected ? .tabLabelSelected : .tabLabel, selected ? .ink1 : .ink2, in: palette)
                .lineLimit(1)
                .truncationMode(.tail)
                .fixedSize(horizontal: !truncates, vertical: false)
            if let field = valueField ?? value.map(Self.valueFieldCharacters) {
                DSType.text(value ?? "", .meta, selected ? .ink2 : .ink3, in: palette)
                    .dsSingleLine()
                    .frame(width: DSMono.width(characters: max(field, value?.count ?? 0), role: .meta), alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .overlay(alignment: .bottom) {
            if selected {
                Rectangle().fill(palette.color(.accent)).frame(height: 2)
            }
        }
        .contentShape(Rectangle())
        .transaction { $0.animation = nil }
    }
}

/// The tab strip: equal cells inside the 16 pt inset over a 1 pt rule spanning the panel.
struct DSTabStrip: View {
    let tabs: [DSTabItem]
    let selection: Int
    let onSelect: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            ForEach(tabs) { tab in
                Button {
                    onSelect(tab.id)
                } label: {
                    DSTabCell(label: tab.label, value: tab.value, selected: tab.id == selection, valueField: tab.valueField)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: DSTabCell.spoken(label: tab.label, value: tab.value)))
                .accessibilityAddTraits(tab.id == selection ? .isSelected : [])
            }
        }
        .padding(.horizontal, DSGrid.inset)
        .background(alignment: .bottom) { DSRule() }
    }
}

// MARK: - View toggle

/// A two-segment (or more) toggle that fits a header row: "list | map". The choice belongs to
/// the page and lives for the session only.
struct DSViewToggle: View {
    let labels: [String]
    let selection: Int
    /// What VoiceOver says for each segment when a label is an abbreviation ("2m"); the
    /// label itself where this has no entry.
    var spoken: [String] = []
    let onSelect: (Int) -> Void
    @DSTheme() private var palette

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(labels.enumerated()), id: \.offset) { index, label in
                Button {
                    onSelect(index)
                } label: {
                    DSType.text(label, index == selection ? .metaStrong : .meta,
                                index == selection ? .ink1 : .ink3, in: palette)
                        .dsSingleLine()
                        .padding(.horizontal, 6)
                        .frame(height: 14)
                        .background(RoundedRectangle(cornerRadius: 2.5)
                            .fill(index == selection ? palette.color(.track) : Color.clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: index < spoken.count ? spoken[index] : label))
                .accessibilityAddTraits(index == selection ? .isSelected : [])
            }
        }
        .padding(1)
        .overlay(RoundedRectangle(cornerRadius: 3.5).strokeBorder(palette.color(.rule), lineWidth: 1))
        .transaction { $0.animation = nil }
    }
}

// MARK: - "Top" line

/// One consumer in a "Top" line.
struct DSTopItem: Equatable, Identifiable {
    enum Kind: Equatable {
        case cpu, memory
    }

    let name: String
    /// The emphasised part of the value, drawn in ink1 ("1.02"); may be empty.
    var number: String = ""
    /// The rest, drawn in ink2 ("G", or a whole value such as "84.3%").
    var unit: String = ""
    /// Characters of the widest usual value of its kind. Kept for callers; `DSTopLine` no
    /// longer pads values to it (each item has a fixed slot instead, see `DSTopLine`).
    var field: Int = 0

    /// The name; a line identifies its items by position, since two apps can share a name.
    var id: String { name }

    /// The widest usual value of a kind: "100.0%" for CPU, "1.02G" / "870M" for memory. A
    /// value of that width or less never moves the items after it.
    static func fieldCharacters(_ kind: Kind) -> Int {
        switch kind {
        case .cpu: return 6
        case .memory: return 5
        }
    }

    /// The field in points, in the meta style the values are drawn in.
    static func fieldWidth(_ kind: Kind) -> CGFloat {
        DSMono.width(characters: fieldCharacters(kind), role: .meta)
    }

    /// CPU on the Activity Monitor convention (100 % is one core): "84.3%", all in ink2.
    static func cpu(name: String, percent: Double) -> DSTopItem? {
        guard let value = DSFormat.oneDecimal(percent) else { return nil }
        return DSTopItem(name: name, unit: value + "%", field: fieldCharacters(.cpu))
    }

    /// Memory in compact units: "1.02" in ink1 and "G" in ink2.
    static func memory(name: String, bytes: Double) -> DSTopItem? {
        guard let quantity = DSFormat.memory(bytes) else { return nil }
        return DSTopItem(name: name, number: quantity.number, unit: String(quantity.unit.prefix(1)),
                         field: fieldCharacters(.memory))
    }

    var spoken: String { "\(name) \(number)\(unit)" }
}

/// The "Top" status line: a key and up to three consumers, as many as fit with whole names
/// (at least one, whose name may then be cut). Values never truncate.
/// With `showsChevron` the line ends in a chevron: the page wraps it in a button to a tab;
/// with a `note` it ends in that note, in ink3 ("per core": what the values are of).
/// Without items nothing is drawn.
///
/// Layout (`DSTopLineFlow`): after the key the items flow at 16 pt gaps, each its name
/// followed 6 pt later by its value, so a value always sits next to the name it belongs to.
/// When they do not fit, each keeps its natural width up to a fair share of the room and the
/// width a short item leaves goes to the longer ones (`widths`): only the longest names are
/// cut, never a value.
struct DSTopLine: View, Equatable {
    let items: [DSTopItem]
    var showsChevron = false
    var note: String? = nil
    @DSTheme() private var palette

    /// Consumers shown at most.
    static let slots = 3
    /// Space between two items.
    static let slotGap: CGFloat = 16
    /// Space between the key and the first slot.
    static let keyGap: CGFloat = 12
    /// Space between a name and its value.
    static let nameValueGap: CGFloat = 6
    /// Room kept at the end for the chevron.
    static let chevronRoom: CGFloat = 14

    /// What VoiceOver reads for the line.
    static func spoken(_ items: [DSTopItem]) -> String {
        items.prefix(slots).map { $0.spoken }.joined(separator: DSStrings.listSeparator)
    }

    /// The widths of items whose natural widths are `natural` in `available` points with
    /// `gap` between them. When they fit, each keeps its own width (the items flow). When they
    /// do not, the narrowest are served first: each takes its natural width up to an equal
    /// share of what is left, so the room a short item does not use goes to the longer ones
    /// and only the longest are cut.
    nonisolated static func widths(natural: [CGFloat], available: CGFloat, gap: CGFloat = 16) -> [CGFloat] {
        guard !natural.isEmpty else { return [] }
        let gaps = gap * CGFloat(natural.count - 1)
        if natural.reduce(0, +) + gaps <= available { return natural }
        var remaining = max(0, available - gaps)
        var widths = natural
        var left = natural.count
        for index in natural.indices.sorted(by: { natural[$0] < natural[$1] }) {
            let width = min(natural[index], remaining / CGFloat(left))
            widths[index] = width
            remaining -= width
            left -= 1
        }
        return widths
    }

    private func item(_ item: DSTopItem) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.nameValueGap) {
            DSType.text(item.name, .nameSmall, .ink1, in: palette)
                .lineLimit(1)
                .truncationMode(.tail)
            (DSType.text(item.number, .meta, .ink1, in: palette)
                + DSType.text(item.unit, .meta, .ink2, in: palette))
                .dsSingleLine()
                .layoutPriority(1)
        }
    }

    var body: some View {
        if !items.isEmpty {
            // Whole names read better than three cut ones: show as many of the top consumers
            // as fit at their natural width (three, then two), else one, cut if it must be.
            ViewThatFits(in: .horizontal) {
                line(count: 3)
                line(count: 2)
                line(count: 1)
            }
            .dsInstrument(label: DSStrings.top(count: min(Self.slots, items.count)),
                          value: [Self.spoken(items), note].compactMap { $0 }.joined(separator: DSStrings.listSeparator))
        }
    }

    private func line(count: Int) -> some View {
        let shown = Array(items.prefix(min(count, Self.slots)))
        return HStack(alignment: .firstTextBaseline, spacing: Self.keyGap) {
            DSType.text(DSStrings.top(count: shown.count), .tileLabel, .ink3, in: palette)
                .dsSingleLine()
            DSTopLineFlow(gap: Self.slotGap) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, entry in
                    item(entry)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let note {
                DSType.text(note, .meta, .ink3, in: palette).dsSingleLine()
            }
        }
        .padding(.trailing, showsChevron ? Self.chevronRoom : 0)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 14)
        .overlay(alignment: .trailing) {
            if showsChevron { DSChevronMark(direction: .right) }
        }
    }
}

/// The items of a "Top" line, side by side at `gap`, widths from `DSTopLine.widths`, on one
/// first baseline.
struct DSTopLineFlow: Layout {
    let gap: CGFloat

    private func natural(_ subviews: Subviews) -> [CGFloat] {
        subviews.map { $0.sizeThatFits(.unspecified).width }
    }

    private func baseline(_ subview: LayoutSubview, width: CGFloat) -> CGFloat {
        subview.dimensions(in: ProposedViewSize(width: width, height: nil))[VerticalAlignment.firstTextBaseline]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let natural = natural(subviews)
        let flow = natural.reduce(0, +) + gap * CGFloat(max(0, natural.count - 1))
        let width = proposal.width.map { min($0, flow) } ?? flow
        let widths = DSTopLine.widths(natural: natural, available: width, gap: gap)
        let height = zip(subviews, widths).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let widths = DSTopLine.widths(natural: natural(subviews), available: bounds.width, gap: gap)
        let baselines = zip(subviews, widths).map { baseline($0, width: $1) }
        let top = baselines.max() ?? 0
        var x = bounds.minX
        for (index, subview) in subviews.enumerated() {
            subview.place(at: CGPoint(x: x, y: bounds.minY + top - baselines[index]), anchor: .topLeading,
                          proposal: ProposedViewSize(width: widths[index], height: nil))
            x += widths[index] + gap
        }
    }

    func explicitAlignment(of guide: VerticalAlignment, in bounds: CGRect, proposal: ProposedViewSize,
                           subviews: Subviews, cache: inout ()) -> CGFloat? {
        guard guide == .firstTextBaseline || guide == .lastTextBaseline else { return nil }
        let widths = DSTopLine.widths(natural: natural(subviews), available: bounds.width, gap: gap)
        return zip(subviews, widths).map { baseline($0, width: $1) }.max().map { bounds.minY + $0 }
    }
}

/// A note at the foot of a section: SF Pro 10 with 14 pt lines, ink3.
struct DSCaption: View, Equatable {
    let text: String
    @DSTheme() private var palette

    var body: some View {
        DSType.text(text, .caption, .ink3, in: palette)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
