import SwiftUI

// The treemap view of "By app": the same footprints as the table, drawn as areas. The layout
// is the squarified treemap of Bruls, Huizing and van Wijk, as a pure function.

/// One rectangle of a treemap layout.
struct DSTreemapCell: Equatable {
    /// Index of the value in the input array.
    let index: Int
    let rect: CGRect
    let value: Double
    /// The "other apps" strip along the map's bottom (`DSTreemap.cells`), not an area.
    var isStrip = false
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
        squarify(values: values, in: bounds, last: [])
    }

    /// The same, with the values at the indices in `last` laid out after all the others (in
    /// input order), whatever their size: the remainder bucket goes to the tail of the map,
    /// bottom-right, as it is last in the attribution bar and the table. The last cell laid
    /// out always reaches the map's bottom-right corner.
    static func squarify(values: [Double], in bounds: CGRect, last: Set<Int>) -> [DSTreemapCell] {
        // A rectangle given with a negative size is the same area with its origin moved.
        let rect = bounds.standardized
        guard rect.width > 0, rect.height > 0, rect.width.isFinite, rect.height.isFinite,
              rect.minX.isFinite, rect.minY.isFinite else { return [] }
        let valid = values.enumerated().filter { $0.element.isFinite && $0.element > 0 }
        let items = valid.filter { !last.contains($0.offset) }
            .sorted { $0.element != $1.element ? $0.element > $1.element : $0.offset < $1.offset }
            + valid.filter { last.contains($0.offset) }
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
        /// The whole name.
        case full
        /// The longest prefix that fits, with "…" (at least four characters).
        case truncated
        /// No name fits: the app's rank key ("6", "+") alone, as in the attribution bar.
        case key
        case none

        /// The older name of `.truncated` (the fallback used to be the first word).
        static var firstWord: Name { .truncated }
    }

    let name: Name
    /// The size under the name ("1.02 GB").
    let showsSize: Bool
    /// The share of the whole at the bottom ("26.4%").
    let showsShare: Bool

    static let nothing = DSTreemapLabelPlan(name: .none, showsSize: false, showsShare: false)
    static let keyOnly = DSTreemapLabelPlan(name: .key, showsSize: false, showsShare: false)
}

enum DSTreemapLabels {
    /// Inset of the labels from the cell's edges.
    static let padding: CGFloat = 6
    static let nameBaseline: CGFloat = 15
    static let sizeBaseline: CGFloat = 28
    /// Baseline of the rank key in a cell too small for a name.
    static let keyBaseline: CGFloat = 13
    /// A cell lower than this shows no name; lower than `sizeMinHeight`, no size.
    static let nameMinHeight: CGFloat = 20
    static let sizeMinHeight: CGFloat = 34
    static let shareMinHeight: CGFloat = 58
    static let shareMinWidth: CGFloat = 60
    /// Smallest cell that still shows its rank key; anything smaller stays blank.
    static let keyMinWidth: CGFloat = 12
    static let keyMinHeight: CGFloat = 14
    /// A truncated name keeps at least this many characters, or the cell shows its rank key
    /// instead ("Phot…" says less than "5").
    static let truncationMinCharacters = 6

    /// Labels are drawn only where they fit whole: a clipped name in a small cell is noise.
    /// The name falls back to a truncated name ("Visual Stu…"), then to the rank key, then to
    /// nothing; the size needs a name above it and the share needs both, plus a cell large
    /// enough to keep them apart. Widths are the measured text widths; `truncatedWidth` is nil
    /// when no truncation keeps four characters, `keyWidth` nil when the cell has no key.
    static func plan(cell: CGSize, nameWidth: CGFloat, truncatedWidth: CGFloat?, keyWidth: CGFloat?,
                     sizeWidth: CGFloat, shareWidth: CGFloat) -> DSTreemapLabelPlan {
        let room = cell.width - 2 * padding
        if room > 0, cell.height >= nameMinHeight {
            var name: DSTreemapLabelPlan.Name?
            if nameWidth <= room {
                name = .full
            } else if let truncatedWidth, truncatedWidth <= room {
                name = .truncated
            }
            if let name {
                let showsSize = cell.height >= sizeMinHeight && sizeWidth <= room
                let showsShare = showsSize && cell.height >= shareMinHeight && cell.width >= shareMinWidth
                    && shareWidth <= room
                return DSTreemapLabelPlan(name: name, showsSize: showsSize, showsShare: showsShare)
            }
        }
        if let keyWidth, keyFits(cell: cell, keyWidth: keyWidth) { return .keyOnly }
        return .nothing
    }

    /// The earlier form, with the first word as the fallback; forwards to the plan above.
    static func plan(cell: CGSize, nameWidth: CGFloat, firstWordWidth: CGFloat?, sizeWidth: CGFloat,
                     shareWidth: CGFloat) -> DSTreemapLabelPlan {
        plan(cell: cell, nameWidth: nameWidth, truncatedWidth: firstWordWidth, keyWidth: nil,
             sizeWidth: sizeWidth, shareWidth: shareWidth)
    }

    /// Whether a rank key `keyWidth` wide fits a cell: the cell is at least 12 × 14 pt and the
    /// key keeps 2 pt from both side edges.
    static func keyFits(cell: CGSize, keyWidth: CGFloat) -> Bool {
        cell.width >= keyMinWidth && cell.height >= keyMinHeight && keyWidth + 4 <= cell.width
    }

    /// Left edge of the key in a cell `width` wide: at the label padding, or centred when the
    /// cell is narrower than padding + key + padding.
    static func keyX(cellWidth: CGFloat, keyWidth: CGFloat) -> CGFloat {
        min(padding, max(0, (cellWidth - keyWidth) / 2))
    }

    /// The longest prefix of `name` that fits `room` with "…" after it, measured by `width`;
    /// nil when fewer than six characters would fit (a stub such as "Phot…" says nothing), when
    /// the whole name fits, or when the name is too short to truncate. Trailing spaces of the
    /// prefix are dropped ("Visual…", not "Visual …").
    static func truncated(_ name: String, room: CGFloat, minimumCharacters: Int = truncationMinCharacters,
                          width: (String) -> CGFloat) -> String? {
        let characters = Array(name)
        guard room > 0, characters.count > minimumCharacters, width(name) > room else { return nil }
        func candidate(_ count: Int) -> String? {
            var prefix = String(characters.prefix(count))
            while prefix.last == " " { prefix.removeLast() }
            guard prefix.count >= minimumCharacters else { return nil }
            return prefix + "…"
        }
        guard let shortest = candidate(minimumCharacters), width(shortest) <= room else { return nil }
        var low = minimumCharacters
        var high = characters.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if let text = candidate(middle), width(text) <= room {
                low = middle
            } else {
                high = middle - 1
            }
        }
        return candidate(low) ?? shortest
    }

    /// The name a tile draws when its full name does not fit `room`, or nil when the tile should
    /// show its rank key. The remainder falls back to its short name ("Other apps" → "Other"),
    /// never to a cut one ("Other…" reads as a word that was cut), and only when that fits; any
    /// other tile to the longest prefix that fits (`truncated`).
    static func shortName(_ name: String, isOther: Bool, room: CGFloat, width: (String) -> CGFloat) -> String? {
        guard isOther else { return truncated(name, room: room, width: width) }
        let short = DSStrings.treemapOther
        guard room > 0, short != name, width(short) <= room else { return nil }
        return short
    }

    /// The first word of a name, when the name has more than one. No longer used by the map
    /// (a first word misnames apps such as "Visual Studio Code"); kept for callers.
    static func firstWord(of name: String) -> String? {
        let words = name.split(separator: " ", omittingEmptySubsequences: true)
        guard words.count > 1, let first = words.first else { return nil }
        return String(first)
    }

    /// The rank keys of items, as in the attribution bar: "1", "2", … by position among the
    /// items that are not the remainder bucket, "+" for the bucket.
    static func keys(isOther: [Bool]) -> [String] {
        var rank = 0
        return isOther.map { other in
            if other { return "+" }
            rank += 1
            return "\(rank)"
        }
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
    /// The steps are about 1.1:1 (light) and 1.2:1 (dark) apart in contrast, so neighbouring
    /// buckets read as different tints; ink1 keeps at least 4.5:1 on the strongest.
    static func tintOpacity(bucket: Int, dark: Bool) -> Double {
        let steps: [Double] = dark ? [0.46, 0.33, 0.22, 0.13] : [0.36, 0.25, 0.16, 0.09]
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

extension DSTreemapStyle {
    /// Ink of a cell's rank key: ink2 where it keeps 4.5:1 on the cell's tint, else ink1.
    static func keyInk(rank: Int?, palette: DSPalette) -> DSInk {
        palette.ink2.contrast(against: cellColor(rank: rank, palette: palette)) >= 4.5 ? .ink2 : .ink1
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
/// tints by rank, 1 pt gaps and 2 pt corners, and the other apps in an ink3 tint as a strip
/// along the bottom with their size and share (see `cells`). A cell shows its name, size and
/// share only where they fit, else a truncated name, else its rank key. Shares are of the sum
/// of all the items, the strip's included (not RAM: footprints include compressed and swapped
/// pages). `hoveredID` outlines a cell; the outline is a separate small view, so moving the
/// pointer does not redraw the map. Pass the apps in the table's order: the keys are their
/// positions, as in the attribution bar. With nothing to show nothing is drawn.
struct DSTreemap: View, Equatable {
    let items: [DSTreemapItem]
    var size = CGSize(width: DSGrid.column, height: 300)
    var hoveredID: String? = nil

    /// Height of the "other apps" strip, and the least map height that has one.
    static let stripHeight: CGFloat = 22
    static let stripMinMapHeight: CGFloat = 100
    /// Baseline of the strip's one line of labels, from the top of its painted rectangle.
    static let stripBaseline: CGFloat = 14.5

    /// Cells for the items in a map of `size`, in drawing order (largest first). The "other
    /// apps" bucket holds a few hundred processes and outweighs any app several times over: as
    /// an area it would take most of the map and leave the apps rank keys. It is a strip along
    /// the bottom instead, so the area above is the named apps; a map lower than
    /// `stripMinMapHeight` keeps it as its last cell, bottom-right.
    static func cells(_ items: [DSTreemapItem], size: CGSize) -> [DSTreemapCell] {
        let others = Set(items.indices.filter { items[$0].isOther })
        let bounds = CGRect(origin: .zero, size: size)
        guard let other = others.min(), items[other].bytes.isFinite, items[other].bytes > 0,
              size.height >= stripMinMapHeight else {
            return DSTreemapLayout.squarify(values: items.map { $0.bytes }, in: bounds, last: others)
        }
        let apps = items.indices.map { others.contains($0) ? 0 : items[$0].bytes }
        let area = CGRect(x: 0, y: 0, width: size.width, height: size.height - stripHeight)
        let strip = CGRect(x: 0, y: size.height - stripHeight, width: size.width, height: stripHeight)
        return DSTreemapLayout.squarify(values: apps, in: area)
            + [DSTreemapCell(index: other, rect: strip, value: items[other].bytes, isStrip: true)]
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
            let outline = hoveredID.flatMap { id in
                cells.first { items[$0.index].id == id }.map { DSTreemapLayout.paintRect($0.rect) }
            }
            DSTreemapCells(items: items, cells: cells)
                .equatable()
                .overlay {
                    if let outline { DSTreemapOutline(rect: outline).equatable() }
                }
                .frame(width: size.width, height: size.height)
                .dsInstrument(label: DSStrings.attributionLabel, value: Self.spoken(items))
        }
    }
}

/// The hover outline of one treemap cell: 1.5 pt ink1 inside the painted rectangle.
struct DSTreemapOutline: View, Equatable {
    let rect: CGRect
    @DSTheme() private var palette

    var body: some View {
        let colors = palette
        let box = rect
        Canvas { context, _ in
            context.stroke(Path.dsRounded(box.insetBy(dx: 0.75, dy: 0.75), radius: 1.5),
                           with: .color(colors.color(.ink1)), lineWidth: 1.5)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The painted cells and their labels, in one Canvas. Equal items draw nothing new.
struct DSTreemapCells: View, Equatable {
    let items: [DSTreemapItem]
    let cells: [DSTreemapCell]
    @DSTheme() private var palette

    var body: some View {
        let colors = palette
        let entries = items
        let laid = cells
        Canvas { context, _ in
            let total = laid.reduce(0.0) { $0 + $1.value }
            let keys = DSTreemapLabels.keys(isOther: entries.map { $0.isOther })
            var rank = 0
            for cell in laid {
                let item = entries[cell.index]
                let rect = DSTreemapLayout.paintRect(cell.rect)
                let cellRank: Int? = item.isOther ? nil : rank
                if !item.isOther { rank += 1 }
                guard rect.width > 0, rect.height > 0 else { continue }
                context.fill(Path.dsRounded(rect, radius: 2), with: .color(DSTreemapStyle.cellPaint(rank: cellRank, palette: colors)))
                if cell.isStrip {
                    Self.drawStrip(&context, item: item, rect: rect, total: total, value: cell.value, colors: colors)
                } else {
                    Self.drawLabels(&context, item: item, key: keys[cell.index], rank: cellRank, rect: rect,
                                    total: total, value: cell.value, colors: colors)
                }
            }
        }
    }

    /// The "other apps" strip: its name, size and share on one line ("Others  3.03 GB  41.8%").
    private static func drawStrip(_ context: inout GraphicsContext, item: DSTreemapItem, rect: CGRect, total: Double,
                                  value: Double, colors: DSPalette) {
        let ink = colors.color(.ink1)
        let readings = [DSFormat.memory(value)?.spaced, DSTreemap.share(value, of: total)].compactMap { $0 }
        let text = DSType.text(item.name, .cellName, ink) + DSType.text(readings.map { "  " + $0 }.joined(), .unit, ink)
        context.dsDraw(text, x: rect.minX + DSTreemapLabels.padding, baseline: rect.minY + DSTreemap.stripBaseline)
    }

    /// Each text is resolved once and measured only when the cell is tall enough to show it.
    private static func drawLabels(_ context: inout GraphicsContext, item: DSTreemapItem, key: String, rank: Int?,
                                   rect: CGRect, total: Double, value: Double, colors: DSPalette) {
        typealias L = DSTreemapLabels
        guard rect.width >= L.keyMinWidth, rect.height >= L.keyMinHeight else { return }
        let ink = colors.color(.ink1)
        let room = rect.width - 2 * L.padding
        var name: GraphicsContext.ResolvedText?
        var nameWidth = CGFloat.infinity
        var truncated: GraphicsContext.ResolvedText?
        var truncatedWidth: CGFloat?
        if room > 0, rect.height >= L.nameMinHeight {
            let resolved = context.resolve(DSType.text(item.name, .cellName, ink))
            name = resolved
            nameWidth = context.dsMeasure(resolved).width
            if nameWidth > room {
                let short = L.shortName(item.name, isOther: item.isOther, room: room) {
                    context.dsMeasure(DSType.text($0, .cellName, ink)).width
                }
                if let short {
                    let resolvedShort = context.resolve(DSType.text(short, .cellName, ink))
                    truncated = resolvedShort
                    truncatedWidth = context.dsMeasure(resolvedShort).width
                }
            }
        }
        var size: GraphicsContext.ResolvedText?
        var share: GraphicsContext.ResolvedText?
        if name != nil, rect.height >= L.sizeMinHeight, let text = DSFormat.memory(value) {
            size = context.resolve(DSType.text(text.spaced, .unit, ink))
            if rect.height >= L.shareMinHeight, rect.width >= L.shareMinWidth, let text = DSTreemap.share(value, of: total) {
                share = context.resolve(DSType.text(text, .unit, ink))
            }
        }
        var keyText: GraphicsContext.ResolvedText?
        var keyWidth: CGFloat?
        if nameWidth > room, truncated == nil {
            let resolved = context.resolve(DSType.text(key, .cellKey, colors.color(DSTreemapStyle.keyInk(rank: rank, palette: colors))))
            keyText = resolved
            keyWidth = context.dsMeasure(resolved).width
        }
        let plan = L.plan(cell: rect.size, nameWidth: nameWidth, truncatedWidth: truncatedWidth, keyWidth: keyWidth,
                          sizeWidth: size.map { context.dsMeasure($0).width } ?? .infinity,
                          shareWidth: share.map { context.dsMeasure($0).width } ?? .infinity)
        let x = rect.minX + L.padding
        switch plan.name {
        case .full: if let name { context.dsDraw(name, x: x, baseline: rect.minY + L.nameBaseline) }
        case .truncated: if let truncated { context.dsDraw(truncated, x: x, baseline: rect.minY + L.nameBaseline) }
        case .key:
            if let keyText, let keyWidth {
                context.dsDraw(keyText, x: rect.minX + L.keyX(cellWidth: rect.width, keyWidth: keyWidth),
                               baseline: rect.minY + L.keyBaseline)
            }
            return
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
/// - `onSelect`: a cell was clicked (the page selects that app; the map stays the map).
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
