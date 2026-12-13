import Foundation
import CoreGraphics

private func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.0001) -> Bool {
    abs(a - b) <= tolerance
}

/// The dot matrix, the heat strip and the power-flow schematic.
@MainActor
func runDSInstrumentChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english

    // Dot matrix: 46 x 5 dots on a 4 pt pitch.
    typealias Dots = DSDotMatrixLayout
    check(Dots.size == CGSize(width: 186, height: 20), "ds dot matrix is 186 x 20")
    check(CGFloat(Dots.columns) * Dots.pitch + 2 == Dots.size.width && CGFloat(Dots.rows) * Dots.pitch == Dots.size.height, "ds dot pitch fills the matrix")
    check(Dots.center(column: 0, row: 0) == CGPoint(x: 3, y: 18) && Dots.center(column: 45, row: 4) == CGPoint(x: 183, y: 2), "ds first and last dot centres")
    check(Dots.center(column: 45, row: 0).x + Dots.radius <= Dots.size.width && Dots.center(column: 0, row: 4).y - Dots.radius >= 0, "ds dots stay inside")
    check(Dots.ceiling([3, 12, nil]) == 25 && Dots.ceiling([3, 31]) == 50 && Dots.ceiling([80]) == 100 && Dots.ceiling([]) == 25, "ds matrix ceiling 25 / 50 / 100")
    check(Dots.litRows(value: 0, ceiling: 25) == 0 && Dots.litRows(value: nil, ceiling: 25) == 0 && Dots.litRows(value: .nan, ceiling: 25) == 0, "ds nothing lit for zero or missing")
    check(Dots.litRows(value: 0.1, ceiling: 100) == 1 && Dots.litRows(value: 9, ceiling: 100) == 1, "ds any load lights at least one row")
    check(Dots.litRows(value: 12, ceiling: 25) == 2 && Dots.litRows(value: 25, ceiling: 25) == 5 && Dots.litRows(value: 30, ceiling: 25) == 5, "ds lit rows round and cap at 5")
    check(Dots.litRows(value: 1e308, ceiling: 1e-300) == 5 && Dots.litRows(value: .infinity, ceiling: 25) == 0
          && Dots.litRows(value: 5, ceiling: .nan) == 0, "ds lit rows survive huge and non-finite inputs")
    check(Dots.litRows(value: 50, ceiling: 100) == 3 && Dots.litRows(value: 10, ceiling: 100) == 1 && Dots.litRows(value: 5, ceiling: 0) == 0, "ds lit rows at half steps")
    let lit = Dots.lit([10, nil, 50])
    check(lit.count == 46 && Array(lit.suffix(3)) == [1, 0, 5] && lit.prefix(43).allSatisfy { $0 == 0 }, "ds short window is right-aligned in the matrix")
    let long: [Double?] = (0..<60).map { Double($0) }
    check(Dots.window(long).count == 46 && Dots.window(long).first == 14 && Dots.window([150, -3]) == [100, 0], "ds matrix uses the newest 46, clamped")
    check(Dots.ceiling(long) == 100 && Dots.ceiling([90] + [Double?](repeating: 4, count: 46)) == 25, "ds ceiling follows the visible window only")
    check(Dots.spoken([12, 31, 12], window: "last 2 minutes") == "last 2 minutes: now 12%, maximum 31%, scale 0 to 50%", "ds matrix sentence")
    check(Dots.spoken([], window: "last 2 minutes") == "last 2 minutes: no readings yet", "ds matrix sentence without samples")

    // Heat strip.
    typealias Heat = DSHeatStripLayout
    let row: [Double?] = [10, 20, 30]
    let m2 = Heat.make(performance: [row, row, row, row], efficiency: [row, row, row, row])
    check(m2.groups.count == 2 && m2.groups[0].map { $0.label } == ["P1", "P2", "P3", "P4"] && m2.groups[1].map { $0.label } == ["E1", "E2", "E3", "E4"],
          "ds heat rows: P group then E group")
    check(m2.rowPitch == 10 && m2.cellHeight == 8 && m2.size == CGSize(width: 388, height: 83), "ds 4P+4E heat strip is 388 x 83")
    check(near(m2.rowTop(group: 0, row: 3), 30) && near(m2.rowTop(group: 1, row: 0), 45), "ds clusters are 5 pt further apart")
    check(near(m2.cellX(index: 59, count: 60), 347.5) && near(m2.cellX(index: 0, count: 60), 23) && near(m2.cellX(index: 2, count: 3), 347.5),
          "ds heat cells: 5.5 pt pitch, newest on the right")
    check(m2.cellX(index: 59, count: 60) + Heat.cellWidth + 6 + 30 <= Heat.width, "ds heat strip leaves room for the value column")
    check(m2.groups[0][0].current == 30 && DSHeatRow(label: "P1", samples: [1, nil]).current == nil, "ds current value is the newest sample")
    let unsplit = Heat.make(performance: [], efficiency: [], other: [row, row, row, row, row, row])
    check(unsplit.groups.count == 1 && unsplit.groups[0].map { $0.label } == ["C1", "C2", "C3", "C4", "C5", "C6"] && unsplit.size.height == 58,
          "ds heat strip without a P/E split is one group")
    let single = Heat.make(performance: [row, row], efficiency: [])
    check(single.groups.count == 1 && single.groups[0].map { $0.label } == ["P1", "P2"], "ds one cluster keeps its labels and has no gap")
    let compact = Heat.make(performance: [[Double?]](repeating: row, count: 10), efficiency: [[Double?]](repeating: row, count: 4))
    check(compact.rowPitch == 8 && compact.cellHeight == 6.5 && near(compact.size.height, 115.5), "ds more than 10 heat rows are 8 pt apart")
    check(Heat.make(performance: [[Double?]](repeating: row, count: 6), efficiency: [[Double?]](repeating: row, count: 4)).rowPitch == 10, "ds exactly 10 rows keep 10 pt")
    let big = Heat.make(performance: [[Double?]](repeating: [40, 60], count: 16), efficiency: [[Double?]](repeating: [10], count: 8))
    check(big.groups.count == 1 && big.groups[0].map { $0.label } == ["P", "E"] && big.groups[0][0].samples == [40, 60] && big.groups[0][1].samples == [10],
          "ds more than 16 cores become one mean row per cluster")
    check(big.size.height == 18 && big.rowPitch == 10, "ds cluster rows keep the normal pitch")
    check(Heat.mean([[10, 20, 30], [nil, 40]]) == [10, 20, 35] && Heat.mean([[nil], [nil]]) == [nil] && Heat.mean([]).isEmpty, "ds mean aligns rows at the newest sample")
    let dirty = Heat.make(performance: [[150, .nan, -4]], efficiency: [])
    check(dirty.groups[0][0].samples == [100, nil, 0], "ds heat loads are clamped, NaN is a gap")
    let trimmed = Heat.make(performance: [(0..<70).map { Double($0) }], efficiency: [], capacity: 60)
    check(trimmed.groups[0][0].samples.count == 60 && trimmed.groups[0][0].samples.first == 10, "ds heat rows keep the newest 60")
    let empty = Heat.make(performance: [], efficiency: [])
    check(empty.rowCount == 0 && empty.size == .zero, "ds no cores, no heat strip")
    check(Heat.step(percent: nil) == nil && Heat.step(percent: .nan) == nil, "ds a missing sample has no step")
    check(Heat.step(percent: 0) == 0 && Heat.step(percent: 12.4) == 0 && Heat.step(percent: 12.5) == 1 && Heat.step(percent: 50) == 4, "ds heat steps of 12.5 %")
    check(Heat.step(percent: 87.4) == 6 && Heat.step(percent: 87.5) == 7 && Heat.step(percent: 100) == 7 && Heat.step(percent: 400) == 7 && Heat.step(percent: -1) == 0,
          "ds heat steps at the top and outside")
    var rising = true
    for dark in [false, true] {
        for step in 1..<Heat.steps where Heat.opacity(step: step, dark: dark) <= Heat.opacity(step: step - 1, dark: dark) { rising = false }
    }
    for palette in [DSPalette.light, DSPalette.dark, DSPalette(isDark: false, increasedContrast: true), DSPalette(isDark: true, increasedContrast: true)] {
        check(Heat.rgb(step: 1, palette: palette).contrast(against: palette.track) >= 1.4,
              "ds the first heat step stands off the track (dark \(palette.isDark), contrast \(palette.increasedContrast))")
    }
    check(Heat.step(percent: 1e300) == 7 && Heat.step(percent: -1e300) == 0 && Heat.step(percent: .infinity) == nil
          && Heat.step(percent: .nan) == nil, "ds heat step survives huge and non-finite inputs")
    check(rising && Heat.opacity(step: 0) == 0 && Heat.opacity(step: 7) == 1 && Heat.opacity(step: 99) == 1, "ds heat opacity rises from track to full accent")
    for palette in [DSPalette.light, DSPalette.dark] {
        check(Heat.rgb(step: 0, palette: palette) == palette.track && Heat.rgb(step: 7, palette: palette) == palette.accent,
              "ds heat ends are the track and the accent (\(palette.isDark ? "dark" : "light"))")
        var distinct = true
        for step in 1..<Heat.steps where Heat.rgb(step: step, palette: palette).contrast(against: Heat.rgb(step: step - 1, palette: palette)) < 1.04 {
            distinct = false
        }
        check(distinct, "ds neighbouring heat steps differ (\(palette.isDark ? "dark" : "light"))")
    }
    let spokenHeat = Heat.make(performance: [[5, 41], [35]], efficiency: [[22], [nil]])
    check(spokenHeat.spoken == "Performance cores: 41, 35 percent. Efficiency cores: 22 percent.", "ds heat sentence reads the newest loads")
    check(empty.spoken == "no readings yet", "ds heat sentence without rows")
    L10n.language = .simplifiedChinese
    check(spokenHeat.spoken == "性能核心：41，35%。能效核心：22%。", "ds zh heat sentence")
    L10n.language = .english

    // Power flow: which form the readings make.
    typealias Flow = DSPowerFlowForm
    let adapter = DSPowerNode(kind: .adapter, watts: 67)
    let system = DSPowerNode(kind: .system, watts: 14.2)
    let battery = DSPowerNode(kind: .battery, watts: 18.6)
    check(Flow.make(adapterMaxWatts: 67, systemWatts: 14.2, batteryWatts: 18.6, onBattery: false) == .adapter(adapter: adapter, system: system, battery: battery),
          "ds flow: adapter to system and battery")
    check(Flow.make(adapterMaxWatts: 67, systemWatts: 14.2, batteryWatts: 18.6, onBattery: true) == .battery(battery: battery, system: system),
          "ds flow: on battery the adapter is ignored")
    check(Flow.make(adapterMaxWatts: nil, systemWatts: 11.8, batteryWatts: -11.8, onBattery: true)
          == .battery(battery: DSPowerNode(kind: .battery, watts: -11.8), system: DSPowerNode(kind: .system, watts: 11.8)), "ds flow: battery to system")
    check(Flow.make(adapterMaxWatts: 67, systemWatts: nil, batteryWatts: 18.6, onBattery: false) == .adapter(adapter: adapter, system: nil, battery: battery),
          "ds flow: a missing consumer is not drawn")
    check(Flow.make(adapterMaxWatts: 67, systemWatts: 14.2, batteryWatts: nil, onBattery: false) == .adapter(adapter: adapter, system: system, battery: nil),
          "ds flow: adapter to system only")
    check(Flow.make(adapterMaxWatts: nil, systemWatts: 14.2, batteryWatts: 18.6, onBattery: false) == .tiles([system, battery]), "ds flow: consumers without their source are tiles")
    check(Flow.make(adapterMaxWatts: 67, systemWatts: nil, batteryWatts: nil, onBattery: false) == .tiles([adapter]), "ds flow: one node left is a tile")
    check(Flow.make(adapterMaxWatts: nil, systemWatts: nil, batteryWatts: 18.6, onBattery: true) == .tiles([battery]), "ds flow: battery alone is a tile")
    check(Flow.make(adapterMaxWatts: 0, systemWatts: 5, batteryWatts: nil, onBattery: false) == .tiles([DSPowerNode(kind: .system, watts: 5)]), "ds flow: a 0 W adapter is no adapter")
    check(Flow.make(adapterMaxWatts: nil, systemWatts: nil, batteryWatts: nil, onBattery: false) == .none
          && Flow.make(adapterMaxWatts: nil, systemWatts: nil, batteryWatts: nil, onBattery: true) == .none, "ds flow: no reading, no schematic")
    check(Flow.make(adapterMaxWatts: .nan, systemWatts: -3, batteryWatts: .infinity, onBattery: false) == .none, "ds flow: invalid readings are no readings")
    check(DSPowerBranch.of(batteryWatts: 18.6) == .charging && DSPowerBranch.of(batteryWatts: -9.2) == .discharging, "ds branch follows the sign")
    check(DSPowerBranch.of(batteryWatts: 0.04) == .idle && DSPowerBranch.of(batteryWatts: -0.04) == .idle, "ds branch is idle around zero")
    check(adapter.parts == [DSReadingPart(text: "67"), DSReadingPart(text: " W max", isUnit: true)], "ds adapter value: 67 W max")
    check(system.parts.map { $0.text } == ["14.2", " W"] && battery.parts.map { $0.text } == ["+18.6", " W"], "ds system and battery values")
    check(DSPowerNode(kind: .battery, watts: -11.8).parts[0].text == "\u{2212}11.8" && DSPowerNode(kind: .battery, watts: 0).parts[0].text == "0.0", "ds battery value is signed")
    check(adapter.label == "Adapter" && system.label == "System" && battery.label == "Battery", "ds node labels")
    let delivering = DSPowerNode(kind: .adapter, watts: 67, inputWatts: 32.8)
    check(delivering.parts == [DSReadingPart(text: "32.8"), DSReadingPart(text: " of 67 W", isUnit: true)],
          "ds adapter value: what it delivers of its rating")
    check(DSPowerNode(kind: .adapter, watts: 140, inputWatts: 96.3).parts.map { $0.text } == ["96", " of 140 W"]
            && DSPowerNode(kind: .adapter, watts: 96, inputWatts: 99.96).parts.map { $0.text } == ["100", " of 96 W"],
          "ds a three-digit rating or input drops the input's decimal")
    let decimal: CGFloat = DSMono.width(characters: 4, role: .value) + DSMono.width(characters: 8, role: .unit)
    let whole: CGFloat = DSMono.width(characters: 3, role: .value) + DSMono.width(characters: 9, role: .unit)
    check(DSPowerFlowGeometry.inset + max(decimal, whole) <= DSPowerFlowGeometry.source.maxX - 8,
          "ds the widest adapter line keeps clear of its box (\(max(decimal, whole)))")
    check(DSPowerNode(kind: .battery, watts: -11.8).sourceParts.map { $0.text } == ["11.8", " W"]
            && system.sourceParts == system.parts, "ds the source box has no sign: the arrow gives the direction")
    check(Flow.make(adapterMaxWatts: 67, adapterInputWatts: 32.8, systemWatts: 14.2, batteryWatts: 18.6, onBattery: false)
            == .adapter(adapter: delivering, system: system, battery: battery)
            && Flow.make(adapterMaxWatts: 67, adapterInputWatts: 32.8, systemWatts: 14.2, batteryWatts: 18.6, onBattery: false).spoken
            == "Adapter delivers 32.8 of its 67 watts. System draws 14.2 watts. Battery charges at 18.6 watts.",
          "ds flow with the adapter's input")
    check(Flow.make(adapterMaxWatts: 67, systemWatts: 14.2, batteryWatts: 18.6, onBattery: false).spoken
          == "Adapter rated 67 watts. System draws 14.2 watts. Battery charges at 18.6 watts.", "ds flow sentence on the adapter")
    check(Flow.make(adapterMaxWatts: nil, systemWatts: 11.8, batteryWatts: -11.8, onBattery: true).spoken
          == "On battery. Battery supplies 11.8 watts. System draws 11.8 watts.", "ds flow sentence on battery")
    check(Flow.make(adapterMaxWatts: 96, systemWatts: nil, batteryWatts: 0, onBattery: false).spoken
          == "Adapter rated 96 watts. Battery neither charges nor discharges.", "ds flow sentence with an idle battery")
    check(Flow.none.spoken.isEmpty, "ds no flow, no sentence")
    L10n.language = .simplifiedChinese
    check(adapter.parts.map { $0.text } == ["最高 ", "67", " W"] && adapter.label == "适配器", "ds zh adapter value")
    check(delivering.parts.map { $0.text } == ["32.8", " / 67 W"], "ds zh adapter input against its rating")
    check(Flow.make(adapterMaxWatts: nil, systemWatts: 11.8, batteryWatts: -11.8, onBattery: true).spoken
          == "使用电池供电。电池供电 11.8 瓦。系统耗电 11.8 瓦。", "ds zh flow sentence")
    L10n.language = .english

    typealias FlowGeometry = DSPowerFlowGeometry
    check(FlowGeometry.size == CGSize(width: 388, height: 58), "ds flow schematic is 388 x 58")
    check(FlowGeometry.source.size == CGSize(width: 104, height: 40) && FlowGeometry.upper.size == CGSize(width: 214, height: 26), "ds flow node sizes")
    check(FlowGeometry.upper.maxX == 388 && FlowGeometry.lower.maxX == 388 && FlowGeometry.lower.maxY <= FlowGeometry.size.height, "ds flow nodes stay inside")
    check(FlowGeometry.lower.minY - FlowGeometry.upper.maxY == 5, "ds consumer nodes are 5 pt apart")
    check(FlowGeometry.single.midY == FlowGeometry.source.midY, "ds a single consumer sits on the source's centre line")
    check(FlowGeometry.single.height == FlowGeometry.source.height && FlowGeometry.single.minY == FlowGeometry.source.minY,
          "ds a single consumer is as tall as the source")
    check(FlowGeometry.source.maxX < FlowGeometry.junctionX && FlowGeometry.junctionX + FlowGeometry.arrow.width < FlowGeometry.upper.minX, "ds junction lies between the nodes")
    check(FlowGeometry.upper.midY < FlowGeometry.source.midY && FlowGeometry.source.midY < FlowGeometry.lower.midY, "ds the trunk meets the junction between the branches")
    check(FlowGeometry.reversedTipX(from: FlowGeometry.junctionX) == FlowGeometry.junctionX + FlowGeometry.wireWidth / 2
          && FlowGeometry.reversedTipX(from: FlowGeometry.junctionX) == 136.625, "ds a reversed arrow's tip sits on the junction wire")
}
