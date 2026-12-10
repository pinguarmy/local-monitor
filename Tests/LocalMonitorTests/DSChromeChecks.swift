import Foundation
import CoreGraphics

private func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.0001) -> Bool {
    abs(a - b) <= tolerance
}

/// Rules of the chrome primitives: ladders, tiles, header meta, "Top" lines and tabs.
@MainActor
func runDSChromeChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english

    // Ladders: 3 steps for pressure, 4 for thermal; one lit step is neutral, two warn, three
    // or more are critical; levels clamp to the ladder.
    check(DSLadderLevel.pressure(level: 1).steps == 3 && DSLadderLevel.thermal(level: 1).steps == 4, "ds ladder step counts")
    check(DSLadderLevel.pressure(level: 1).tone == .normal && DSLadderLevel.pressure(level: 1).litInk == .strong, "ds one step is neutral")
    check(DSLadderLevel.pressure(level: 2).tone == .warning && DSLadderLevel.pressure(level: 2).litInk == .warnFill, "ds two steps warn")
    check(DSLadderLevel.pressure(level: 3).tone == .critical && DSLadderLevel.thermal(level: 3).litInk == .crit, "ds three steps are critical")
    check(DSLadderLevel.thermal(level: 4).tone == .critical, "ds four steps are critical")
    check(DSLadderLevel.pressure(level: 0).tone == .normal && DSLadderLevel.pressure(level: 0).level == 0, "ds no lit step is allowed")
    check(DSLadderLevel.pressure(level: 9).level == 3 && DSLadderLevel.thermal(level: -2).level == 0, "ds ladder level clamps")
    check(DSLadderLevel(steps: 0, level: 1).steps == 1 && DSLadderLevel(steps: 99, level: 1).steps == 8, "ds ladder step count clamps")
    check(DSLadderLevel.pressure(level: 1).size == CGSize(width: 25, height: 4), "ds pressure ladder is 25 x 4")
    check(DSLadderLevel.thermal(level: 1).size == CGSize(width: 34, height: 4), "ds thermal ladder is 34 x 4")

    // Tiles flow left in rows of four; a missing tile is simply not in the array.
    let tiles = (1...5).map { DSTile(label: "T\($0)", value: .number("\($0)", unit: "u")) }
    check(DSTileRow.rows(tiles, perRow: 4).map { $0.count } == [3, 2], "ds five tiles wrap as 3 + 2, no orphan")
    let many = (1...9).map { DSTile(label: "T\($0)", value: .number("\($0)")) }
    check(DSTileRow.rows(Array(many.prefix(6)), perRow: 4).map { $0.count } == [3, 3]
          && DSTileRow.rows(Array(many.prefix(8)), perRow: 4).map { $0.count } == [4, 4]
          && DSTileRow.rows(many, perRow: 4).map { $0.count } == [3, 3, 3]
          && DSTileRow.rows(Array(many.prefix(4)), perRow: 4).map { $0.count } == [4], "ds tile rows are balanced")
    check(DSTileRow.rows(Array(tiles.prefix(3)), perRow: 4).map { $0.count } == [3], "ds three tiles stay on one row")
    check(DSTileRow.rows([], perRow: 4).isEmpty, "ds no tiles, no row")
    check(DSTileRow.rows(tiles, perRow: 0).map { $0.count } == [1, 1, 1, 1, 1], "ds tiles per row clamps to one")
    check(DSTileRow.rows(tiles, perRow: 4).flatMap { $0 } == tiles, "ds wrapping keeps the tile order")
    check(DSTileValue.number("4,563", unit: "mAh") == .reading([DSReadingPart(text: "4,563"), DSReadingPart(text: " mAh", isUnit: true)]),
          "ds tile number with unit")
    check(DSTileValue.number("214") == .reading([DSReadingPart(text: "214")]), "ds tile number without unit")
    // Tile values never shrink: the widest expected reading of each kind fits the value room.
    let uptime = DSTileValue.reading([DSReadingPart(text: "99"), DSReadingPart(text: "d ", isUnit: true), DSReadingPart(text: "23"),
                                      DSReadingPart(text: "h ", isUnit: true), DSReadingPart(text: "59"), DSReadingPart(text: "m", isUnit: true)])
    for value in [DSTileValue.number("12,480", unit: "mAh"), .number("100.0", unit: "°C"), uptime, .number("1,024", unit: "cycles")] {
        if let width = DSStatTile.valueWidth(value) {
            check(width <= DSStatTile.valueRoom, "ds tile value \(value.spoken) fits \(DSStatTile.valueRoom) pt (\(width))")
        } else {
            check(false, "ds tile reading has a width: \(value.spoken)")
        }
    }
    check(DSStatTile.valueRoom == 84 && DSStatTile.valueWidth(.word("Off")) == nil, "ds tile value room; words are not mono")
    check(DSTileValue.number("4,563", unit: "mAh").spoken == "4,563 mAh" && DSTileValue.word("Off").spoken == "Off"
            && DSTileValue.ladder(.thermal(level: 1), word: "Nominal").spoken == "Nominal", "ds tile spoken values")

    // Header meta: an item carries its own separator, so dropping the item drops both.
    let pressure = DSMetaItem.level("pressure", .pressure(level: 1), word: "normal")
    let used = DSMetaItem(values: [.init(text: "5.71", strong: true), .init(text: "/ 8.00 GB")])
    check(pressure.spoken == "pressure normal" && used.spoken == "5.71 / 8.00 GB", "ds meta item sentences")
    check(DSMetaLine.spoken([pressure, used]) == "pressure normal, 5.71 / 8.00 GB", "ds meta line sentence")
    check(DSMetaLine.spoken([used]) == "5.71 / 8.00 GB" && DSMetaLine.spoken([]).isEmpty, "ds meta line without the missing item")
    check(DSMetaItem.reading("swap", "1.21 GB", strong: true) == DSMetaItem(key: "swap", values: [.init(text: "1.21 GB", strong: true)]),
          "ds meta reading")
    check(DSMetaItem.note("updated 14:32:08").values.isEmpty && DSMetaItem.note("updated 14:32:08").spoken == "updated 14:32:08", "ds meta note")
    // An optional leading symbol ("⚡ Charging"): drawn in its ink, never spoken (the word says it).
    let charging = DSMetaItem.symbolReading("bolt.fill", "Charging")
    check(charging.symbol == "bolt.fill" && charging.symbolInk == .accent && charging.key == nil && charging.spoken == "Charging",
          "ds meta item with a leading symbol reads its words only")
    check(DSMetaItem.reading("swap", "1.21 GB").symbol == nil && DSMetaLine.spoken([charging, used]) == "Charging, 5.71 / 8.00 GB",
          "ds meta symbol is optional and silent in the line")
    check(DSMetaLine.symbolGap >= 2 && DSMetaLine.symbolGap <= 4, "ds meta symbol gap")

    // "Top" items: CPU as one ink2 value, memory as number + unit letter; unreadable values drop the item.
    let gb = 1_073_741_824.0
    check(DSTopItem.cpu(name: "Xcode", percent: 84.26) == DSTopItem(name: "Xcode", number: "", unit: "84.3%", field: 6), "ds top CPU item")
    check(DSTopItem.memory(name: "Chrome", bytes: 1.02 * gb) == DSTopItem(name: "Chrome", number: "1.02", unit: "G", field: 5), "ds top memory item")
    check(DSTopItem.memory(name: "Music", bytes: 80 * 1_048_576) == DSTopItem(name: "Music", number: "80", unit: "M", field: 5), "ds top memory item in MB")
    // Fixed value fields: the widest usual value of each kind fits, so later items never move.
    check(DSTopItem.fieldCharacters(.cpu) == "100.0%".count && DSTopItem.fieldCharacters(.memory) == "1.02G".count, "ds top value field sizes")
    check(DSTopItem.fieldWidth(.cpu) >= DSMono.width(of: "100.0%", size: DSTextRole.meta.style.size, weight: DSTextRole.meta.style.weight)
          && DSTopItem.fieldWidth(.memory) < DSTopItem.fieldWidth(.cpu), "ds top value field widths")
    check(DSMono.width(characters: 4, size: 10) == DSMono.width(characters: 4, size: 10) && DSMono.width(characters: 4, size: 10) > 0
          && DSMono.width(characters: 0, size: 10) == 0 && DSMono.width(characters: 3, size: 10) < DSMono.width(characters: 4, size: 10),
          "ds mono field widths")
    let half = DSMono.width(characters: 7, size: 10.5)
    check(half * 2 == (half * 2).rounded(), "ds mono field widths sit on half points")
    check(DSTopItem.cpu(name: "x", percent: .nan) == nil && DSTopItem.memory(name: "x", bytes: -1) == nil, "ds top item without a reading")
    let top = [DSTopItem.cpu(name: "A", percent: 1), DSTopItem.cpu(name: "B", percent: 2), DSTopItem.cpu(name: "C", percent: 3),
               DSTopItem.cpu(name: "D", percent: 4)].compactMap { $0 }
    check(DSTopLine.spoken(top) == "A 1.0%, B 2.0%, C 3.0%", "ds top line reads three items")
    check(DSTopLine.slots == 3 && DSTopLine.nameValueGap < DSTopLine.slotGap && DSTopLine.keyGap <= DSTopLine.slotGap,
          "ds top line lays out three slots: a value sits with its name, apart from the next slot")
    L10n.language = .simplifiedChinese
    check(DSTopLine.spoken(Array(top.prefix(2))) == "A 1.0%，B 2.0%", "ds top line separator in zh")
    L10n.language = .english

    // Tabs: the label carries the live value; a tab without one reads its label only.
    check(DSTabCell.spoken(label: "Memory", value: "71%") == "Memory, 71%", "ds tab with value")
    check(DSTabCell.spoken(label: "Power", value: nil) == "Power", "ds tab without value")
    check(DSTabCell.valueFieldCharacters("7%") == 4 && DSTabCell.valueFieldCharacters("100%") == 4 && DSTabCell.valueFieldCharacters("3") == 2
          && DSTabCell.valueFieldCharacters("12") == 2, "ds tab value field: 4 characters for a percentage, 2 for a count")
    // Values of one item are two spaces apart; "/ 8.00 GB" continues its number with one.
    check(DSMetaLine.joiner(before: "1.87") == "  " && DSMetaLine.joiner(before: "/ 8.00 GB") == " ", "ds meta values are two spaces apart")

    // Readout line boxes are the ones the page budgets are counted with.
    check(DSReadout.Size.hero.lineHeight == 30 && DSReadout.Size.power.lineHeight == 40 && DSReadout.Size.device.lineHeight == 24,
          "ds readout line heights")
    check(DSReadout.Size.hero.role == .hero && DSReadout.Size.power.role == .heroPower && DSReadout.Size.device.role == .heroDevice,
          "ds readout roles")
    // The unit stands 2 pt off the number whatever the size's tracking (the mockups' 2-3 pt).
    check(DSReadout.unitGap == 2, "ds readout unit gap")
    for size in [DSReadout.Size.hero, .power, .device] {
        check(near(DSReadout.unitSpacing(size) + size.role.style.tracking, DSReadout.unitGap), "ds readout unit spacing \(size)")
    }
}
