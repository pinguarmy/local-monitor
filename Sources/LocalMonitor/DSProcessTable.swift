import SwiftUI

// The pieces of the per-app table as plain views over `DSProcessRow` values. Sorting,
// expansion and the frozen order live in `DSProcessList`; these views only draw a row and
// report clicks and hovers.

/// Column widths in points: rank | disclosure | name (flexible) | processes | CPU % | memory | bar.
enum DSProcessColumns {
    static let rank: CGFloat = 16
    static let disclosure: CGFloat = 12
    static let processes: CGFloat = 30
    static let cpu: CGFloat = 46
    static let memory: CGFloat = 64
    /// 8 pt inset and the 60 × 4 pt bar.
    static let bar: CGFloat = 68
    static let barInset: CGFloat = 8
    static let barWidth: CGFloat = 60
    static let barHeight: CGFloat = 4
    /// The hover fill bleeds this far beyond the content column on each side.
    static let hoverBleed: CGFloat = 6

    /// Width left for the name in a table `width` wide.
    static func name(tableWidth: CGFloat = DSGrid.column) -> CGFloat {
        max(0, tableWidth - rank - disclosure - processes - cpu - memory - bar)
    }

    /// Width of a row's bar fill: proportional, but a row with any memory keeps a visible stub.
    static func barFill(fraction: Double?) -> CGFloat {
        guard let fraction, fraction.isFinite, fraction > 0 else { return 0 }
        return min(barWidth, max(1.5, DSGrid.snap(CGFloat(min(1, fraction)) * barWidth)))
    }
}

/// The tree guide of a group row: a vertical line with a stub to the name; the last row's line
/// stops at the stub.
struct DSTreeGuide: Shape {
    let isLast: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let x = rect.minX + 3.5
        let midY = DSGrid.snap(rect.midY) + (rect.height.truncatingRemainder(dividingBy: 2) == 0 ? 0.5 : 0)
        path.move(to: CGPoint(x: x, y: rect.minY))
        path.addLine(to: CGPoint(x: x, y: isLast ? midY : rect.maxY))
        path.move(to: CGPoint(x: x, y: midY))
        path.addLine(to: CGPoint(x: x + 6, y: midY))
        return path
    }
}

/// The 60 × 4 pt bar at the end of a row.
struct DSRowBar: View, Equatable {
    let fraction: Double?
    var ink: DSInk = .accent
    @DSTheme() private var palette

    var body: some View {
        RoundedRectangle(cornerRadius: 1)
            .fill(palette.color(.track))
            .frame(width: DSProcessColumns.barWidth, height: DSProcessColumns.barHeight)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(palette.color(ink))
                    .frame(width: DSProcessColumns.barFill(fraction: fraction))
            }
            .transaction { $0.animation = nil }
            .accessibilityHidden(true)
    }
}

/// The header of the table. The sorted column is drawn in ink1 with a chevron (down: largest
/// first); CPU % and Memory are buttons.
struct DSProcessHeaderRow: View {
    let sort: DSProcessSort
    let onSort: (DSProcessSortKey) -> Void
    @DSTheme() private var palette

    private func label(_ text: String, active: Bool = false) -> some View {
        DSType.text(text, .tileLabel, active ? .ink1 : .ink3, in: palette).dsSingleLine()
    }

    static let chevronGap: CGFloat = 4
    static let chevronWidth: CGFloat = 9

    /// What VoiceOver adds to a sortable column's name.
    static func spokenState(_ key: DSProcessSortKey, sort: DSProcessSort) -> String {
        guard sort.key == key else { return DSStrings.notSorted }
        return sort.ascending ? DSStrings.sortedAscending : DSStrings.sortedDescending
    }

    /// `chevronHangs`: the label stays right-aligned over its numbers and the chevron hangs
    /// into the free space after the column. The CPU column is too narrow to hold both, and
    /// its neighbour's label leaves that space; Memory keeps label and chevron inside.
    private func sortable(_ text: String, _ key: DSProcessSortKey, width: CGFloat, chevronHangs: Bool = false) -> some View {
        Button {
            onSort(key)
        } label: {
            HStack(alignment: .center, spacing: Self.chevronGap) {
                label(text, active: sort.key == key)
                if sort.key == key {
                    DSChevronMark(direction: sort.ascending ? .up : .down, ink: .ink1)
                        .frame(width: Self.chevronWidth)
                }
            }
            .fixedSize()
            .offset(x: chevronHangs && sort.key == key ? Self.chevronGap + Self.chevronWidth : 0)
            .frame(width: width, height: 18, alignment: .trailing)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: text))
        .accessibilityValue(Text(verbatim: Self.spokenState(key, sort: sort)))
    }

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            label(DSStrings.columnRank).frame(width: DSProcessColumns.rank + DSProcessColumns.disclosure, alignment: .leading)
            label(DSStrings.columnApp).frame(maxWidth: .infinity, alignment: .leading)
            label(DSStrings.columnProcesses).frame(width: DSProcessColumns.processes, alignment: .trailing)
            sortable(DSStrings.columnCPU, .cpu, width: DSProcessColumns.cpu, chevronHangs: true)
            sortable(DSStrings.columnMemory, .memory, width: DSProcessColumns.memory)
            Color.clear.frame(width: DSProcessColumns.bar, height: 1)
        }
        .frame(height: 18)
        .overlay(alignment: .bottom) { DSRule() }
        .padding(.bottom, 2)
        .transaction { $0.animation = nil }
    }
}

/// One row of the table: an app (20 pt), a process group with tree guides (17 pt) or the
/// "Other apps" bucket (22 pt). `hovered` draws the hover fill; an expanded app keeps it.
struct DSProcessRowView: View, Equatable {
    let row: DSProcessRow
    var hovered = false
    @DSTheme() private var palette

    private var isChild: Bool { row.kind == .group || row.kind == .groupMore }

    private var rankText: String {
        switch row.kind {
        case .app: return row.rank.map { DSFormat.rank($0) } ?? ""
        case .other: return row.isExpanded ? "−" : "+"
        case .group, .groupMore: return ""
        }
    }

    private var nameText: Text {
        switch row.kind {
        case .app:
            return DSType.text(row.name, .name, .ink1, in: palette)
        case .group, .groupMore:
            return DSType.text(row.name, .nameSmall, .ink2, in: palette)
        case .other:
            var text = DSType.text(row.name, .name, .ink2, in: palette)
            if let detail = row.detail {
                text = text + DSType.text(" " + detail, .nameSmall, .ink3, in: palette)
            }
            return text
        }
    }

    private var cpuText: Text? {
        guard let cpu = row.cpuPercent, let value = DSFormat.oneDecimal(cpu) else { return nil }
        if isChild { return DSType.text(value, .unit, .ink3, in: palette) }
        if row.isHot {
            return DSType.text(value, .tableNumber, .ink1, in: palette).fontWeight(.medium)
        }
        return DSType.text(value, .tableNumber, .ink2, in: palette)
    }

    private var memoryText: Text? {
        guard let bytes = row.memoryBytes, let memory = DSFormat.memory(bytes) else { return nil }
        let number = isChild
            ? DSType.text(memory.number, .tableNumber, .ink2, in: palette)
            : DSType.text(memory.number, .tableValue, .ink1, in: palette)
        return number + DSType.text(" " + memory.unit, .unit, .ink2, in: palette)
    }

    var body: some View {
        // Cells are ZStacks, not Groups: an empty Group has no frame, and an absent reading
        // must leave its column empty, not hand the width to the name.
        HStack(alignment: .center, spacing: 0) {
            DSType.text(rankText, .tableRank, .ink3, in: palette)
                .dsSingleLine()
                .frame(width: DSProcessColumns.rank, alignment: .leading)
            ZStack {
                if isChild {
                    DSTreeGuide(isLast: row.isLastChild)
                        .stroke(palette.ink3.color(opacity: 0.7), lineWidth: 1)
                        .frame(width: DSProcessColumns.disclosure, height: DSProcessRow.height(row.kind))
                } else if row.kind == .app, row.isExpandable {
                    DSChevronMark(direction: row.isExpanded ? .down : .right)
                }
            }
            .frame(width: DSProcessColumns.disclosure, alignment: .leading)
            nameText
                .lineLimit(1)
                .truncationMode(.tail)
                .padding(.trailing, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
            ZStack {
                if let count = row.processCount {
                    DSType.text("\(count)", .tableNumber, .ink2, in: palette).dsSingleLine()
                }
            }
            .frame(width: DSProcessColumns.processes, alignment: .trailing)
            ZStack {
                if let cpuText { cpuText.dsSingleLine() }
            }
            .frame(width: DSProcessColumns.cpu, alignment: .trailing)
            ZStack {
                if let memoryText { memoryText.dsSingleLine() }
            }
            .frame(width: DSProcessColumns.memory, alignment: .trailing)
            ZStack {
                if row.barFraction != nil {
                    DSRowBar(fraction: row.barFraction, ink: row.kind == .app ? .accent : .ink3)
                }
            }
            .padding(.leading, DSProcessColumns.barInset)
            .frame(width: DSProcessColumns.bar, alignment: .leading)
        }
        .frame(height: DSProcessRow.height(row.kind))
        .background {
            if hovered || (row.kind == .app && row.isExpanded) {
                RoundedRectangle(cornerRadius: 4)
                    .fill(palette.color(.hover))
                    .padding(.horizontal, -DSProcessColumns.hoverBleed)
            }
        }
        .contentShape(Rectangle())
        .transaction { $0.animation = nil }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: row.spoken))
        .accessibilityAddTraits(row.isExpandable ? .isButton : [])
    }
}

/// The table assembled: header, rows, the "Other apps" bucket after a rule and the footnote.
/// It holds no state. The page keeps a `DSProcessListState`, builds the content with
/// `DSProcessList.content` and applies what the callbacks report:
/// - `onSort`: a header was clicked (`state.clickHeader`).
/// - `onToggle`: a row with something to disclose was clicked (`state.toggle`).
/// - `onRowHover`: the pointer entered (true) or left (false) the row with that id.
/// - `onTableHover`: the pointer entered or left the table (`state.freeze` / `state.release`).
/// With no rows nothing is drawn.
struct DSProcessTable: View {
    let content: DSProcessTableContent
    let sort: DSProcessSort
    var hoveredID: String? = nil
    var onSort: (DSProcessSortKey) -> Void = { _ in }
    var onToggle: (String) -> Void = { _ in }
    var onRowHover: (String, Bool) -> Void = { _, _ in }
    var onTableHover: (Bool) -> Void = { _ in }

    private func rowView(_ row: DSProcessRow) -> some View {
        DSProcessRowView(row: row, hovered: hoveredID == row.id)
            .equatable()
            .onTapGesture {
                if let id = row.toggleID { onToggle(id) }
            }
            .onHover { inside in onRowHover(row.id, inside) }
    }

    var body: some View {
        if !content.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                DSProcessHeaderRow(sort: sort, onSort: onSort)
                ForEach(content.rows) { row in
                    rowView(row)
                }
                if let other = content.other {
                    DSRule().padding(.top, 3)
                    rowView(other)
                }
                if let footnote = content.footnote {
                    DSCaption(text: footnote).padding(.top, 5)
                }
            }
            .onHover { inside in onTableHover(inside) }
        }
    }
}
