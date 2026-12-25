import Foundation
import CoreGraphics

private func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.0001) -> Bool {
    abs(a - b) <= tolerance
}

/// Geometry and quantisation of the bars and gauges.
@MainActor
func runDSBarChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    typealias Layout = DSCoreStripLayout

    // Per-core strip: P left, E right, 14 pt rows.
    let m2 = Layout.make(performance: [62, 48, 31, 22], efficiency: [9, 7, 4, 3])
    if case .bars(let left, let right, let rowHeight) = m2 {
        check(left.map { $0.label } == ["P1", "P2", "P3", "P4"] && right.map { $0.label } == ["E1", "E2", "E3", "E4"], "ds core labels 4P+4E")
        check(left.map { $0.percent } == [62, 48, 31, 22] && right.map { $0.percent } == [9, 7, 4, 3], "ds core loads keep their order")
        check(rowHeight == 14, "ds core rows are 14 pt")
    } else {
        check(false, "ds 4P+4E is drawn as bars")
    }
    check(m2.size == CGSize(width: 388, height: 56), "ds 4P+4E block is 388 x 56")
    check(Layout.labelWidth + Layout.labelGap + Layout.barWidth + 12 + Layout.valueWidth == DSGrid.halfColumn,
          "ds core row fills a 188 pt column")

    // No P/E split: C1…Cn balanced over two columns.
    if case .bars(let left, let right, _) = Layout.make(performance: [], efficiency: [], other: [1, 2, 3, 4, 5, 6, 7]) {
        check(left.map { $0.label } == ["C1", "C2", "C3", "C4"] && right.map { $0.label } == ["C5", "C6", "C7"], "ds unsplit cores balance 4 + 3")
    } else {
        check(false, "ds unsplit cores are drawn as bars")
    }
    // A single cluster is balanced too instead of leaving a column empty.
    if case .bars(let left, let right, let rowHeight) = Layout.make(performance: [1, 2, 3, 4, 5, 6, 7, 8], efficiency: []) {
        check(left.map { $0.label } == ["P1", "P2", "P3", "P4"] && right.map { $0.label } == ["P5", "P6", "P7", "P8"], "ds single cluster balances")
        check(rowHeight == 14, "ds 4 rows per column keep 14 pt")
    } else {
        check(false, "ds single cluster is drawn as bars")
    }
    // A cluster longer than five rows: the cores are balanced over both columns, five rows of 12 pt.
    let m4 = Layout.make(performance: [1, 2, 3, 4], efficiency: [5, 6, 7, 8, 9, 10])
    if case .bars(let left, let right, let rowHeight) = m4 {
        check(left.map { $0.label } == ["P1", "P2", "P3", "P4", "E1"] && right.map { $0.label } == ["E2", "E3", "E4", "E5", "E6"]
                && rowHeight == 12, "ds 4P+6E balances 5 + 5 at 12 pt")
    } else {
        check(false, "ds 4P+6E is drawn as bars")
    }
    check(m4.size.height == 60 && Layout.make(performance: Array(repeating: 1, count: 8), efficiency: [1, 2]).size.height == 60,
          "ds ten cores take five rows of 12 pt")
    // An M5 chip: super cores first. The M5 Pro has performance cores beside them, no E cores.
    let m5Pro = Layout.make(superCores: Array(repeating: 40, count: 5), performance: Array(repeating: 10, count: 10), efficiency: [])
    check(m5Pro == .cells([DSCoreCluster(label: "S", percents: Array(repeating: 40, count: 5)),
                           DSCoreCluster(label: "P", percents: Array(repeating: 10, count: 10))])
            && m5Pro.spoken == "Super cores × 5, average 40%, Performance cores × 10, average 10%", "ds 5S+10P: \(m5Pro.spoken)")
    if case .bars(let left, let right, _) = Layout.make(superCores: [1, 2, 3, 4], performance: [], efficiency: [5, 6]) {
        check(left.map { $0.label } == ["S1", "S2", "S3", "S4"] && right.map { $0.label } == ["E1", "E2"], "ds S left, E right")
    } else {
        check(false, "ds 4S+2E is drawn as bars")
    }
    let heat = DSHeatStripLayout.make(superCores: [[10], [20]], performance: [[30]], efficiency: [])
    check(heat.groups.map { $0.map { $0.label } } == [["S1", "S2"], ["P1"]], "ds heat strip: S rows, then P rows")
    // More than ten cores: cells per cluster, so the page keeps within the viewport.
    for (p, e) in [(5, 6), (10, 4), (12, 4), (5, 10), (8, 8)] {
        let layout = Layout.make(performance: Array(repeating: 40, count: p), efficiency: Array(repeating: 10, count: e))
        check(layout == .cells([DSCoreCluster(label: "P", percents: Array(repeating: 40, count: p)),
                                DSCoreCluster(label: "E", percents: Array(repeating: 10, count: e))])
                && layout.size == CGSize(width: 388, height: 24), "ds \(p)P+\(e)E: a row of cells per cluster")
    }
    let big = Layout.make(performance: Array(repeating: 40, count: 16), efficiency: Array(repeating: 10, count: 8))
    check(big.size == CGSize(width: 388, height: 24), "ds 24 cores: two cluster rows of 12 pt")
    if case .cells(let clusters) = Layout.make(performance: Array(repeating: 1, count: 17), efficiency: []) {
        check(clusters.count == 1 && clusters[0].label == "P", "ds 17 cores of one kind are one cluster")
    } else {
        check(false, "ds 17 cores are cells")
    }
    check(Layout.cellLines(1) == 1 && Layout.cellLines(32) == 1 && Layout.cellLines(33) == 2 && Layout.cellLines(0) == 1, "ds cell lines wrap at 32")
    check(Layout.make(performance: Array(repeating: 1, count: 40), efficiency: Array(repeating: 1, count: 8)).size.height == 36,
          "ds a cluster of 40 cells wraps to two lines")
    check(Layout.labelWidth + Layout.labelGap + CGFloat(Layout.cellsPerLine) * (Layout.cellSize + Layout.cellGap) + Layout.valueWidth <= DSGrid.column,
          "ds a full line of cells fits the column")
    // Missing data.
    check(Layout.make(performance: [], efficiency: []) == .none && Layout.none.size == .zero, "ds no cores, no block")
    check(Layout.make(performance: [.nan, .infinity], efficiency: []) == .none, "ds non-finite loads are dropped, not zero")
    if case .bars(let left, let right, _) = Layout.make(performance: [150, -4, .nan], efficiency: [50]) {
        check(left.map { $0.percent } == [100, 0] && right.map { $0.percent } == [50], "ds loads clamp to 0...100")
    } else {
        check(false, "ds clamped loads are bars")
    }
    check(DSCoreCluster(label: "P", percents: [10, 20, 60]).average == 30 && DSCoreCluster(label: "P", percents: []).average == 0, "ds cluster mean")

    // Heat steps of the cell fallback: five accent opacity steps.
    check(Layout.heatStep(percent: 0) == 0 && Layout.heatStep(percent: 0.1) == 1 && Layout.heatStep(percent: 20) == 1, "ds heat step 1")
    check(Layout.heatStep(percent: 20.1) == 2 && Layout.heatStep(percent: 60) == 3 && Layout.heatStep(percent: 80.5) == 5, "ds heat steps")
    check(Layout.heatStep(percent: 100) == 5 && Layout.heatStep(percent: 250) == 5 && Layout.heatStep(percent: .nan) == 0, "ds heat step bounds")
    check((1...5).allSatisfy { Layout.heatOpacity(step: $0) > Layout.heatOpacity(step: $0 - 1) } && Layout.heatOpacity(step: 5) == 1
            && Layout.heatOpacity(step: 0) == 0 && Layout.heatOpacity(step: 9) == 1, "ds heat opacity rises to 1")

    // Sentences.
    check(m2.spoken == "Performance cores: 62, 48, 31, 22 percent. Efficiency cores: 9, 7, 4, 3 percent.", "ds core sentence en: \(m2.spoken)")
    check(Layout.make(performance: [], efficiency: [], other: [5, 6]).spoken == "Cores: 5, 6 percent.", "ds unsplit core sentence")
    check(big.spoken == "Performance cores × 16, average 40%, Efficiency cores × 8, average 10%", "ds cell sentence: \(big.spoken)")
    L10n.language = .simplifiedChinese
    check(m2.spoken == "性能核心：62，48，31，22%。 能效核心：9，7，4，3%。", "ds core sentence zh: \(m2.spoken)")
    L10n.language = .english
    check(Layout.none.spoken.isEmpty, "ds no cores, no sentence")

    // Stacked bar spans on the 0...total scale.
    let kinds: [Double?] = [3590, 720, 1400, 1490, 800]
    let spans = DSStackedBar.spans(values: kinds, total: 8000, width: 388, gap: 2)
    check(spans.count == 5 && spans.allSatisfy { $0 != nil }, "ds every part has a span")
    let solid = spans.compactMap { $0 }
    check(solid[0].x == 0 && near(solid[0].width, 172), "ds first span: \(solid[0])")
    check(near(solid[1].x, 174) && near(solid[4].x + solid[4].width, 388, 0.5), "ds spans follow the shares; the last ends at the bar's end")
    check(zip(solid, solid.dropFirst()).allSatisfy { $1.x - ($0.x + $0.width) >= 1.5 && $1.x - ($0.x + $0.width) <= 2.5 }, "ds gaps are 2 pt within half a point")
    for (index, value) in kinds.enumerated() {
        let share = CGFloat((value ?? 0) / 8000) * 388
        // Every part gives its gap to the part after it; the last has none after it.
        check(abs(solid[index].width - (share - (index == kinds.count - 1 ? 0 : 2))) <= 0.75, "ds span \(index) is proportional")
    }
    // A bar with room left on its scale keeps the gap after its last part.
    let short = DSStackedBar.spans(values: [3590, 720], total: 8000, width: 388, gap: 2).compactMap { $0 }
    check(abs(short[1].x + short[1].width - (CGFloat(4310.0 / 8000) * 388 - 2)) <= 0.75, "ds a bar that is not full keeps its last gap")
    // Missing and unreadable values have no span and leave no gap behind.
    let holes = DSStackedBar.spans(values: [100, nil, .nan, -5, 0, 100], total: 400, width: 400, gap: 2)
    check(holes.map { $0 == nil } == [false, true, true, true, true, false], "ds missing values have no span")
    check(holes[5]?.x == 100 && holes[5]?.width == 98, "ds the next span starts where the missing one would have")
    // No total, or a total smaller than the sum: the sum is the scale and the bar is exactly full.
    let full = DSStackedBar.spans(values: [300, 100], total: nil, width: 388, gap: 1).compactMap { $0 }
    check(near(full[0].width, 290) && near(full[1].x, 291) && near(full[1].x + full[1].width, 388), "ds without a total the parts fill the bar to its end")
    let over = DSStackedBar.spans(values: [6, 6], total: 8, width: 100, gap: 2).compactMap { $0 }
    check(near(over[1].x, 50) && over[1].x + over[1].width <= 100, "ds more than the total never overdraws")
    check(DSStackedBar.spans(values: [nil, nil], total: 8, width: 100, gap: 2) == [nil, nil], "ds nothing read, nothing drawn")
    check(DSStackedBar.spans(values: [1], total: 8, width: 0, gap: 2) == [nil], "ds no width, no spans")
    check(DSStackedBar.spans(values: [], total: 8, width: 100, gap: 2).isEmpty, "ds no values, no spans")
    // Thin segments keep a visible sliver and never overlap their neighbour.
    var values: [Double?] = []
    var seed: UInt64 = 42
    for _ in 0..<40 {
        seed = seed &* 6364136223846793005 &+ 1442695040888963407
        values.append(Double(seed >> 40).truncatingRemainder(dividingBy: 97) < 60 ? Double(seed >> 52) / 40 + 0.01 : Double(seed >> 50))
    }
    let many = DSStackedBar.spans(values: values, total: nil, width: 388, gap: 1).compactMap { $0 }
    check(many.count == 40, "ds forty parts, forty spans")
    check(many.allSatisfy { $0.width >= 0.5 && $0.x >= 0 && $0.x + $0.width <= 388 }, "ds every span is visible and inside the bar")
    check(zip(many, many.dropFirst()).allSatisfy { $1.x >= $0.x + $0.width - 0.5 }, "ds spans never overlap by more than a pixel")
    check(zip(many, many.dropFirst()).allSatisfy { $1.x >= $0.x + $0.width + 0.5 }, "ds spans keep a gap after a thin neighbour")
    // A part thinner than a quarter point must not vanish under the next one.
    let slivers = DSStackedBar.spans(values: [0.2, 0.2, 0.2, 99.4], total: 100, width: 388, gap: 1)
    let drawnSlivers = slivers.compactMap { $0 }
    check(zip(drawnSlivers, drawnSlivers.dropFirst()).allSatisfy { $1.x >= $0.x + $0.width + 0.5 }
          && drawnSlivers.allSatisfy { $0.width >= 0.5 && $0.x + $0.width <= 388 }, "ds slivers keep their place: \(drawnSlivers)")

    // Legend: five items spread edge to edge; fewer stay together on the left.
    let five = DSLegendLayout.origins(widths: [60, 70, 68, 72, 62], available: 388)
    check(five.count == 5 && five[0] == 0 && near(five[4] + 62, 388, 0.5), "ds five legend items reach both edges")
    let three = DSLegendLayout.origins(widths: [60, 68, 62], available: 388)
    check(three == [0, 76, 160], "ds three legend items keep a gap capped at 16 pt, as the Top line: \(three)")
    check(DSLegendLayout.origins(widths: [60], available: 388) == [0] && DSLegendLayout.origins(widths: [], available: 388).isEmpty, "ds one or no legend item")
    let tight = DSLegendLayout.origins(widths: [100, 100, 100, 100], available: 388)
    check(tight == [0, 106, 212, 318], "ds legend items never touch")
    let gigabyte = 1_073_741_824.0
    check(!DSLegendLayout.fits(widths: [100, 100, 100, 100], available: 388) && DSLegendLayout.fits(widths: [90, 90, 90, 90], available: 388)
            && DSLegendLayout.gigabytes(12.34 * gigabyte, compact: false) == "12.34"
            && DSLegendLayout.gigabytes(12.34 * gigabyte, compact: true) == "12.3"
            && DSLegendLayout.gigabytes(128 * gigabyte, compact: true) == "128"
            && DSLegendLayout.gigabytes(3.59 * gigabyte, compact: true) == "3.59",
          "ds a legend with no room prints two-digit values with one decimal")

    // Composition: fixed order, missing parts drop out, zero is a real reading.
    let gb = 1_073_741_824.0
    let composition = DSComposition(app: 3.59 * gb, compressed: 0.72 * gb, wired: 1.4 * gb, cached: 1.49 * gb, free: 0.8 * gb, total: 8 * gb)
    check(composition.parts.map { $0.label } == ["App", "Compr.", "Wired", "Cached", "Free"], "ds composition order")
    check(composition.parts.map { $0.fill } == [.app, .compressed, .wired, .cached, .free], "ds composition fills follow the grammar")
    check(composition.spoken == "App 3.59 gigabytes, Compressed 0.72 gigabytes, Wired 1.40 gigabytes, Cached 1.49 gigabytes, Free 0.80 gigabytes",
          "ds composition sentence: \(composition.spoken)")
    let partial = DSComposition(app: 2 * gb, compressed: nil, wired: .nan, cached: 0, free: -1, total: 8 * gb)
    check(partial.parts.map { $0.label } == ["App", "Cached"], "ds unread parts are absent, zero stays")
    check(DSComposition().parts.isEmpty && DSComposition().spoken.isEmpty, "ds empty composition")
    L10n.language = .simplifiedChinese
    check(composition.parts.map { $0.label } == ["应用", "已压缩", "联动", "缓存", "空闲"], "ds composition labels zh")
    L10n.language = .english
    check(DSCompositionBar.barHeight + DSCompositionBar.legendGap + DSCompositionBar.legendHeight == 29, "ds composition block is 29 pt high")
    // Reserved: the installed RAM the kernel never manages is the bar's last part, out of the legend.
    let installed = DSComposition(app: 2.34 * gb, compressed: 2.23 * gb, wired: 1.45 * gb, cached: 1.34 * gb, free: 0.08 * gb,
                                  reserved: 0.56 * gb, total: 8 * gb)
    check(installed.parts.last?.fill == .unreadable && installed.parts.last?.label == "Reserved"
            && installed.legendParts.map { $0.label } == ["App", "Compr.", "Wired", "Cached", "Free"],
          "ds reserved is the bar's last part, not in the legend")
    check(abs(installed.parts.reduce(0) { $0 + $1.bytes } - 8 * gb) < 0.001 * gb, "ds the parts add up to the installed RAM")
    check(installed.spoken.hasSuffix("Reserved 0.56 gigabytes"), "ds reserved is read aloud: \(installed.spoken)")

    // Attribution: scaled to the sum it is given; no remainder, no system segment.
    let footprints: [Double] = [1020, 870, 610, 380, 310, 120, 100, 80]
    let segments = DSAttribution.segments(apps: footprints, other: 370, width: 388)
    check(segments.count == 9, "ds eight apps and the other bucket, nothing else")
    check(segments.map { $0.app } == [0, 1, 2, 3, 4, 5, 6, 7, nil], "ds attribution order is rank order, then other")
    check(segments[0].span.x == 0 && near(segments[8].span.x + segments[8].span.width, 388, 0.01), "ds attribution bar is exactly full: no track after the bucket")
    check(abs(segments.reduce(0) { $0 + $1.share } - 1) < 0.000001, "ds attribution shares sum to one")
    check(near(segments[0].span.width, 388 * 1020 / 3860 - 1, 0.5), "ds attribution widths are shares of the sum")
    check(segments.map { $0.key } == ["1", "2", "3", "4", "5", "6", "7", nil, "+"], "ds keys under segments wide enough: \(segments.map { $0.key })")
    check(DSAttribution.keyMinWidth == 9, "ds key threshold is 9 pt")
    let gaps = DSAttribution.segments(apps: [5, .nan, 3, 0], other: nil, width: 388)
    check(gaps.map { $0.app } == [0, 2] && gaps.map { $0.key } == ["1", "3"], "ds unreadable footprints drop out but ranks stay")
    check(DSAttribution.segments(apps: [], other: nil, width: 388).isEmpty && DSAttribution.segments(apps: [.nan], other: -1, width: 388).isEmpty,
          "ds nothing to attribute, no segments")
    let onlyOther = DSAttribution.segments(apps: [], other: 10, width: 388)
    check(onlyOther.count == 1 && onlyOther[0].app == nil && onlyOther[0].key == "+", "ds other bucket alone")
    let twelve = DSAttribution.segments(apps: Array(repeating: 10, count: 12), other: nil, width: 388)
    check(twelve[8].key == "9" && twelve[9].key == "10" && twelve[11].key == "12", "ds two-digit keys when there is room")
    let narrow = DSAttribution.segments(apps: Array(repeating: 10, count: 30), other: nil, width: 388)
    check(narrow[0].key == "1" && narrow[9].key == nil, "ds a two-digit key needs a wider segment")
    check(DSAttribution.spoken(apps: [75, 15], other: 10) == "1 75 percent, 2 15 percent, Others 10 percent",
          "ds attribution sentence: \(DSAttribution.spoken(apps: [75, 15], other: 10))")

    // Fine bars.
    let diskHalf = DSFineBar.metrics(.disk(width: 188))
    check(diskHalf.segments.count == 47 && diskHalf.size == CGSize(width: 187, height: 6), "ds disk bar: 47 segments on a 4 pt pitch, 187 x 6")
    check(DSFineBar.metrics(.disk(width: 388)).segments.count == 97, "ds full-width disk bar: 97 segments")
    check(DSFineBar.metrics(.disk(width: .nan)).segments.count == 0, "ds disk bar without a width")
    let deviceBar = DSFineBar.metrics(.deviceCharge)
    check(deviceBar.segments.count == 50 && deviceBar.size == CGSize(width: 388, height: 8), "ds device charge: 50 cells, 388 x 8")
    let macBar = DSFineBar.metrics(.macCharge)
    check(macBar.segments.count == 20 && macBar.size == CGSize(width: 282, height: 38) && macBar.radius == 1.5, "ds Mac charge: 20 cells, 282 x 22 + scale")
    check(DSFineBar.scale.map { $0.value } == [0, 20, 50, 80, 100], "ds Mac charge scale")
    check(DSFineBar.scale.first?.anchor == .leading && DSFineBar.scale.last?.anchor == .trailing && DSFineBar.scale[2].anchor == .center,
          "ds scale labels stay inside the bar")
    check(DSFineBar.tone(.deviceCharge, fraction: 0.21) == .normal && DSFineBar.tone(.deviceCharge, fraction: 0.20) == .warning
            && DSFineBar.tone(.macCharge, fraction: 0.10) == .critical, "ds charge bars warn at 20 and 10")
    check(DSFineBar.tone(.disk(width: 188), fraction: 0.99) == .normal && DSFineBar.tone(.disk(width: 188), fraction: 0.02) == .normal,
          "ds the disk bar has no warning state")
    check(DSFineBar.spoken(.macCharge, fraction: 0.82) == "82 percent" && DSFineBar.spoken(.deviceCharge, fraction: 0.18) == "18 percent, low"
            && DSFineBar.spoken(.deviceCharge, fraction: 0.07) == "7 percent, very low", "ds charge sentences")
    check(DSFineBar.spoken(.disk(width: 188), fraction: 1.4) == "100 percent", "ds bar sentence clamps")
    check(DSFineBar.label(.disk(width: 188)) == "Disk space used" && DSFineBar.label(.macCharge) == "Charge", "ds bar labels")
    check(DSFineBar.disk(usedFraction: 0.5).style == .disk(width: 188) && DSFineBar.deviceCharge(percent: 64).fraction == 0.64
            && DSFineBar.macCharge(percent: nil).fraction == nil, "ds fine bar constructors")

    // Tick gauge.
    typealias Gauge = DSTickGaugeLayout
    check(Gauge.x(percent: 0, width: 388) == 0.5 && Gauge.x(percent: 100, width: 388) == 387.5 && Gauge.x(percent: 50, width: 388) == 194,
          "ds gauge positions")
    check(Gauge.x(percent: 140, width: 388) == 387.5 && Gauge.x(percent: -3, width: 388) == 0.5 && Gauge.x(percent: .nan, width: 388) == 0.5,
          "ds gauge clamps")
    check(Gauge.ticks.count == 21 && Gauge.ticks.filter { $0.major }.map { $0.percent } == [0, 25, 50, 75, 100], "ds ticks every 5, majors every 25")
    check(Gauge.labelLeftOfThreshold(percent: 89.4, threshold: 80) && Gauge.labelLeftOfThreshold(percent: 80, threshold: 80)
            && !Gauge.labelLeftOfThreshold(percent: 74, threshold: 80), "ds threshold label avoids the marker")
    // The label keeps its side of the tick but never leaves the gauge.
    let thresholdTick = Gauge.x(percent: 80, width: 388)
    check(near(Gauge.thresholdLabelX(percent: 89.4, threshold: 80, labelWidth: 66, width: 388), thresholdTick - 69),
          "ds threshold label ends 3 pt left of its tick")
    check(near(Gauge.thresholdLabelX(percent: 74, threshold: 80, labelWidth: 66, width: 388), thresholdTick + 6),
          "ds threshold label starts 6 pt right of its tick")
    check(near(Gauge.thresholdLabelX(percent: 74, threshold: 80, labelWidth: 90, width: 388), 298), "ds a long threshold label stays inside on the right")
    check(near(Gauge.thresholdLabelX(percent: 50, threshold: 10, labelWidth: 66, width: 388), 0), "ds a threshold label stays inside on the left")
    check(near(Gauge.thresholdLabelX(percent: 50, threshold: 10, labelWidth: 500, width: 388), 0), "ds an oversized threshold label starts at the left edge")
    check(Gauge.tone(percent: 89.4, threshold: 80) == .normal && Gauge.tone(percent: 79.9, threshold: 80) == .warning
            && Gauge.tone(percent: 20, threshold: nil) == .normal, "ds gauge warns below the threshold only")
    check(Gauge.spoken(percent: 89.4, threshold: 80) == "89 percent, service is recommended below 80 percent"
            && Gauge.spoken(percent: 97, threshold: nil) == "97 percent", "ds gauge sentences")
    check(Gauge.height == 30 && Gauge.baselineY == 12, "ds gauge is 30 pt high with its rule at 12")

    // Mini gauge.
    check(DSMiniGauge.width(hasKey: false) == 74 && DSMiniGauge.width(hasKey: true) == 87, "ds mini gauge widths")
    check(DSMiniGauge.spoken(percent: 80, key: "L") == "Left 80 percent" && DSMiniGauge.spoken(percent: 62, key: "C") == "Case 62 percent",
          "ds keyed gauge sentences")
    check(DSMiniGauge.spoken(percent: 14, key: nil) == "14 percent, low" && DSMiniGauge.spoken(percent: 4, key: "R") == "Right 4 percent, very low",
          "ds low gauge sentences")
    check(DSMiniGauge.spoken(percent: 130, key: nil) == "100 percent", "ds gauge sentence clamps")
    check(Gauge.spoken(percent: 120, threshold: nil) == "100 percent" && Gauge.spoken(percent: -4, threshold: nil) == "0 percent"
          && Gauge.spoken(percent: .nan, threshold: nil) == "0 percent", "ds tick gauge sentence says what is drawn")
    check(DSGaugeReading(key: "L", percent: 80).id == "L" && DSGaugeReading(percent: 80).id.isEmpty, "ds gauge identity is its key")
}
