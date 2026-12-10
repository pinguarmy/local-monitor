import SwiftUI

// The treemap view of "By app": the same footprints as the table, drawn as areas. The layout
// is the squarified treemap of Bruls, Huizing and van Wijk, as a pure function.

/// One rectangle of a treemap layout.
struct DSTreemapCell: Equatable {
    /// Index of the value in the input array.
    let index: Int
    let rect: CGRect
    let value: Double
}

enum DSTreemapLayout {
    /// Lays `values` out in `rect` with areas proportional to the values, keeping the
    /// rectangles as close to squares as the greedy row-by-row method allows.
    ///
    /// Cells come back largest first; equal values keep their input order, so the result is
    /// the same for the same input. Values that are not finite or not positive are dropped
    /// (they have no area to show). The cells tile `rect` exactly: the last cell of a row and
    /// the last row take what is left, so rounding never leaves a sliver or an overlap.
    static func squarify(values: [Double], in bounds: CGRect) -> [DSTreemapCell] {
        // A rectangle given with a negative size is the same area with its origin moved.
        let rect = bounds.standardized
        guard rect.width > 0, rect.height > 0, rect.width.isFinite, rect.height.isFinite,
              rect.minX.isFinite, rect.minY.isFinite else { return [] }
        let items = values.enumerated()
            .filter { $0.element.isFinite && $0.element > 0 }
            .sorted { $0.element != $1.element ? $0.element > $1.element : $0.offset < $1.offset }
        let total = items.reduce(0.0) { $0 + $1.element }
        guard total > 0, total.isFinite else { return [] }
        let scale = Double(rect.width) * Double(rect.height) / total
        let areas = items.map { $0.element * scale }

        // Worst aspect ratio of a row with the given sum, smallest and largest area, laid
        // along a side of length `side`.
        func worst(sum: Double, smallest: Double, largest: Double, side: Double) -> Double {
            let sum2 = sum * sum
            let side2 = side * side
            return max(side2 * largest / sum2, sum2 / (side2 * smallest))
        }

        var cells: [DSTreemapCell] = []
        cells.reserveCapacity(items.count)
        var free = rect
        var next = 0
        while next < items.count {
            let side = Double(min(free.width, free.height))
            let first = next
            var sum = areas[next]
            var smallest = areas[next]
            var largest = areas[next]
            next += 1
            // Add the next cell to the row while that does not worsen the row's worst cell.
            while next < items.count, side > 0 {
                let area = areas[next]
                let current = worst(sum: sum, smallest: smallest, largest: largest, side: side)
                let grown = worst(sum: sum + area, smallest: min(smallest, area), largest: max(largest, area), side: side)
                guard grown <= current else { break }
                sum += area
                smallest = min(smallest, area)
                largest = max(largest, area)
                next += 1
            }
            let isLastRow = next == items.count
            if free.width >= free.height {
                // The row is a column at the leading edge; cells stack downwards.
                let thickness = isLastRow ? free.width : min(free.width, CGFloat(sum) / free.height)
                var y = free.minY
                for index in first..<next {
                    let height = index == next - 1 ? free.maxY - y : (thickness > 0 ? CGFloat(areas[index]) / thickness : 0)
                    cells.append(DSTreemapCell(index: items[index].offset,
                                               rect: CGRect(x: free.minX, y: y, width: thickness, height: max(0, height)),
                                               value: items[index].element))
                    y += height
                }
                free = CGRect(x: free.minX + thickness, y: free.minY, width: max(0, free.width - thickness), height: free.height)
            } else {
                // The row runs along the top edge; cells go from left to right.
                let thickness = isLastRow ? free.height : min(free.height, CGFloat(sum) / free.width)
                var x = free.minX
                for index in first..<next {
                    let width = index == next - 1 ? free.maxX - x : (thickness > 0 ? CGFloat(areas[index]) / thickness : 0)
                    cells.append(DSTreemapCell(index: items[index].offset,
                                               rect: CGRect(x: x, y: free.minY, width: max(0, width), height: thickness),
                                               value: items[index].element))
                    x += width
                }
                free = CGRect(x: free.minX, y: free.minY + thickness, width: free.width, height: max(0, free.height - thickness))
            }
        }
        return cells
    }

    /// The rectangle a cell is painted in: half a point in from each edge, which leaves 1 pt
    /// between neighbours, with its edges on the half-point grid.
    static func paintRect(_ rect: CGRect) -> CGRect {
        let minX = DSGrid.snap(rect.minX) + 0.5
        let minY = DSGrid.snap(rect.minY) + 0.5
        let maxX = DSGrid.snap(rect.maxX) - 0.5
        let maxY = DSGrid.snap(rect.maxY) - 0.5
        return CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY))
    }

    /// The cell under a point, for hover and click.
    static func cell(at point: CGPoint, in cells: [DSTreemapCell]) -> DSTreemapCell? {
        cells.first { $0.rect.contains(point) }
    }
}

/// Which labels a cell shows.
struct DSTreemapLabelPlan: Equatable {
    enum Name: Equatable {
        case full, firstWord, none
    }

    let name: Name
    /// The size under the name ("1.02 GB").
    let showsSize: Bool
    /// The share of the whole at the bottom ("26.4%").
    let showsShare: Bool

    static let nothing = DSTreemapLabelPlan(name: .none, showsSize: false, showsShare: false)
}

enum DSTreemapLabels {
    /// Inset of the labels from the cell's edges.
    static let padding: CGFloat = 6
    static let nameBaseline: CGFloat = 15
    static let sizeBaseline: CGFloat = 28
    /// A cell lower than this shows no name; lower than `sizeMinHeight`, no size.
    static let nameMinHeight: CGFloat = 20
    static let sizeMinHeight: CGFloat = 34
    static let shareMinHeight: CGFloat = 58
    static let shareMinWidth: CGFloat = 60

    /// Labels are drawn only where they fit whole: a clipped name in a small cell is noise.
    /// The name falls back to its first word, then to nothing; the size needs the name above
    /// it and the share needs both, plus a cell large enough to keep them apart.
    /// Widths are the measured text widths; `firstWordWidth` is nil for a one-word name.
    static func plan(cell: CGSize, nameWidth: CGFloat, firstWordWidth: CGFloat?, sizeWidth: CGFloat,
                     shareWidth: CGFloat) -> DSTreemapLabelPlan {
        let room = cell.width - 2 * padding
        guard room > 0, cell.height >= nameMinHeight else { return .nothing }
        let name: DSTreemapLabelPlan.Name
        if nameWidth <= room {
            name = .full
        } else if let firstWordWidth, firstWordWidth <= room {
            name = .firstWord
        } else {
            return .nothing
        }
        let showsSize = cell.height >= sizeMinHeight && sizeWidth <= room
        let showsShare = showsSize && cell.height >= shareMinHeight && cell.width >= shareMinWidth && shareWidth <= room
        return DSTreemapLabelPlan(name: name, showsSize: showsSize, showsShare: showsShare)
    }

    /// The first word of a name, when the name has more than one.
    static func firstWord(of name: String) -> String? {
        let words = name.split(separator: " ", omittingEmptySubsequences: true)
        guard words.count > 1, let first = words.first else { return nil }
        return String(first)
    }
}

enum DSTreemapStyle {
    /// Apps are tinted with the accent in four steps by rank (1, 2–3, 4–6, the rest), so the
    /// big holders stand out without a second hue.
    static func bucket(rank: Int) -> Int {
        if rank <= 0 { return 0 }
        if rank < 3 { return 1 }
        if rank < 6 { return 2 }
        return 3
    }

    /// Opacity of the accent tint of a bucket. Tints, never the saturated accent: the labels
    /// on them are text and must keep their contrast.
    static func tintOpacity(bucket: Int, dark: Bool) -> Double {
        let steps: [Double] = dark ? [0.38, 0.30, 0.22, 0.15] : [0.30, 0.23, 0.17, 0.12]
        return steps[min(steps.count - 1, max(0, bucket))]
    }

    /// Opacity of the ink3 tint of the "other apps" cell.
    static func otherOpacity(dark: Bool) -> Double {
        dark ? 0.22 : 0.16
    }

    /// What a cell is painted with: a translucent tint, so the map sits on whatever surface the
    /// panel has without painting a background of its own.
    static func cellPaint(rank: Int?, palette: DSPalette) -> Color {
        if let rank {
            return palette.accent.color(opacity: tintOpacity(bucket: bucket(rank: rank), dark: palette.isDark))
        }
        return palette.ink3.color(opacity: otherOpacity(dark: palette.isDark))
    }

    /// The colour a cell ends up with on the panel surface; the label contrast is checked on it.
    static func cellColor(rank: Int?, palette: DSPalette) -> DSRGB {
        if let rank {
            return palette.accent.mixed(over: palette.surface,
                                        opacity: tintOpacity(bucket: bucket(rank: rank), dark: palette.isDark))
        }
        return palette.ink3.mixed(over: palette.surface, opacity: otherOpacity(dark: palette.isDark))
    }
}

/// One area of the treemap.
struct DSTreemapItem: Equatable, Identifiable {
    let id: String
    let name: String
    /// Footprint in bytes.
    let bytes: Double
    /// The "other apps" bucket: tinted in ink3 instead of the accent.
    var isOther = false
}

/// The treemap "By app": one cell per app with an area proportional to its footprint, accent
/// tints by rank, the other apps in an ink3 tint, 1 pt gaps and 2 pt corners. A cell shows its
/// name, size and share only where they fit. The whole map is the sum of the items it is given
/// (not RAM: footprints include compressed and swapped pages). `hoveredID` outlines a cell.
/// With nothing to show nothing is drawn.
struct DSTreemap: View, Equatable {
    let items: [DSTreemapItem]
    var size = CGSize(width: DSGrid.column, height: 300)
    var hoveredID: String? = nil
    @DSTheme() private var palette

    /// Cells for the items in a map of `size`, in drawing order (largest first).
    static func cells(_ items: [DSTreemapItem], size: CGSize) -> [DSTreemapCell] {
        DSTreemapLayout.squarify(values: items.map { $0.bytes }, in: CGRect(origin: .zero, size: size))
    }

    /// The id of the item under a point of a map of `size`.
    static func id(at point: CGPoint, items: [DSTreemapItem], size: CGSize) -> String? {
        DSTreemapLayout.cell(at: point, in: cells(items, size: size)).map { items[$0.index].id }
    }

    /// "37.2%"; one decimal, since many cells are below one percent apart.
    static func share(_ value: Double, of total: Double) -> String? {
        guard total > 0, let text = DSFormat.oneDecimal(value / total * 100) else { return nil }
        return text + "%"
    }

    /// The five largest areas as a sentence.
    static func spoken(_ items: [DSTreemapItem]) -> String {
        let valid = items.filter { $0.bytes.isFinite && $0.bytes > 0 }
        let total = valid.reduce(0.0) { $0 + $1.bytes }
        return valid.enumerated()
            .sorted { $0.element.bytes != $1.element.bytes ? $0.element.bytes > $1.element.bytes : $0.offset < $1.offset }
            .prefix(5)
            .compactMap { entry -> String? in
                guard let size = DSFormat.memory(entry.element.bytes),
                      let percent = DSFormat.percent(entry.element.bytes / total * 100) else { return nil }
                return DSStrings.sized(entry.element.name, size: size.spaced, percent: String(percent.dropLast()))
            }
            .joined(separator: DSStrings.listSeparator)
    }

    var body: some View {
        let cells = Self.cells(items, size: size)
        if !cells.isEmpty {
            let colors = palette
            let entries = items
            let hovered = hoveredID
            Canvas { context, _ in
                let total = cells.reduce(0.0) { $0 + $1.value }
                var rank = 0
                var outline: Path?
                for cell in cells {
                    let item = entries[cell.index]
                    let rect = DSTreemapLayout.paintRect(cell.rect)
                    let cellRank: Int? = item.isOther ? nil : rank
                    if !item.isOther { rank += 1 }
                    guard rect.width > 0, rect.height > 0 else { continue }
                    let shape = Path.dsRounded(rect, radius: 2)
                    context.fill(shape, with: .color(DSTreemapStyle.cellPaint(rank: cellRank, palette: colors)))
                    if item.id == hovered { outline = Path.dsRounded(rect.insetBy(dx: 0.75, dy: 0.75), radius: 1.5) }
                    Self.drawLabels(&context, item: item, rect: rect, total: total, value: cell.value, colors: colors)
                }
                if let outline {
                    context.stroke(outline, with: .color(colors.color(.ink1)), lineWidth: 1.5)
                }
            }
            .frame(width: size.width, height: size.height)
            .dsInstrument(label: DSStrings.attributionLabel, value: Self.spoken(items))
        }
    }

    private static func drawLabels(_ context: inout GraphicsContext, item: DSTreemapItem, rect: CGRect,
                                   total: Double, value: Double, colors: DSPalette) {
        typealias L = DSTreemapLabels
        guard rect.height >= L.nameMinHeight, rect.width > 2 * L.padding + 8 else { return }
        let ink = colors.color(.ink1)
        let name = DSType.text(item.name, .cellName, ink)
        let firstWord = L.firstWord(of: item.name).map { DSType.text($0, .cellName, ink) }
        let size = DSFormat.memory(value).map { DSType.text($0.spaced, .unit, ink) }
        let share = Self.share(value, of: total).map { DSType.text($0, .unit, ink) }
        let plan = L.plan(cell: rect.size,
                          nameWidth: context.dsMeasure(name).width,
                          firstWordWidth: firstWord.map { context.dsMeasure($0).width },
                          sizeWidth: size.map { context.dsMeasure($0).width } ?? .infinity,
                          shareWidth: share.map { context.dsMeasure($0).width } ?? .infinity)
        let x = rect.minX + L.padding
        switch plan.name {
        case .full: context.dsDraw(name, x: x, baseline: rect.minY + L.nameBaseline)
        case .firstWord: if let firstWord { context.dsDraw(firstWord, x: x, baseline: rect.minY + L.nameBaseline) }
        case .none: return
        }
        if plan.showsSize, let size {
            context.dsDraw(size, x: x, baseline: rect.minY + L.sizeBaseline)
        }
        if plan.showsShare, let share {
            context.dsDraw(share, x: x, baseline: rect.maxY - L.padding)
        }
    }
}

/// The treemap with pointer handling. It holds no state (like the table): the page keeps the
/// hovered id and passes it back in.
/// - `onHover`: the pointer moved onto the cell with that id, or off the cells (nil). It is
///   called only when the id changes, not for every pointer move.
/// - `onSelect`: a cell was clicked (the page then switches to the list with that app expanded).
struct DSTreemapPanel: View {
    let items: [DSTreemapItem]
    var size = CGSize(width: DSGrid.column, height: 300)
    var hoveredID: String? = nil
    var onHover: (String?) -> Void = { _ in }
    var onSelect: (String) -> Void = { _ in }

    var body: some View {
        DSTreemap(items: items, size: size, hoveredID: hoveredID)
            .equatable()
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: CoordinateSpace.local) { phase in
                switch phase {
                case .active(let point):
                    let id = DSTreemap.id(at: point, items: items, size: size)
                    if id != hoveredID { onHover(id) }
                case .ended:
                    if hoveredID != nil { onHover(nil) }
                }
            }
            .onTapGesture(coordinateSpace: CoordinateSpace.local) { point in
                if let id = DSTreemap.id(at: point, items: items, size: size) { onSelect(id) }
            }
    }
}
