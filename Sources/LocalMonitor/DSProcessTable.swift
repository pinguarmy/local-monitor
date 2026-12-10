import AppKit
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
    /// A row beyond the scale (`overflows`) stops `breakGap` short of the end, where a diagonal
    /// tick says it goes on: it never reads as long as a row that just fills the scale.
    static func barFill(fraction: Double?, overflows: Bool = false) -> CGFloat {
        if overflows { return barWidth - breakGap }
        guard let fraction, fraction.isFinite, fraction > 0 else { return 0 }
        return min(barWidth, max(1.5, DSGrid.snap(CGFloat(min(1, fraction)) * barWidth)))
    }

    /// The cut at the end of an overflowing bar, with its 1 pt diagonal tick.
    static let breakGap: CGFloat = 4

    /// The tick of an overflowing bar whose track is `bar`: a 1 pt diagonal across the cut,
    /// a little taller than the bar.
    static func breakTick(bar: CGRect) -> Path {
        var path = Path()
        let x = bar.maxX - breakGap
        path.move(to: CGPoint(x: x + 0.5, y: bar.maxY + 1.5))
        path.addLine(to: CGPoint(x: x + breakGap - 0.5, y: bar.minY - 1.5))
        return path
    }
}

/// The "+" that stands for the "Other apps" bucket, drawn as two 1 pt strokes on the pixel
/// grid instead of a glyph: the "+" of a small monospaced font is thin, sits under the middle
/// of the digits beside it and lands between pixels. The table's bucket row shows it in the
/// rank column ("−" while the bucket is open) and the attribution bar under the bucket's
/// segment, so the two read as the same mark.
enum DSBucketMark {
    /// Arm length of the mark in the table row, and its centre in the rank column (where a
    /// rank's first digit is).
    static let rowSize: CGFloat = 7
    static let rowCenterX: CGFloat = 4
    /// The mark under the attribution bar: the size of a digit of the keys beside it.
    static let keySize: CGFloat = 5

    /// The strokes of a mark `size` across centred on `center` (snapped to the half-point
    /// grid, so a 1 pt stroke covers whole pixels); `open` leaves the horizontal stroke alone (−).
    static func path(center: CGPoint, size: CGFloat, open: Bool = false) -> Path {
        let x = DSGrid.snap(center.x)
        let y = DSGrid.snap(center.y)
        let half = size / 2
        var path = Path()
        path.move(to: CGPoint(x: x - half, y: y))
        path.addLine(to: CGPoint(x: x + half, y: y))
        if !open {
            path.move(to: CGPoint(x: x, y: y - half))
            path.addLine(to: CGPoint(x: x, y: y + half))
        }
        return path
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

    /// Tracking puts space after a label's last glyph: a right-aligned label moves right by it,
    /// so its last glyph ends at the column edge where the values below end.
    static var trailingTracking: CGFloat { DSTextRole.tileLabel.style.tracking }

    static let chevronGap: CGFloat = 4
    static let chevronWidth: CGFloat = 9
    /// Space kept between a sorted label and the end of the label before it ("PROC").
    static let labelClearance: CGFloat = 6

    /// How far the label + chevron group of a sorted column moves right past the column's
    /// edge: none while the group fits the column with `labelClearance` before it (Memory,
    /// and CPU % where its label is narrow), else just enough. The group stays together (4 pt
    /// from label to chevron) and the chevron keeps well clear of the next label.
    static func overhang(labelWidth: CGFloat, column: CGFloat) -> CGFloat {
        guard labelWidth.isFinite else { return 0 }
        return max(0, labelWidth + chevronGap + chevronWidth - (column - labelClearance))
    }

    /// What VoiceOver adds to a sortable column's name.
    static func spokenState(_ key: DSProcessSortKey, sort: DSProcessSort) -> String {
        guard sort.key == key else { return DSStrings.notSorted }
        return sort.ascending ? DSStrings.sortedAscending : DSStrings.sortedDescending
    }

    /// Label and chevron are right-aligned together to the column's trailing edge, so the
    /// chevron sits next to the label it belongs to; where the group is wider than the column
    /// allows ("CPU %" in its tracked capitals), it moves right only by the difference
    /// (`overhang`). `chevronHangs` (off everywhere) keeps the older form, the whole chevron
    /// hung past the column's edge, which sat as close to the next label as to its own.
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
            .offset(x: sort.key != key ? Self.trailingTracking
                    : chevronHangs ? Self.chevronGap + Self.chevronWidth
                    : Self.overhang(labelWidth: DSTextRole.tileLabel.style.width(of: text), column: width))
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
            label(DSStrings.columnProcesses).offset(x: Self.trailingTracking)
                .frame(width: DSProcessColumns.processes, alignment: .trailing)
            sortable(DSStrings.columnCPU, .cpu, width: DSProcessColumns.cpu)
            sortable(DSStrings.columnMemory, .memory, width: DSProcessColumns.memory)
            Color.clear.frame(width: DSProcessColumns.bar, height: 1)
        }
        .frame(height: 18)
        .overlay(alignment: .bottom) { DSRule() }
        .padding(.bottom, 2)
        .transaction { $0.animation = nil }
    }
}

/// Where a row's fixed columns are, from its trailing edge (the name takes what is left).
enum DSProcessRowLayout {
    /// Leading edge of the name: after the rank and disclosure columns.
    static let nameLeading: CGFloat = DSProcessColumns.rank + DSProcessColumns.disclosure
    /// Width of the columns after the name: processes, CPU, memory and the bar.
    static let trailingColumns: CGFloat = DSProcessColumns.processes + DSProcessColumns.cpu + DSProcessColumns.memory
        + DSProcessColumns.bar
    /// Space between the end of a truncated name and the process count.
    static let nameGap: CGFloat = 6

    /// Right edges of the process, CPU and memory fields and the bar's leading edge, for a row
    /// `width` wide.
    static func processRight(width: CGFloat) -> CGFloat {
        width - DSProcessColumns.bar - DSProcessColumns.memory - DSProcessColumns.cpu
    }
    static func cpuRight(width: CGFloat) -> CGFloat { width - DSProcessColumns.bar - DSProcessColumns.memory }
    static func memoryRight(width: CGFloat) -> CGFloat { width - DSProcessColumns.bar }
    static func barLeading(width: CGFloat) -> CGFloat { width - DSProcessColumns.bar + DSProcessColumns.barInset }

    /// The disclosure chevron's box: 6 × 9 pointing right, 9 × 6 pointing down, centred on the row.
    static func chevronRect(expanded: Bool, midY: CGFloat) -> CGRect {
        expanded ? CGRect(x: nameLeading - DSProcessColumns.disclosure, y: midY - 3, width: 9, height: 6)
                 : CGRect(x: nameLeading - DSProcessColumns.disclosure, y: midY - 4.5, width: 6, height: 9)
    }
}

/// One row of the table: an app (20 pt), a process group with tree guides (17 pt) or the
/// "Other apps" bucket (22 pt). `hovered` draws the hover fill; an expanded app keeps it.
///
/// The name is the row's only text view; the fixed-width columns (rank, disclosure, process
/// count, CPU, memory, bar) are drawn by one Canvas, since a row whose numbers change on
/// every sample is laid out again on every sample.
struct DSProcessRowView: View, Equatable {
    let row: DSProcessRow
    var hovered = false
    @DSTheme() private var palette

    private var isChild: Bool { row.kind == .group || row.kind == .groupMore }
    /// A hovered or expanded app row sits on the hover wash.
    private var isRaised: Bool { hovered || (row.kind == .app && row.isExpanded) }
    /// The row's palette: on the wash, ink3 runs are drawn in ink2 (`DSPalette.raised`).
    private var colors: DSPalette { isRaised ? palette.raised : palette }

    /// The rank of an app row; the bucket row has a drawn mark instead (`DSBucketMark`).
    private var rankText: String {
        switch row.kind {
        case .app: return row.rank.map { DSFormat.rank($0) } ?? ""
        case .other, .group, .groupMore: return ""
        }
    }

    /// Names are primary text: an app's and a process group's name are ink1, whatever the
    /// row's size; what qualifies them (a group's " × 12", "4 more", the bucket's label and
    /// count) is quieter.
    private var nameText: Text {
        switch row.kind {
        case .app:
            let name = DSType.text(row.name, .name, .ink1, in: colors)
            // An expanded app's power ("≈ 1.8 W"), quieter than its name.
            return row.detail.map { name + DSType.text("  " + $0, .nameSmall, .ink3, in: colors) } ?? name
        case .group:
            if let suffix = row.countSuffix, row.name.hasSuffix(suffix), row.name.count > suffix.count {
                return DSType.text(String(row.name.dropLast(suffix.count)), .nameSmall, .ink1, in: colors)
                    + DSType.text(suffix, .nameSmall, .ink3, in: colors)
            }
            return DSType.text(row.name, .nameSmall, .ink1, in: colors)
        case .groupMore:
            return DSType.text(row.name, .nameSmall, .ink2, in: colors)
        case .other:
            var text = DSType.text(row.name, .name, .ink2, in: colors)
            if let detail = row.detail {
                text = text + DSType.text(" " + detail, .nameSmall, .ink3, in: colors)
            }
            return text
        }
    }

    private static func cpuText(_ row: DSProcessRow, child: Bool, colors: DSPalette) -> Text? {
        guard let cpu = row.cpuPercent, let value = DSFormat.oneDecimal(cpu) else { return nil }
        if child { return DSType.text(value, .unit, colors.color(.ink3)) }
        if row.isHot {
            return DSType.text(value, .tableNumber, colors.color(.ink1)).fontWeight(.medium)
        }
        return DSType.text(value, .tableNumber, colors.color(.ink2))
    }

    private static func memoryText(_ row: DSProcessRow, child: Bool, colors: DSPalette) -> Text? {
        guard let bytes = row.memoryBytes, let memory = DSFormat.memory(bytes) else { return nil }
        let number = child
            ? DSType.text(memory.number, .tableNumber, colors.color(.ink2))
            : DSType.text(memory.number, .tableValue, colors.color(.ink1))
        return number + DSType.text(" " + memory.unit, .unit, colors.color(.ink2))
    }

    private static func drawColumns(_ context: inout GraphicsContext, size: CGSize, row: DSProcessRow, rank: String,
                                    colors: DSPalette) {
        typealias L = DSProcessRowLayout
        let midY = size.height / 2
        let child = row.kind == .group || row.kind == .groupMore
        // One baseline for the row: the name's (a Text centred in the row), so the rank,
        // counts and values of other sizes line up with it instead of each being centred.
        let reference = context.resolve(DSType.text("0", child ? .nameSmall : .name, colors.color(.ink1)))
        let referenceSize = reference.measure(in: CGSize(width: 1_000, height: 1_000))
        let baseline = (size.height - referenceSize.height) / 2 + reference.firstBaseline(in: referenceSize)
        if !rank.isEmpty {
            context.dsDraw(DSType.text(rank, .tableRank, colors.color(.ink3)), x: 0, baseline: baseline)
        } else if row.kind == .other {
            context.stroke(DSBucketMark.path(center: CGPoint(x: DSBucketMark.rowCenterX, y: DSGrid.snap(midY)),
                                             size: DSBucketMark.rowSize, open: row.isExpanded),
                           with: .color(colors.color(.ink3)), style: StrokeStyle(lineWidth: 1, lineCap: .butt))
        }
        if child {
            let guide = DSTreeGuide(isLast: row.isLastChild)
                .path(in: CGRect(x: DSProcessColumns.rank, y: 0, width: DSProcessColumns.disclosure, height: size.height))
            context.stroke(guide, with: .color(colors.ink3.color(opacity: 0.7)), lineWidth: 1)
        } else if row.kind == .app, row.isExpandable {
            let rect = L.chevronRect(expanded: row.isExpanded, midY: midY)
            context.stroke(DSChevron(direction: row.isExpanded ? .down : .right).path(in: rect),
                           with: .color(colors.color(.ink3)),
                           style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        }
        if let count = row.processCount {
            context.dsDraw(DSType.text("\(count)", .tableNumber, colors.color(.ink2)),
                           x: L.processRight(width: size.width), baseline: baseline, anchor: .trailing)
        }
        if let cpu = cpuText(row, child: child, colors: colors) {
            context.dsDraw(cpu, x: L.cpuRight(width: size.width), baseline: baseline, anchor: .trailing)
        }
        if let memory = memoryText(row, child: child, colors: colors) {
            context.dsDraw(memory, x: L.memoryRight(width: size.width), baseline: baseline, anchor: .trailing)
        }
        if let fraction = row.barFraction {
            let bar = CGRect(x: L.barLeading(width: size.width), y: midY - DSProcessColumns.barHeight / 2,
                             width: DSProcessColumns.barWidth, height: DSProcessColumns.barHeight)
            let fill = DSProcessColumns.barFill(fraction: fraction, overflows: row.barOverflows)
            if row.barOverflows {
                // Off the scale: the bar is cut before the end and a tick crosses the cut.
                context.fill(Path(roundedRect: CGRect(x: bar.minX, y: bar.minY, width: fill, height: bar.height), cornerRadius: 1),
                             with: .color(colors.color(.ink3)))
                context.stroke(DSProcessColumns.breakTick(bar: bar), with: .color(colors.color(.ink2)),
                               style: StrokeStyle(lineWidth: 1, lineCap: .butt))
                return
            }
            context.fill(Path(roundedRect: bar, cornerRadius: 1), with: .color(colors.track.color))
            if fill > 0 {
                context.fill(Path(roundedRect: CGRect(x: bar.minX, y: bar.minY, width: fill, height: bar.height), cornerRadius: 1),
                             with: .color(colors.color(row.kind == .app ? .accent : .ink3)))
            }
        }
    }

    var body: some View {
        let colors = self.colors
        let content = row
        let rank = rankText
        nameText
            .lineLimit(1)
            .truncationMode(.tail)
            .padding(.leading, DSProcessRowLayout.nameLeading)
            .padding(.trailing, DSProcessRowLayout.nameGap + DSProcessRowLayout.trailingColumns)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: DSProcessRow.height(row.kind))
            .overlay {
                Canvas { context, size in
                    Self.drawColumns(&context, size: size, row: content, rank: rank, colors: colors)
                }
            }
            .background {
                if isRaised {
                    // ink1 laid over the material, so the wash shows on any vibrancy.
                    RoundedRectangle(cornerRadius: 4)
                        .fill(palette.ink1.color(opacity: palette.hoverOpacity))
                        .padding(.horizontal, -DSProcessColumns.hoverBleed)
                }
            }
            // The whole row answers the pointer, gaps between its columns included (a page may
            // attach its own tap and hover to a row).
            .contentShape(Rectangle())
            .transaction { $0.animation = nil }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: row.spoken))
            .accessibilityAddTraits(row.isExpandable ? .isButton : [])
    }
}

/// Which row a point of the table's row block is over. The rows are stacked without gaps;
/// the "Other apps" row follows a 1 pt rule with 3 pt above it.
enum DSProcessTableLayout {
    static let otherGap: CGFloat = 4

    static func row(at y: CGFloat, rows: [DSProcessRow], other: DSProcessRow?) -> DSProcessRow? {
        guard y.isFinite, y >= 0 else { return nil }
        var top: CGFloat = 0
        for row in rows {
            let height = DSProcessRow.height(row.kind)
            if y < top + height { return row }
            top += height
        }
        guard let other else { return nil }
        top += otherGap
        return y >= top && y < top + DSProcessRow.height(.other) ? other : nil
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
            .accessibilityAction {
                if let id = row.toggleID { onToggle(id) }
            }
    }

    /// Hover and clicks are handled once for the block of rows, from the pointer's position
    /// (`DSProcessTableLayout.row(at:)`), instead of by a gesture and a hover handler on
    /// every row.
    private func pointerMoved(to y: CGFloat?) {
        let id = y.flatMap { DSProcessTableLayout.row(at: $0, rows: content.rows, other: content.other)?.id }
        guard id != hoveredID else { return }
        if let old = hoveredID { onRowHover(old, false) }
        if let id { onRowHover(id, true) }
    }

    var body: some View {
        if !content.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                DSProcessHeaderRow(sort: sort, onSort: onSort)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(content.rows) { row in
                        rowView(row)
                    }
                    if let other = content.other {
                        DSRule().padding(.top, DSProcessTableLayout.otherGap - 1)
                        rowView(other)
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover(coordinateSpace: CoordinateSpace.local) { phase in
                    switch phase {
                    case .active(let point): pointerMoved(to: point.y)
                    case .ended: pointerMoved(to: nil)
                    }
                }
                .onTapGesture(coordinateSpace: CoordinateSpace.local) { point in
                    if let row = DSProcessTableLayout.row(at: point.y, rows: content.rows, other: content.other),
                       let id = row.toggleID {
                        onToggle(id)
                    }
                }
                if let footnote = content.footnote {
                    DSCaption(text: footnote).padding(.top, 5)
                }
            }
            .onHover { inside in onTableHover(inside) }
        }
    }
}
