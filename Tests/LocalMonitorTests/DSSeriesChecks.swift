import Foundation
import CoreGraphics

private func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.0001) -> Bool {
    abs(a - b) <= tolerance
}

private let kb = 1024.0
private let mb = 1_048_576.0
private let gb = 1_073_741_824.0

/// Sample handling, scale ceilings, formats, sentences and the hover snapping rule shared by
/// the time-series instruments.
@MainActor
func runDSSeriesChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english

    // Windows: the newest samples, a value that is not a number is a gap.
    check(DSSeries.window([1, nil, .nan, 4], capacity: 3) == [nil, nil, 4], "ds window keeps the newest and drops NaN")
    check(DSSeries.window([1, 2], capacity: 60) == [1, 2], "ds short window is kept whole")
    check(DSSeries.window([1, .infinity], capacity: 60) == [1, nil], "ds infinite sample is a gap")
    check(DSSeries.window([1, 2, 3], capacity: 0).isEmpty, "ds zero capacity keeps nothing")

    // Runs: a line never spans a gap.
    check(DSSeries.runs([1, 2, nil, 3, nil, nil, 4, 5, 6]) == [0..<2, 3..<4, 6..<9], "ds runs split at gaps")
    check(DSSeries.runs([]).isEmpty && DSSeries.runs([nil, nil]).isEmpty, "ds no samples, no runs")
    check(DSSeries.runs([nil, 7]) == [1..<2], "ds run at the end is closed")
    check(DSSeries.presentCount([1, nil, 3]) == 2 && DSSeries.peak([1, nil, 3]) == 3 && DSSeries.peak([nil]) == nil, "ds count and peak")

    // Placement: the newest sample is at the right edge, a short window is right-aligned.
    let layout = DSSeriesLayout(capacity: 60, width: 276)
    check(near(layout.step, 276.0 / 59), "ds 60 samples have 59 steps")
    check(near(layout.x(index: 0, count: 60), 0) && near(layout.x(index: 59, count: 60), 276), "ds full window spans the plot")
    check(near(layout.x(index: 0, count: 1), 276) && near(layout.x(index: 33, count: 34), 276), "ds newest sample is at the right edge")
    check(near(layout.x(index: 0, count: 34), 26 * layout.step), "ds short window is right-aligned")
    check(DSSeriesLayout(capacity: 0, width: -5) == DSSeriesLayout(capacity: 2, width: 0), "ds layout clamps capacity and width")
    check(DSSeriesLayout.crisp(26) == 26.5 && DSSeriesLayout.crisp(26.5) == 26.5 && DSSeriesLayout.crisp(26.9) == 26.5, "ds crisp line centre")

    let small = DSSeriesLayout(capacity: 4, width: 30)
    let lines = DSSeries.polylines([10, 20, nil, 30], layout: small) { CGFloat(100 - $0) }
    check(lines.count == 2 && lines[0] == [CGPoint(x: 0, y: 90), CGPoint(x: 10, y: 80)] && lines[1] == [CGPoint(x: 30, y: 70)],
          "ds polylines: one per run, nothing across the gap")
    check(DSSeries.polylines([nil, nil], layout: small) { CGFloat($0) }.isEmpty, "ds no polyline without samples")

    // Bridges: one faint segment per gap between readings, none at the ends.
    let bridges = DSSeries.bridges([10, 20, nil, 30], layout: small) { CGFloat(100 - $0) }
    check(bridges == [[CGPoint(x: 10, y: 80), CGPoint(x: 30, y: 70)]], "ds bridge: from the last reading before a gap to the first after it")
    check(DSSeries.bridges([nil, 10, 20, nil], layout: small) { CGFloat($0) }.isEmpty
            && DSSeries.bridges([1, 2, 3, 4], layout: small) { CGFloat($0) }.isEmpty,
          "ds no bridge before the first reading, after the newest or without a gap")
    let crossing = DSSeries.signedBridges([10, nil, nil, -20], layout: small) { CGFloat(-$0) }
    check(crossing.positive == [[CGPoint(x: 0, y: -10), CGPoint(x: 10, y: 0)]]
            && crossing.negative == [[CGPoint(x: 10, y: 0), CGPoint(x: 30, y: 20)]],
          "ds signed bridge is cut where it crosses zero")
    let sameSide = DSSeries.signedBridges([-5, nil, -4, 3], layout: small) { CGFloat(-$0) }
    check(sameSide.positive.isEmpty && sameSide.negative == [[CGPoint(x: 0, y: 5), CGPoint(x: 20, y: 4)]],
          "ds signed bridge stays on its side; a change of sign without a gap has none")
    let idle = DSSeries.signedBridges([0.01, nil, 0, 0], layout: small) { CGFloat(-$0) }
    check(idle.positive.isEmpty && idle.negative.isEmpty, "ds no signed bridge along zero")

    let parts = DSSeries.split([5, -3, 0.01, nil, -0.2, 8])
    check(parts.positive == [5, nil, nil, nil, nil, 8] && parts.negative == [nil, -3, nil, nil, -0.2, nil],
          "ds signed series split at the sign, zero in neither")

    // Scale ceilings.
    typealias Scale = DSNiceScale
    check(Scale.percentCeiling(peak: 0) == 25 && Scale.percentCeiling(peak: 25) == 25 && Scale.percentCeiling(peak: 25.1) == 50, "ds percent ceiling 25 / 50")
    check(Scale.percentCeiling(peak: 50) == 50 && Scale.percentCeiling(peak: 51) == 100 && Scale.percentCeiling(peak: 250) == 100, "ds percent ceiling 50 / 100")
    check(Scale.percentCeiling(peak: nil) == 25 && Scale.percentCeiling(peak: .nan) == 25, "ds percent ceiling without a peak")
    check(Scale.rateCeiling(peak: nil) == nil && Scale.rateCeiling(peak: .nan) == nil && Scale.rateCeiling(peak: -1) == nil, "ds no rate ceiling without a peak")
    check(Scale.rateCeiling(peak: 0) == 10 * kb && Scale.rateCeiling(peak: 3 * kb) == 10 * kb, "ds rate ceiling has a 10 KB/s floor")
    check(Scale.rateCeiling(peak: 10 * kb) == 10 * kb && Scale.rateCeiling(peak: 10 * kb + 1) == 20 * kb, "ds rate ceiling steps 10 → 20 K")
    check(Scale.rateCeiling(peak: 310 * kb) == 500 * kb && Scale.rateCeiling(peak: 600 * kb) == mb, "ds rate ceiling 500 K then 1 M")
    check(Scale.rateCeiling(peak: 4.1 * mb) == 5 * mb && Scale.rateCeiling(peak: 999 * mb) == gb, "ds rate ceiling 5 M and 1 G")
    check(Scale.wattCeiling(magnitude: nil) == nil && Scale.wattCeiling(magnitude: 0) == 10 && Scale.wattCeiling(magnitude: 10) == 10, "ds watt ceiling starts at 10")
    check(Scale.wattCeiling(magnitude: 10.1) == 20 && Scale.wattCeiling(magnitude: 18.6) == 20 && Scale.wattCeiling(magnitude: 28) == 30, "ds watt ceiling 20 / 30")
    check(Scale.wattCeiling(magnitude: 31) == 60 && Scale.wattCeiling(magnitude: -45) == 60 && Scale.wattCeiling(magnitude: 61) == 100, "ds watt ceiling 60 / 100, sign ignored")
    check(Scale.wattCeiling(magnitude: 101) == 150 && Scale.wattCeiling(magnitude: 500) == 300, "ds watt ceiling beyond 100")

    // Formats.
    check(DSFormat.rate(2.41 * mb) == DSQuantity(number: "2.41", unit: "MB/s"), "ds rate 2.41 MB/s")
    check(DSFormat.rate(184 * kb) == DSQuantity(number: "184", unit: "KB/s"), "ds rate 184 KB/s")
    check(DSFormat.rate(512) == DSQuantity(number: "512", unit: "B/s"), "ds rate in bytes")
    check(DSFormat.rate(999.6 * kb) == DSQuantity(number: "0.98", unit: "MB/s"), "ds rate steps up before a fourth digit")
    check(DSFormat.rate(12.34 * mb)?.number == "12.3" && DSFormat.rate(-1) == nil && DSFormat.rate(.nan) == nil, "ds rate digits and invalid values")
    check(DSFormat.compactBytes(8 * gb) == "8G" && DSFormat.compactBytes(4 * gb) == "4G" && DSFormat.compactBytes(0) == "0", "ds compact 8G / 4G / 0")
    check(DSFormat.compactBytes(36 * gb) == "36G" && DSFormat.compactBytes(18 * gb) == "18G" && DSFormat.compactBytes(1.25 * gb) == "1.25G", "ds compact drops trailing zeros")
    check(DSFormat.compactBytes(500 * kb) == "500K" && DSFormat.compactBytes(2.5 * mb) == "2.5M" && DSFormat.compactBytes(10 * kb) == "10K", "ds compact K and M")
    check(DSFormat.compactBytes(.nan) == nil && DSFormat.compactBytes(-1) == nil, "ds compact rejects invalid values")
    check(DSFormat.watts(14.2) == "14.2" && DSFormat.watts(-11.84) == "11.8" && DSFormat.watts(.nan) == nil, "ds watts one decimal, no sign")
    check(DSFormat.signedWatts(18.6) == "+18.6" && DSFormat.signedWatts(-12.44) == "\u{2212}12.4", "ds signed watts use a real minus")
    check(DSFormat.signedWatts(0.04) == "0.0" && DSFormat.signedWatts(-0.04) == "0.0" && DSFormat.signedWatts(.infinity) == nil, "ds signed watts never print minus zero")
    check(DSFormat.wholeWatts(67) == "67" && DSFormat.wholeWatts(67.5) == "67.5" && DSFormat.wholeWatts(96.04) == "96" && DSFormat.wholeWatts(-1) == nil, "ds adapter rating")
    check(DSFormat.signedWhole(30) == "+30" && DSFormat.signedWhole(-30) == "\u{2212}30" && DSFormat.signedWhole(0) == "0", "ds signed axis labels")
    check(DSFormat.signedWholeText(.nan) == nil && DSFormat.signedWholeText(.infinity) == nil && DSFormat.signedWhole(.nan) == ""
          && DSFormat.signedWholeText(1e300) != nil && DSFormat.signedWholeText(-1e300)?.hasPrefix("\u{2212}") == true,
          "ds signed whole survives NaN and huge values")
    check(DSFormat.percent(-0.4) == "0%" && DSFormat.percent(-0.0) == "0%" && DSFormat.percent(0.4) == "0%" && DSFormat.percent(-0.6) == "-1%",
          "ds percent never prints minus zero")
    check(DSSeriesUnit.percent.text(61) == "61%" && DSSeriesUnit.memory.text(5.71 * gb) == "5.71 GB", "ds unit text percent and memory")
    check(DSSeriesUnit.rate.text(184 * kb) == "184 KB/s" && DSSeriesUnit.watts.text(18.6) == "+18.6 W" && DSSeriesUnit.percent.text(.nan) == nil, "ds unit text rate and watts")

    // Time axis and sentences.
    let axis = DSTimeAxis.twoMinutes
    check(axis.labels == ["\u{2212}2 min", "\u{2212}1 min", "now"], "ds two-minute axis labels")
    check(near(axis.x(index: 0, width: 276), 0) && near(axis.x(index: 1, width: 276), 138) && near(axis.x(index: 2, width: 276), 276), "ds axis labels are spread evenly")
    check(DSSeriesStats.make([nil, 12, 64, 23]) == DSSeriesStats(last: 23, minimum: 12, maximum: 64), "ds stats of a window")
    check(DSSeriesStats.make([12, 64, nil])?.last == nil && DSSeriesStats.make([nil, nil]) == nil && DSSeriesStats.make([]) == nil, "ds stats without a newest sample")
    check(DSSeriesStats.spoken([nil, 12, 64, 23], unit: .percent, window: axis.spokenWindow)
          == "last 2 minutes: now 23%, minimum 12%, maximum 64%", "ds trace sentence")
    check(DSSeriesStats.spoken([12, 64, nil], unit: .percent, window: axis.spokenWindow)
          == "last 2 minutes: minimum 12%, maximum 64%", "ds trace sentence without the newest reading")
    check(DSSeriesStats.spoken([], unit: .percent, window: axis.spokenWindow) == "last 2 minutes: no readings yet", "ds trace sentence without samples")
    L10n.language = .simplifiedChinese
    check(DSTimeAxis.twoMinutes.labels == ["\u{2212}2 分钟", "\u{2212}1 分钟", "现在"], "ds zh axis labels")
    check(DSSeriesStats.spoken([nil, 12, 64, 23], unit: .percent, window: DSTimeAxis.twoMinutes.spokenWindow)
          == "最近 2 分钟：当前 23%，最低 12%，最高 64%", "ds zh trace sentence")
    L10n.language = .english

    // Hover: snap to the nearest sample that exists.
    typealias Hover = DSChartHover
    let all = [Bool](repeating: true, count: 60)
    check(Hover.index(x: 0, layout: layout, present: all) == 0 && Hover.index(x: 276, layout: layout, present: all) == 59, "ds hover at the plot edges")
    check(Hover.index(x: layout.step * 30.4, layout: layout, present: all) == 30 && Hover.index(x: layout.step * 30.6, layout: layout, present: all) == 31,
          "ds hover snaps to the nearest sample")
    check(Hover.index(x: 400, layout: layout, present: all) == 59 && Hover.index(x: -20, layout: layout, present: all) == 0, "ds hover outside the plot clamps")
    let short = [Bool](repeating: true, count: 34)
    check(Hover.index(x: 0, layout: layout, present: short) == 0 && Hover.index(x: 276, layout: layout, present: short) == 33,
          "ds hover on a short window: oldest and newest")
    check(Hover.index(x: layout.step * 40, layout: layout, present: short) == 14, "ds hover honours the right alignment")
    let holes = [true, true, false, false, true]
    let five = DSSeriesLayout(capacity: 5, width: 40)
    check(Hover.index(x: 20, layout: five, present: holes) == 1, "ds hover skips a gap to the nearer side")
    check(Hover.index(x: 25, layout: five, present: holes) == 4, "ds hover tie goes to the newer sample")
    check(Hover.index(x: 30, layout: five, present: holes) == 4, "ds hover in a gap, right side nearer")
    check(Hover.index(x: 10, layout: five, present: [false, false]) == nil && Hover.index(x: 10, layout: five, present: []) == nil, "ds hover without samples")
    check(Hover.index(x: .nan, layout: five, present: holes) == nil, "ds hover ignores a NaN position")
    check(Hover.index(x: 10, layout: five, present: [Bool](repeating: true, count: 6)) == nil, "ds hover refuses a window larger than the capacity")
    check(Hover.present([[1, nil, 3], [nil, nil, 4]]) == [true, false, true] && Hover.present([]).isEmpty, "ds a sample exists if any series has it")
    check(near(DSCrosshairMark.lineX(index: 0, count: 60, layout: layout), 0.5) && near(DSCrosshairMark.lineX(index: 59, count: 60, layout: layout), 275.5),
          "ds crosshair line covers whole pixels and stays inside the plot")
    check(near(DSCrosshairMark.lineX(index: 0, count: 34, layout: layout), DSSeriesLayout.crisp(layout.step * 26)), "ds crosshair line follows the right alignment")
    // Ages in words, never as a clock: seconds, minutes and seconds, hours and minutes.
    check(Hover.timeText(samplesAgo: 21, interval: 2) == "\u{2212}42 s" && Hover.timeText(samplesAgo: 0, interval: 2) == "now",
          "ds hover time text")
    check(Hover.timeText(samplesAgo: 59, interval: 2) == "\u{2212}1 min 58 s" && Hover.timeText(samplesAgo: 12, interval: 5) == "\u{2212}1 min"
            && Hover.timeText(samplesAgo: 125, interval: 2) == "\u{2212}4 min 10 s", "ds hover time minutes")
    check(Hover.timeText(samplesAgo: 1, interval: 11_000) == "\u{2212}3 h 3 min" && Hover.timeText(samplesAgo: 2, interval: 3_600) == "\u{2212}2 h",
          "ds hover time of a long span in hours")
    L10n.language = .simplifiedChinese
    check(Hover.timeText(samplesAgo: 21, interval: 2) == "\u{2212}42 秒" && Hover.timeText(samplesAgo: 125, interval: 2) == "\u{2212}4 分 10 秒"
            && Hover.timeText(samplesAgo: 1, interval: 11_000) == "\u{2212}3 小时 3 分" && Hover.timeText(samplesAgo: 0, interval: 2) == "现在",
          "ds hover time in Chinese")
    L10n.language = .english
    var cpu = [Double?](repeating: 20, count: 60)
    cpu[38] = 61
    let reading = Hover.reading(index: 38, series: [cpu])
    check(reading == DSChartReading(index: 38, samplesAgo: 21, values: [61]), "ds hover reading of sample 38")
    check(Hover.readout(reading, interval: 2, unit: .percent) == "\u{2212}42 s · 61%", "ds hover read-out for the header")
    let both = DSChartReading(index: 38, samplesAgo: 21, values: [2.41 * mb, 184 * kb])
    check(Hover.readout(both, interval: 2, unit: .rate, prefixes: ["↓", "↑"]) == "\u{2212}42 s · ↓ 2.41 MB/s · ↑ 184 KB/s", "ds hover read-out with two series")
    let one = DSChartReading(index: 38, samplesAgo: 21, values: [2.41 * mb, nil])
    check(Hover.readout(one, interval: 2, unit: .rate, prefixes: ["↓", "↑"]) == "\u{2212}42 s · ↓ 2.41 MB/s", "ds hover read-out leaves a gap out")
    check(Hover.reading(index: 9, series: [[1, 2]]).values == [nil], "ds hover reading outside the window has no value")
    check(Hover.timeText(samplesAgo: 1, interval: .infinity) == "" && Hover.timeText(samplesAgo: 1, interval: .nan) == ""
          && Hover.timeText(samplesAgo: Int.max, interval: 1e300).hasPrefix("\u{2212}"), "ds hover time survives a non-finite or huge interval")
    check(Hover.readout(reading, interval: .infinity, unit: .percent) == "61%", "ds a read-out without a time leaves it out")
    // The header grammar: time as a key, one strong value (the first series), marks as keys.
    check(Hover.readoutItems(both, interval: 2, unit: .rate, prefixes: ["↓", "↑"])
          == [.note("\u{2212}42 s"), .reading("↓", "2.41 MB/s", strong: true), .reading("↑", "184 KB/s")],
          "ds hover read-out items: time key, strong download, plain upload")
    check(Hover.readoutItems(reading, interval: 2, unit: .percent) == [.note("\u{2212}42 s"), .reading(nil, "61%", strong: true)],
          "ds hover read-out items for one series")
    check(Hover.readoutItems(one, interval: 2, unit: .rate, prefixes: ["↓", "↑"]).count == 2, "ds hover read-out items leave a gap out")
    // The hovered position is fixed to the pointer: when a sample arrives, the reading at the
    // same slot is the sample now under the pointer, and the crosshair does not move.
    check(Hover.slot(x: layout.step * 30.4, layout: layout) == 30 && Hover.slot(x: -5, layout: layout) == 0
          && Hover.slot(x: 999, layout: layout) == 59 && Hover.slot(x: .nan, layout: layout) == nil, "ds hover slot under the pointer")
    let ramp: [Double?] = (0..<60).map { Double($0) }
    let ticked: [Double?] = (1..<61).map { Double($0) }
    check(Hover.reading(slot: 30, layout: layout, series: [ramp])?.values == [30]
          && Hover.reading(slot: 30, layout: layout, series: [ticked])?.values == [31], "ds a full window: the slot reads the sample now there")
    let young: [Double?] = (0..<20).map { Double($0) }
    let older: [Double?] = (0..<21).map { Double($0) }
    if let before = Hover.reading(slot: 50, layout: layout, series: [young]), let after = Hover.reading(slot: 50, layout: layout, series: [older]) {
        check(before.slot == 50 && after.slot == 50 && before.values == [10] && after.values == [11]
              && DSCrosshairMark.lineX(index: before.index, count: 20, layout: layout) == DSCrosshairMark.lineX(index: after.index, count: 21, layout: layout),
              "ds a filling window: the crosshair stays under the pointer")
    } else {
        check(false, "ds a filling window has a reading at slot 50")
    }
    check(Hover.reading(slot: 5, layout: layout, series: [young]).map { $0.index } == 0, "ds a slot before the first sample snaps to the oldest")
    check(Hover.reading(slot: 5, layout: layout, series: [[nil, nil]]) == nil && Hover.reading(slot: 60, layout: layout, series: [ramp]) == nil
          && Hover.reading(slot: -1, layout: layout, series: [ramp]) == nil, "ds no reading without samples or off the plot")
    check(Hover.slot(index: 10, count: 20, layout: layout) == 50 && Hover.slot(index: 10, count: 60, layout: layout) == 10, "ds slot of a sample index")
    let overlay = DSChartCrosshair.scope(samples: older, hoveredSlot: 50, onHover: { _ in })
    let legacy = DSChartCrosshair.scope(samples: older, hovered: 11, onHover: { _ in })
    check(overlay.reading?.values == [11] && legacy.hoveredSlot == 50 && DSChartCrosshair.scope(samples: older, onHover: { _ in }).reading == nil,
          "ds crosshair rebuilds its reading; the index form forwards to a slot")

    runDSScopeChecks(check)
}

/// Geometry of the scope trace, the mirror chart and the signed history.
@MainActor
private func runDSScopeChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english

    // Scope trace.
    let system = DSScopeGeometry.make(.system)
    let memory = DSScopeGeometry.make(.memory)
    check(system.size == CGSize(width: 296, height: 62) && system.plotWidth == 276, "ds system scope is 296 x 62 with a 276 pt plot")
    check(memory.size == CGSize(width: 248, height: 52) && memory.plotWidth == 228, "ds memory scope is 248 x 52 with a 228 pt plot")
    check(84 + 8 + system.size.width == DSGrid.column && 132 + 8 + memory.size.width == DSGrid.column, "ds scope and read-out fill the column")
    check(system.top == 3.5 && system.baseline == 49.5 && memory.baseline == 39.5, "ds scope grid lines sit on half points")
    check(near(system.y(0, maximum: 100), 49.5) && near(system.y(100, maximum: 100), 3.5) && near(system.y(50, maximum: 100), 26.5), "ds scope maps 0 / 50 / 100")
    check(near(system.y(150, maximum: 100), 3.5) && near(system.y(-5, maximum: 100), 49.5), "ds scope clamps to its scale")
    check(near(system.y(50, maximum: 0), 49.5) && near(system.y(.nan, maximum: 100), 49.5), "ds scope without a scale stays on the baseline")
    check(system.layout == DSSeriesLayout(capacity: 60, width: 276) && DSScopeGeometry.make(.system, capacity: 1).capacity == 2, "ds scope layout and capacity floor")
    check(DSScopeScale.percent.labels == ["100", "50", "0"] && DSScopeScale.percent.isUsable, "ds percent scale labels")
    check(DSScopeScale.memory(totalBytes: 8 * gb).labels == ["8G", "4G", "0"] && DSScopeScale.memory(totalBytes: 36 * gb).labels == ["36G", "18G", "0"],
          "ds memory scale is 0…total")
    check(!DSScopeScale.memory(totalBytes: 0).isUsable && !DSScopeScale.memory(totalBytes: .nan).isUsable, "ds a scale without a total is unusable")
    // The grid ends 4 pt into the gutter, clear of the widest label, without shaping any text.
    // Same fraction of a point as measuring the resolved label: SF Mono 8 has one advance.
    let threeWide = DSMono.exactWidth(of: "100", size: DSSeriesText.gutterSize)
    check(threeWide > 14 && threeWide < 16 && near(threeWide, 3 * DSMono.exactWidth(of: "0", size: DSSeriesText.gutterSize)),
          "ds a gutter label is its characters times one advance, unrounded")
    check(near(system.lineEnd(labels: DSScopeScale.percent.labels), min(280, 296 - threeWide - 1.5)),
          "ds percent grid ends up to 4 pt into the gutter, 1.5 pt short of \"100\"")
    check(memory.lineEnd(labels: DSScopeScale.memory(totalBytes: 8 * gb).labels) == 232
            && near(memory.lineEnd(labels: DSScopeScale.memory(totalBytes: 36 * gb).labels), min(232, 248 - threeWide - 1.5))
            && memory.lineEnd(labels: DSScopeScale.memory(totalBytes: 128 * gb).labels) == 228,
          "ds memory grid ends up to 4 pt into the gutter, at the plot when \"128G\" needs the room")
    check(system.lineEnd(labels: ["100000"]) == 276 && system.lineEnd(labels: []) == 280,
          "ds a wide label pulls the grid back to the plot, never further")
    check(system.lineEnd(labels: ["100"]) <= system.size.width - threeWide - 1.5 + 0.001, "ds the grid stays 1.5 pt clear of the label")

    // Mirror chart.
    typealias Mirror = DSMirrorGeometry
    check(Mirror.size == CGSize(width: 276, height: 46) && Mirror.plotWidth + 28 == Mirror.size.width, "ds mirror chart 276 x 46, 28 pt gutter")
    check(DSRateReadout.size.width + 8 + Mirror.size.width == DSGrid.column && DSRateReadout.size.height == Mirror.size.height, "ds read-out and mirror chart fill the column")
    check(near(Mirror.center - Mirror.top, Mirror.bottom - Mirror.center), "ds mirror halves are equally tall")
    check(Mirror.ceiling([]) == nil && Mirror.ceiling([nil, nil]) == nil, "ds a mirror half without a sample has no scale")
    check(Mirror.ceiling([5 * mb]) == 5 * mb && Mirror.ceiling([nil, 310 * kb]) == 500 * kb
            && Mirror.hasEndDot([nil, 310 * kb]) && !Mirror.hasEndDot([310 * kb, nil]) && !Mirror.hasEndDot([]),
          "ds one reading is drawn: its scale and its now dot")
    check(Mirror.ceiling([100, 310 * kb]) == 500 * kb && Mirror.ceiling([0, 0]) == 10 * kb, "ds mirror half scales to its own peak")
    check(near(Mirror.yDownload(0, ceiling: mb), 23.5) && near(Mirror.yDownload(mb, ceiling: mb), 2.5) && near(Mirror.yDownload(2 * mb, ceiling: mb), 2.5), "ds download goes up")
    check(near(Mirror.yUpload(0, ceiling: mb), 23.5) && near(Mirror.yUpload(mb, ceiling: mb), 44.5) && near(Mirror.yUpload(mb / 2, ceiling: mb), 34), "ds upload goes down")
    check(Mirror.rates([-5, .nan, 7], capacity: 60) == [0, nil, 7], "ds a negative rate is drawn as zero, NaN is a gap")
    check(Mirror.spoken(download: [4.02 * mb, 2.41 * mb], upload: [310 * kb, 184 * kb])
          == "Download now 2.41 MB/s, peak 4.02 MB/s. Upload now 184 KB/s, peak 310 KB/s.", "ds mirror sentence")
    check(Mirror.spoken(download: [], upload: []) == "no readings yet", "ds mirror sentence without rates")
    check(DSRateReadout.spoken(download: 2.41 * mb, upload: nil) == "Download 2.41 MB/s" && DSRateReadout.spoken(download: nil, upload: nil) == "no readings yet",
          "ds rate read-out sentence")
    check(DSRateReadout.numberRight < DSRateReadout.unitLeft && DSRateReadout.unitLeft < DSRateReadout.size.width, "ds rate read-out fields are ordered")

    // Signed history.
    typealias Signed = DSSignedGeometry
    check(Signed.size == CGSize(width: 388, height: 62) && Signed.plotWidth + 30 == Signed.size.width,
          "ds signed history 388 x 62 with its time labels, 30 pt gutter")
    let topLabel: CGFloat = DSMono.exactWidth(of: "+30 W", size: DSSeriesText.gutterSize)
    check(Signed.size.width - topLabel - Signed.plotWidth >= 4, "ds the top label with its unit stays clear of the plot")
    check(near(Signed.zero - Signed.top, Signed.bottom - Signed.zero), "ds signed scale is symmetric")
    check(Signed.ceiling([]) == nil && Signed.ceiling([nil]) == nil && Signed.ceiling([5]) == 10,
          "ds signed history has a scale from its first reading")
    check(Signed.ceiling([-7, 18.6]) == 20 && Signed.ceiling([-7, 28]) == 30 && Signed.ceiling([-45, 3, nil]) == 60, "ds signed ceiling follows the largest magnitude")
    check(near(Signed.y(0, ceiling: 30), 26.5) && near(Signed.y(30, ceiling: 30), 3.5) && near(Signed.y(-30, ceiling: 30), 49.5), "ds charging is up, discharging down")
    check(near(Signed.y(60, ceiling: 30), 3.5) && near(Signed.y(-60, ceiling: 30), 49.5) && near(Signed.y(5, ceiling: 0), 26.5), "ds signed values clamp")
    check(Signed.spoken([-7, 18.6], window: "last 2 minutes") == "last 2 minutes: now charging at 18.6 watts, scale plus or minus 20 watts", "ds signed sentence while charging")
    check(Signed.spoken([3, -7.25], window: "last 2 minutes") == "last 2 minutes: now discharging at 7.2 watts, scale plus or minus 10 watts"
          || Signed.spoken([3, -7.25], window: "last 2 minutes") == "last 2 minutes: now discharging at 7.3 watts, scale plus or minus 10 watts", "ds signed sentence while discharging")
    check(Signed.spoken([3, 0], window: "last 2 minutes") == "last 2 minutes: now no flow, scale plus or minus 10 watts", "ds signed sentence at zero")
    check(Signed.spoken([3], window: "last 2 minutes") == "last 2 minutes: now charging at 3.0 watts, scale plus or minus 10 watts"
            && Signed.spoken([nil], window: "last 2 minutes") == "last 2 minutes: no readings yet", "ds signed sentence from one reading")
    L10n.language = .simplifiedChinese
    check(Signed.spoken([-7, 18.6], window: DSStrings.lastTwoMinutes) == "最近 2 分钟：当前 充电 18.6 瓦，刻度 ±20 瓦", "ds zh signed sentence")
    check(Mirror.spoken(download: [4.02 * mb, 2.41 * mb], upload: []) == "下载 当前 2.41 MB/s，峰值 4.02 MB/s。", "ds zh mirror sentence")
    L10n.language = .english
}
