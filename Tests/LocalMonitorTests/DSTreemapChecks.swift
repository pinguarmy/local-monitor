import Foundation
import CoreGraphics

private func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.000001) -> Bool {
    abs(a - b) <= tolerance
}

private func near(_ a: CGRect, _ b: CGRect, _ tolerance: CGFloat = 0.000001) -> Bool {
    near(a.minX, b.minX, tolerance) && near(a.minY, b.minY, tolerance)
        && near(a.width, b.width, tolerance) && near(a.height, b.height, tolerance)
}

/// A layout is sound when every cell is inside the rectangle, no two cells overlap, the areas
/// add up to the rectangle and each area is its value's share of it.
private func isSound(_ cells: [DSTreemapCell], in rect: CGRect, tolerance: CGFloat = 0.0001) -> Bool {
    let total = cells.reduce(0.0) { $0 + $1.value }
    guard total > 0 else { return cells.isEmpty }
    let whole = Double(rect.width * rect.height)
    var area = 0.0
    for cell in cells {
        let r = cell.rect
        guard r.width >= 0, r.height >= 0, r.width.isFinite, r.height.isFinite else { return false }
        guard r.minX >= rect.minX - tolerance, r.minY >= rect.minY - tolerance,
              r.maxX <= rect.maxX + tolerance, r.maxY <= rect.maxY + tolerance else { return false }
        let own = Double(r.width * r.height)
        guard abs(own - cell.value / total * whole) <= max(0.001, whole * 0.000001) else { return false }
        area += own
    }
    guard abs(area - whole) <= max(0.001, whole * 0.000001) else { return false }
    for i in cells.indices {
        for j in cells.indices where j > i {
            let overlap = cells[i].rect.intersection(cells[j].rect)
            if !overlap.isNull, overlap.width > tolerance, overlap.height > tolerance { return false }
        }
    }
    return true
}

/// The squarified layout, the label rule and the tints of the treemap.
@MainActor
func runDSTreemapChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    typealias Layout = DSTreemapLayout

    // MARK: Layout

    // The worked example of the squarified-treemap paper: 6 6 4 3 2 2 1 in a 6 x 4 rectangle.
    let paperRect = CGRect(x: 0, y: 0, width: 6, height: 4)
    let paper = Layout.squarify(values: [6, 6, 4, 3, 2, 2, 1], in: paperRect)
    check(paper.map { $0.index } == [0, 1, 2, 3, 4, 5, 6], "ds treemap keeps the paper's order")
    if paper.count == 7 {
        let third: CGFloat = 7.0 / 3.0
        check(near(paper[0].rect, CGRect(x: 0, y: 0, width: 3, height: 2)) && near(paper[1].rect, CGRect(x: 0, y: 2, width: 3, height: 2)),
              "ds treemap: the two sixes fill the left half")
        check(near(paper[2].rect, CGRect(x: 3, y: 0, width: 12.0 / 7.0, height: third))
              && near(paper[3].rect, CGRect(x: 3 + 12.0 / 7.0, y: 0, width: 9.0 / 7.0, height: third)), "ds treemap: 4 and 3 share the next row")
        check(near(paper[4].rect, CGRect(x: 3, y: third, width: 1.2, height: 4 - third))
              && near(paper[5].rect, CGRect(x: 4.2, y: third, width: 1.2, height: 4 - third)), "ds treemap: the twos stand alone")
        check(near(paper[6].rect, CGRect(x: 5.4, y: third, width: 0.6, height: 4 - third)), "ds treemap: the last cell takes what is left")
    } else {
        check(false, "ds treemap lays out seven cells")
    }
    check(isSound(paper, in: paperRect), "ds treemap of the paper example tiles the rectangle")

    // Areas are proportional and the cells tile the map, whatever the values.
    let mapRect = CGRect(x: 0, y: 0, width: 388, height: 280)
    let footprints: [Double] = [1095, 870, 610, 380, 310, 120, 100, 80, 205]
    let map = Layout.squarify(values: footprints, in: mapRect)
    check(map.count == 9 && isSound(map, in: mapRect), "ds treemap of nine footprints is sound")
    check(map.map { $0.value } == footprints.sorted(by: >), "ds treemap cells come largest first")
    check(map.allSatisfy { footprints[$0.index] == $0.value }, "ds treemap cells point back at their input")
    check(Layout.squarify(values: footprints, in: mapRect) == map, "ds treemap is deterministic")
    let shuffled: [Double] = [100, 610, 205, 1095, 80, 380, 870, 120, 310]
    check(Layout.squarify(values: shuffled, in: mapRect).map { $0.rect } == map.map { $0.rect }, "ds treemap does not depend on input order")
    let tall = CGRect(x: 0, y: 0, width: 120, height: 400)
    check(isSound(Layout.squarify(values: footprints, in: tall), in: tall), "ds treemap in a tall rectangle is sound")
    let offset = CGRect(x: 16, y: 40, width: 188, height: 80)
    check(isSound(Layout.squarify(values: footprints, in: offset), in: offset), "ds treemap honours the rectangle's origin")
    // Equal values keep their input order.
    let equal = Layout.squarify(values: [5, 5, 5, 5], in: CGRect(x: 0, y: 0, width: 100, height: 100))
    check(equal.map { $0.index } == [0, 1, 2, 3] && isSound(equal, in: CGRect(x: 0, y: 0, width: 100, height: 100)), "ds treemap ties keep input order")
    check(equal.allSatisfy { near($0.rect.width, 50) && near($0.rect.height, 50) }, "ds four equal values make four squares")

    // One item is the whole map.
    let single = Layout.squarify(values: [42], in: mapRect)
    check(single.count == 1 && single[0].rect == mapRect && single[0].index == 0, "ds treemap of one item fills the map")

    // Values without an area are dropped; indices still refer to the input.
    let dirty = Layout.squarify(values: [0, 3, Double.nan, -2, 1, Double.infinity], in: mapRect)
    check(dirty.map { $0.index } == [1, 4] && isSound(dirty, in: mapRect), "ds treemap drops zero, negative and non-finite values")
    check(Layout.squarify(values: [0, Double.nan, -1], in: mapRect).isEmpty && Layout.squarify(values: [], in: mapRect).isEmpty,
          "ds treemap of nothing is empty")
    check(Layout.squarify(values: [1, 2], in: CGRect(x: 0, y: 0, width: 0, height: 100)).isEmpty
          && Layout.squarify(values: [1, 2], in: CGRect(x: 0, y: 0, width: 100, height: 0)).isEmpty
          && Layout.squarify(values: [1, 2], in: CGRect.null).isEmpty
          && Layout.squarify(values: [1, 2], in: CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 5)).isEmpty,
          "ds treemap in an empty rectangle is empty")

    let flipped = CGRect(x: 0, y: 0, width: 100, height: -50)
    check(Layout.squarify(values: [1, 2], in: flipped) == Layout.squarify(values: [1, 2], in: flipped.standardized)
          && isSound(Layout.squarify(values: [1, 2], in: flipped), in: flipped.standardized), "ds a rectangle with a negative size is standardized")

    // Many tiny items next to a huge one: every cell is still a valid rectangle.
    var crowd: [Double] = [1_000_000]
    crowd.append(contentsOf: Array(repeating: 1, count: 200))
    let crowded = Layout.squarify(values: crowd, in: mapRect)
    check(crowded.count == 201 && isSound(crowded, in: mapRect), "ds treemap of 201 very unequal items is sound")
    let ramp: [Double] = (1...60).map { (step: Int) -> Double in Double(step * step) }
    check(isSound(Layout.squarify(values: ramp, in: mapRect), in: mapRect), "ds treemap of a ramp of 60 items is sound")
    let squareness = map.prefix(6).map { max($0.rect.width / $0.rect.height, $0.rect.height / $0.rect.width) }.max() ?? 99
    check(squareness < 3, "ds the large cells stay close to squares")

    // Painted rectangles leave 1 pt between neighbours and sit on the half-point grid.
    check(Layout.paintRect(CGRect(x: 0, y: 0, width: 100, height: 50)) == CGRect(x: 0.5, y: 0.5, width: 99, height: 49), "ds cell is inset half a point")
    let leftPaint = Layout.paintRect(CGRect(x: 0, y: 0, width: 33.3, height: 50))
    let rightPaint = Layout.paintRect(CGRect(x: 33.3, y: 0, width: 66.7, height: 50))
    check(leftPaint.maxX == 33 && rightPaint.minX == 34 && rightPaint.maxX == 99.5, "ds neighbouring cells are 1 pt apart")
    check(Layout.paintRect(CGRect(x: 0, y: 0, width: 0.6, height: 10)).width == 0, "ds a sliver paints nothing")
    var painted = true
    for cell in map {
        let rect = Layout.paintRect(cell.rect)
        for edge in [rect.minX, rect.minY, rect.maxX, rect.maxY] where (edge * 2).rounded() != edge * 2 { painted = false }
        if rect.minX < 0.5 || rect.minY < 0.5 || rect.maxX > 387.5 || rect.maxY > 279.5 { painted = false }
    }
    check(painted, "ds painted cells stay on the half-point grid inside the map")

    // Hit testing.
    check(Layout.cell(at: CGPoint(x: 1, y: 1), in: paper)?.index == 0 && Layout.cell(at: CGPoint(x: 5.9, y: 3.9), in: paper)?.index == 6
          && Layout.cell(at: CGPoint(x: 3.5, y: 1), in: paper)?.index == 2, "ds treemap finds the cell under a point")
    check(Layout.cell(at: CGPoint(x: 7, y: 1), in: paper) == nil && Layout.cell(at: CGPoint(x: 1, y: 1), in: []) == nil,
          "ds a point outside the map hits nothing")

    // MARK: Labels

    typealias Labels = DSTreemapLabels
    typealias Plan = DSTreemapLabelPlan
    func plan(_ width: CGFloat, _ height: CGFloat, name: CGFloat = 50, first: CGFloat? = nil, key: CGFloat? = nil,
              size: CGFloat = 40, share: CGFloat = 30) -> Plan {
        Labels.plan(cell: CGSize(width: width, height: height), nameWidth: name, truncatedWidth: first, keyWidth: key,
                    sizeWidth: size, shareWidth: share)
    }
    check(plan(100, 60) == Plan(name: .full, showsSize: true, showsShare: true), "ds a large cell shows name, size and share")
    check(plan(100, 57) == Plan(name: .full, showsSize: true, showsShare: false), "ds the share needs 58 pt of height")
    check(plan(100, 33) == Plan(name: .full, showsSize: false, showsShare: false), "ds the size needs 34 pt of height")
    check(plan(100, 19) == .nothing && plan(100, 20).name == .full, "ds the name needs 20 pt of height")
    check(plan(62, 60).name == .full && plan(61, 60) == .nothing, "ds the name must fit whole between the paddings")
    check(plan(70, 60, name: 120, first: 40) == Plan(name: .firstWord, showsSize: true, showsShare: true), "ds a long name falls back to its first word")
    check(plan(70, 60, name: 120, first: 80) == .nothing && plan(70, 60, name: 120) == .nothing, "ds no name: no labels at all")
    check(plan(59, 60, name: 30, size: 30, share: 20) == Plan(name: .full, showsSize: true, showsShare: false), "ds the share needs 60 pt of width")
    check(plan(70, 60, name: 30, size: 70) == Plan(name: .full, showsSize: false, showsShare: false), "ds no size: no share")
    check(plan(70, 60, name: 30, size: 30, share: 70) == Plan(name: .full, showsSize: true, showsShare: false), "ds a share that does not fit is left out")
    check(plan(12, 60, name: 0) == .nothing && plan(0, 0) == .nothing, "ds no room: no labels")
    check(plan(100, 60, size: CGFloat.infinity, share: CGFloat.infinity) == Plan(name: .full, showsSize: false, showsShare: false),
          "ds an unformattable size is not drawn")
    check(plan(70, 60, name: 120, first: 40) == Plan(name: .truncated, showsSize: true, showsShare: true)
          && Labels.plan(cell: CGSize(width: 70, height: 60), nameWidth: 120, firstWordWidth: 40, sizeWidth: 40, shareWidth: 30)
            == Plan(name: .truncated, showsSize: true, showsShare: true), "ds the older plan form forwards")
    check(plan(48, 68, name: 45, key: 5.4) == .keyOnly && plan(12, 14, name: 30, key: 5.4) == .keyOnly
          && plan(30, 19, name: 10, key: 5.4) == .keyOnly, "ds a cell without room for a name shows its rank key")
    check(plan(11, 30, name: 30, key: 5.4) == .nothing && plan(30, 13, name: 30, key: 5.4) == .nothing
          && plan(12, 14, name: 30, key: 10.8) == .nothing, "ds a cell under 12 x 14 pt, or narrower than its key, stays blank")
    check(plan(100, 60, key: 5.4).name == .full, "ds a name that fits wins over the key")
    check(Labels.keyX(cellWidth: 48, keyWidth: 5.4) == 6 && Labels.keyX(cellWidth: 12, keyWidth: 6) == 3, "ds the key sits at the padding or centred")
    check(Labels.keys(isOther: [false, false, true, false]) == ["1", "2", "+", "3"] && Labels.keys(isOther: []).isEmpty,
          "ds treemap keys follow the attribution bar")
    // A fixed 6 pt per character (the ellipsis too) stands in for the measured width.
    let mono: (String) -> CGFloat = { CGFloat($0.count) * 6 }
    check(Labels.truncated("Visual Studio Code", room: 60, width: mono) == "Visual St…", "ds a long name is truncated to what fits")
    check(Labels.truncated("Visual Studio Code", room: 50, width: mono) == "Visual…", "ds a truncated name drops the trailing space")
    check(Labels.truncated("Visual Studio Code", room: 41, width: mono) == nil && Labels.truncated("Visual Studio Code", room: 42, width: mono) == "Visual…",
          "ds a truncated name keeps at least six characters, else the cell shows its key")
    check(Labels.truncated("Photos", room: 30, width: mono) == nil && Labels.truncated("Microsoft Word", room: 42, width: mono) == "Micros…",
          "ds a short name is never cut to a stub")
    check(Labels.truncated("Terminal", room: 100, width: mono) == nil && Labels.truncated("微信", room: 5, width: mono) == nil
          && Labels.truncated("Xcode", room: 0, width: mono) == nil && Labels.truncated("", room: 10, width: mono) == nil,
          "ds a name that fits, a short name or no room is not truncated")
    check(Labels.truncated("Docker Desktop", room: 1000, width: { $0.hasSuffix("…") ? 0 : 2000 }) == "Docker Deskto…",
          "ds the longest prefix that fits is kept")
    check(Labels.firstWord(of: "Google Chrome") == "Google" && Labels.firstWord(of: "Xcode") == nil, "ds first word of a name")
    check(Labels.firstWord(of: "  Final Cut  Pro") == "Final" && Labels.firstWord(of: "") == nil && Labels.firstWord(of: "微信") == nil,
          "ds first word ignores extra spaces")

    // MARK: Tints

    typealias Style = DSTreemapStyle
    check((0..<9).map { Style.bucket(rank: $0) } == [0, 1, 1, 2, 2, 2, 3, 3, 3] && Style.bucket(rank: -1) == 0 && Style.bucket(rank: 500) == 3,
          "ds treemap rank buckets are 1, 2-3, 4-6, rest")
    for dark in [false, true] {
        let steps = (0..<4).map { Style.tintOpacity(bucket: $0, dark: dark) }
        check(zip(steps, steps.dropFirst()).allSatisfy { $0 > $1 } && steps[0] <= 0.5 && steps[3] >= 0.08, "ds tints fade with rank (dark \(dark))")
        check(Style.tintOpacity(bucket: 9, dark: dark) == steps[3] && Style.tintOpacity(bucket: -2, dark: dark) == steps[0], "ds tint lookup is clamped")
    }
    // Labels are ink1 on a tint: that pair must keep AA contrast for small text in every
    // appearance, and neighbouring buckets must differ visibly.
    for palette in [DSPalette.light, DSPalette.dark, DSPalette(isDark: false, increasedContrast: true), DSPalette(isDark: true, increasedContrast: true)] {
        let name = (palette.isDark ? "dark" : "light") + (palette.increasedContrast ? " high contrast" : "")
        for rank in [0, 1, 3, 6] {
            check(palette.ink1.contrast(against: Style.cellColor(rank: rank, palette: palette)) >= 4.5, "ds label contrast on tint of rank \(rank) \(name)")
        }
        check(palette.ink1.contrast(against: Style.cellColor(rank: nil, palette: palette)) >= 4.5, "ds label contrast on the other cell \(name)")
        for rank in [Optional(0), 1, 3, 6, nil] {
            let key = palette.rgb(Style.keyInk(rank: rank, palette: palette))
            check(key.contrast(against: Style.cellColor(rank: rank, palette: palette)) >= 4.5, "ds rank key contrast on tint \(String(describing: rank)) \(name)")
        }
        // Neighbouring buckets must read as different tints, not one pastel block.
        let tints = [0, 1, 3, 6].map { Style.cellColor(rank: $0, palette: palette) }
        check(zip(tints, tints.dropFirst()).allSatisfy { $0.contrast(against: $1) >= 1.09 }, "ds treemap tint steps are apart \(name)")
        check(Style.cellColor(rank: 0, palette: palette) != Style.cellColor(rank: 1, palette: palette)
              && Style.cellColor(rank: 6, palette: palette) != Style.cellColor(rank: nil, palette: palette)
              && Style.cellColor(rank: 6, palette: palette) != palette.surface, "ds treemap tints are distinct \(name)")
    }

    // MARK: Items

    let gigabyte = 1_073_741_824.0
    let items = [
        DSTreemapItem(id: "b", name: "Beta", bytes: 1 * gigabyte),
        DSTreemapItem(id: "bad", name: "Bad", bytes: Double.nan),
        DSTreemapItem(id: "a", name: "Alpha", bytes: 2 * gigabyte),
        DSTreemapItem(id: "o", name: "Other", bytes: 1 * gigabyte, isOther: true),
    ]
    // A map too low for the other apps' strip lays them out as an area, last.
    let size = CGSize(width: 400, height: 80)
    let itemCells = DSTreemap.cells(items, size: size)
    check(itemCells.map { items[$0.index].id } == ["a", "b", "o"], "ds treemap items: largest first, unreadable dropped")
    check(near(itemCells[0].rect, CGRect(x: 0, y: 0, width: 200, height: 80)), "ds half of the bytes take half of the map")
    // The remainder bucket goes last, bottom-right, whatever its size.
    let ranked = [
        DSTreemapItem(id: "a", name: "A", bytes: 4 * gigabyte),
        DSTreemapItem(id: "o", name: "Other", bytes: 2 * gigabyte, isOther: true),
        DSTreemapItem(id: "b", name: "B", bytes: 1.5 * gigabyte),
        DSTreemapItem(id: "c", name: "C", bytes: 1 * gigabyte),
        DSTreemapItem(id: "d", name: "D", bytes: 0.5 * gigabyte),
    ]
    let rankedSize = CGSize(width: 388, height: 300)
    let rankedCells = DSTreemap.cells(ranked, size: rankedSize)
    check(rankedCells.map { ranked[$0.index].id } == ["a", "b", "c", "d", "o"], "ds treemap lays the other apps out last")
    if let other = rankedCells.last {
        check(abs(other.rect.maxX - rankedSize.width) < 0.001 && abs(other.rect.maxY - rankedSize.height) < 0.001,
              "ds the other apps sit bottom-right")
    }
    check(isSound(Array(rankedCells.dropLast()), in: CGRect(x: 0, y: 0, width: rankedSize.width,
                                                             height: rankedSize.height - DSTreemap.stripHeight)),
          "ds the apps tile the map above the other apps' strip")
    check(Layout.squarify(values: [1, 5, 2], in: CGRect(x: 0, y: 0, width: 10, height: 10), last: [1]).map { $0.index } == [2, 0, 1]
          && Layout.squarify(values: [1, 5, 2], in: CGRect(x: 0, y: 0, width: 10, height: 10), last: [7]).map { $0.index } == [1, 2, 0],
          "ds pinned values go last, unknown indices are ignored")
    check(DSTreemap.id(at: CGPoint(x: 10, y: 10), items: items, size: size) == "a"
          && DSTreemap.id(at: CGPoint(x: 399, y: 79), items: items, size: size) == "o"
          && DSTreemap.id(at: CGPoint(x: 401, y: 10), items: items, size: size) == nil, "ds treemap reports the item under the pointer")
    check(DSTreemap.id(at: CGPoint(x: 10, y: 10), items: [], size: size) == nil, "ds an empty treemap has nothing under the pointer")
    check(DSTreemap.share(1, of: 4) == "25.0%" && DSTreemap.share(1, of: 3) == "33.3%" && DSTreemap.share(1, of: 0) == nil, "ds treemap share")
    check(DSTreemap.spoken(items) == "Alpha 2.00 GB, 50 percent, Beta 1.00 GB, 25 percent, Other 1.00 GB, 25 percent", "ds treemap is spoken")
    let seven = (1...7).map { DSTreemapItem(id: "i\($0)", name: "N\($0)", bytes: Double($0) * gigabyte) }
    check(DSTreemap.spoken(seven).hasPrefix("N7 7.00 GB, 25 percent, N6 ") && !DSTreemap.spoken(seven).contains("N2"), "ds treemap speaks the five largest")
    check(DSTreemap.spoken([]) == "", "ds an empty treemap says nothing")
    L10n.language = .simplifiedChinese
    check(DSTreemap.spoken(items) == "Alpha 2.00 GB，占 50%，Beta 1.00 GB，占 25%，Other 1.00 GB，占 25%", "ds treemap is spoken in Chinese")
    L10n.language = .english
}
