import Foundation
import AppKit
import BatteryCore
import SystemCore

// Checks for the fixes of the review findings on what the pages draw: the bucket's broken bar,
// the Top line's widths, the accessory row's name room, the treemap's remainder, the charging
// bolt, the activity line and GPU caption, the expanded row's power, row actions, the fine bar
// pitch and the menu bar labels at 1x.

@MainActor
func runReviewLayoutChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    runBucketBarChecks(check)
    runTopLineWidthChecks(check)
    runAccessoryRoomChecks(check)
    runPageCopyFixChecks(check)
    runExpandedRowChecks(check)
    runSmallDrawingFixChecks(check)
    L10n.language = .english
}

private let mebibyte = 1_048_576.0

// MARK: - Bucket bar

@MainActor
private func runBucketBarChecks(_ check: (Bool, String) -> Void) {
    // Eight apps of 368…200 MB and 400 helpers of 10 MB: the bucket (4 GB) is 11x the largest row.
    let listed = (0..<8).map { index in
        DSProcessApp(id: "app:list.\(index)", name: "App \(index)", processCount: 1, cpuPercent: 1,
                     memoryBytes: Double(368 - index * 21) * mebibyte)
    }
    let helpers = (0..<400).map { index in
        DSProcessApp(id: "exe:helper\(index)", name: "helper\(index)", processCount: 1, cpuPercent: 0,
                     memoryBytes: 10 * mebibyte)
    }
    let content = MemoryPageModel.table(apps: listed + helpers, state: DSProcessListState(), unreadableCount: 0)
    guard let first = content.rows.first, let other = content.other else {
        check(false, "the table has rows and a bucket")
        return
    }
    let appFill = DSProcessColumns.barFill(fraction: first.barFraction, overflows: first.barOverflows)
    let bucketFill = DSProcessColumns.barFill(fraction: other.barFraction, overflows: other.barOverflows)
    check(other.barOverflows && !content.rows.contains { $0.barOverflows },
          "a bucket beyond the largest app is marked off the scale; app rows never are")
    check(appFill == DSProcessColumns.barWidth && bucketFill == DSProcessColumns.barWidth - DSProcessColumns.breakGap
            && bucketFill != appFill, "a clamped bucket bar is never drawn as long as the largest app's")
    let tick = DSProcessColumns.breakTick(bar: CGRect(x: 0, y: 0, width: DSProcessColumns.barWidth, height: 4)).boundingRect
    check(tick.minX >= DSProcessColumns.barWidth - DSProcessColumns.breakGap && tick.maxX <= DSProcessColumns.barWidth
            && tick.height > 4, "the break tick crosses the cut, a little taller than the bar")
    // A bucket smaller than the largest app is an ordinary bar.
    let few = listed + (0..<3).map { index in
        DSProcessApp(id: "exe:small\(index)", name: "small\(index)", processCount: 1, memoryBytes: 10 * mebibyte)
    }
    let small = MemoryPageModel.table(apps: few, state: DSProcessListState(), unreadableCount: 0)
    check(small.other?.barOverflows == false && small.other?.barFraction.map { $0 < 1 } == true,
          "a bucket within the scale keeps a plain proportional bar")
}

// MARK: - Top line

@MainActor
private func runTopLineWidthChecks(_ check: (Bool, String) -> Void) {
    // Fits: every item keeps its width and they flow at 16 pt.
    check(DSTopLine.widths(natural: [80, 60, 50], available: 300) == [80, 60, 50], "top items that fit keep their widths")
    // Too wide: the short item keeps its width, the long ones share what is left.
    let tight = DSTopLine.widths(natural: [140, 120, 50], available: 300)
    check(tight[2] == 50 && abs(tight[0] - 109) < 0.01 && abs(tight[1] - 109) < 0.01
            && abs(tight.reduce(0, +) + 32 - 300) < 0.01, "a short item's spare room goes to the long names")
    let uneven = DSTopLine.widths(natural: [200, 100, 40], available: 300)
    check(uneven[2] == 40 && uneven[1] == 100 && abs(uneven[0] - 128) < 0.01, "only the longest name is cut")
    check(DSTopLine.widths(natural: [], available: 300).isEmpty && DSTopLine.widths(natural: [500], available: 300) == [300]
            && DSTopLine.widths(natural: [10, 10], available: 0).allSatisfy { $0 == 0 }, "top widths edge cases")
    // On the real column, three typical items fit without cutting "Google Chrome".
    let style = DSTextRole.nameSmall.style
    let value = DSTextRole.meta.style
    let natural = [("Google Chrome", "38.6%"), ("Safari", "9.2%"), ("Mail", "1.1%")].map { name, number in
        style.width(of: name) + DSTopLine.nameValueGap + value.width(of: number)
    }
    let key = DSTextRole.tileLabel.style.width(of: DSStrings.top)
    let room = DSGrid.column - key - DSTopLine.keyGap - DSTopLine.chevronRoom
    check(DSTopLine.widths(natural: natural, available: room) == natural, "Google Chrome fits the Top line in full")
}

// MARK: - Accessory rows

@MainActor
private func runAccessoryRoomChecks(_ check: (Bool, String) -> Void) {
    let threeKeyed = [DSGaugeReading(key: "L", percent: 80), DSGaugeReading(key: "R", percent: 85), DSGaugeReading(key: "C", percent: 62)]
    let room = DSAccessoryRow.nameRoom(gauges: threeKeyed)
    let kinds = ["airpods", "headphones", "chargingcase", "speaker", "keyboard", "mouse", "trackpad", "gamecontroller", "other"]
    for language in [AppLanguage.english, .simplifiedChinese] {
        L10n.language = language
        let widest = kinds.map { DSTextRole.name.style.width(of: L10n.accessoryKind($0)) }.max() ?? 0
        check(widest.rounded(.up) <= room,
              "every accessory kind fits beside three keyed gauges (\(language.rawValue): \(widest) of \(room) pt)")
    }
    L10n.language = .english
    check(room >= 88 && DSAccessoryRow.nameRoom(gauges: []) == DSGrid.column - DSAccessoryRow.nameGap,
          "the name keeps about 90 pt beside three gauges")
}

// MARK: - Page copy

@MainActor
private func runPageCopyFixChecks(_ check: (Bool, String) -> Void) {
    // Charging leads with the accent bolt; other states are plain.
    let charging = PowerPageModel.make(battery: PreviewFixtures.battery, history: MetricHistory(capacity: 4),
                                       historyInterval: 5, systemPower: nil)
    check(charging.charge?.meta.first?.symbol == "bolt.fill" && charging.charge?.meta.first?.symbolInk == .accent
            && charging.charge?.meta.first?.values.first?.strong == true, "a charging battery says so with the accent bolt")
    let onBattery = BatterySnapshot(isPresent: true, percentage: 60, powerSource: "Battery Power", isCharging: false)
    let discharging = PowerPageModel.make(battery: onBattery, history: MetricHistory(capacity: 4), historyInterval: 5,
                                          systemPower: nil)
    check(discharging.charge?.meta.first?.symbol == nil && discharging.charge?.meta.first?.values.isEmpty == false,
          "a battery that is not charging has no bolt")

    // Activity: the group keys are English only; compression appears when it is not zero.
    let activity = MemoryActivity(pageInsPerSecond: 12, pageOutsPerSecond: 0, swapInsPerSecond: 0.4, swapOutsPerSecond: 1.2,
                                  compressionsPerSecond: 120, decompressionsPerSecond: 0, intervalSeconds: 2)
    let english = MemoryPageModel.activity(activity)
    check(english.map { $0.key } == ["swap", "pages", "compress"]
            && english.map { $0.values.map { $0.text } } == [["in 0.4/s", "out 1.2/s"], ["in 12/s"], ["120/s"]],
          "activity en: swap in … out … · pages in … · compress …")
    L10n.language = .simplifiedChinese
    let chinese = MemoryPageModel.activity(activity)
    check(chinese.map { $0.key } == [nil, nil, "压缩"] && chinese.first?.values.map { $0.text } == ["换入 0.4/s", "换出 1.2/s"],
          "activity zh: no repeated group key (换入 0.4/s 换出 1.2/s · 页入 12/s)")
    check(L10n.byKindNote.hasPrefix("GB") && L10n.socTemperatureTile == "芯片" && L10n.ssdTemperatureTile == "SSD"
            && L10n.socAndSSDTile == "芯片 · SSD", "zh: By kind names its unit; the SoC and SSD tiles are a matched pair")
    L10n.language = .english
    check(L10n.byKindNote.hasPrefix("GB"), "By kind names its unit")
    let still = MemoryActivity(pageInsPerSecond: 12, pageOutsPerSecond: 0, swapInsPerSecond: 0, swapOutsPerSecond: 0,
                               compressionsPerSecond: 0, decompressionsPerSecond: 0, intervalSeconds: 2)
    check(MemoryPageModel.activity(still).map { $0.key } == ["pages"], "no compression item when nothing is compressed")
    let header = MemoryPageModel.make(snapshot: PreviewFixtures.system, history: PreviewFixtures.history, processes: nil).header
    check(header?.activity.first == .reading(L10n.compressionKey, "2.3×") && header?.activity.dropFirst().first == .reading(nil, "40 pages/s")
            && header?.activity.contains { $0.key == L10n.compressKey } == false,
          "the compression rate follows the ratio, named for what it counts (compression 2.3× · 40 pages/s)")
    let busy = MemoryActivity(pageInsPerSecond: 1_240, pageOutsPerSecond: 0, swapInsPerSecond: 0, swapOutsPerSecond: 0,
                              compressionsPerSecond: 12_480, decompressionsPerSecond: 0, intervalSeconds: 2)
    check(MemoryPageModel.activity(busy).map { $0.values.map { $0.text } } == [["in 1,240/s"], ["12,480/s"]]
            && MemoryPageModel.rateNumber(12_480) == "12,480" && MemoryPageModel.rateNumber(0.04) == nil,
          "activity rates group thousands")
    L10n.language = .simplifiedChinese
    let chineseHeader = MemoryPageModel.make(snapshot: PreviewFixtures.system, history: PreviewFixtures.history, processes: nil).header
    check(chineseHeader?.activity.dropFirst().first == .reading(nil, "40 页/秒"), "zh: the compression rate in pages per second")
    L10n.language = .english

    // GPU caption: the memory in use is named only when the driver reports it.
    let history = SystemHistory()
    let withMemory = SystemPageModel.gpu(GPUStats(name: "Apple M2", utilizationPercent: 12, coreCount: 10,
                                                  memoryInUseBytes: 1_299_227_607), history: history)
    check(withMemory?.caption == "10-core GPU · 1.21 GB in use", "the GPU caption names the memory in use, without the chip name the header already shows")
    let without = SystemPageModel.gpu(GPUStats(name: "Apple M2", utilizationPercent: 12, coreCount: 10), history: history)
    check(without?.caption == "Apple M2 · 10-core GPU", "without a memory reading the caption says nothing of it")
}

// MARK: - Expanded rows

@MainActor
private func runExpandedRowChecks(_ check: (Bool, String) -> Void) {
    let groups = [DSProcessGroup(id: "a", name: "A", count: 2, memoryBytes: 10), DSProcessGroup(id: "b", name: "B", memoryBytes: 5)]
    let app = DSProcessApp(id: "app:x", name: "X", processCount: 3, cpuPercent: 4, memoryBytes: 15, groups: groups, watts: 1.84)
    var state = DSProcessListState()
    check(DSProcessList.content(apps: [app], state: state).rows.first?.detail == nil, "a collapsed row has no power note")
    state.expanded = ["app:x"]
    check(DSProcessList.content(apps: [app], state: state).rows.first?.detail == "≈ 1.8 W energy",
          "an expanded row adds its energy estimate")
    var quiet = app
    quiet.watts = nil
    check(DSProcessList.content(apps: [quiet], state: state).rows.first?.detail == nil
            && DSStrings.approximatePower(0) == nil && DSStrings.approximatePower(.nan) == nil,
          "no power reading, no note")
    L10n.language = .simplifiedChinese
    check(DSProcessList.content(apps: [app], state: state).rows.first?.detail == "能耗约 1.8 W", "the power note in zh")
    check(DSStrings.disclosureAction(isExpanded: false) == "展开" && DSStrings.disclosureAction(isExpanded: true) == "收起",
          "row actions in zh")
    L10n.language = .english
    check(DSStrings.disclosureAction(isExpanded: false) == "Expand" && DSStrings.disclosureAction(isExpanded: true) == "Collapse",
          "a row's action is named by what it does")

    // A click selects an app row and toggles it.
    let page = MemoryPageState()
    let row = DSProcessRow(id: "app:x", kind: .app, toggleID: "app:x", name: "X", isExpandable: true)
    page.tap(row)
    check(page.selectedID == "app:x" && page.list.expanded.contains("app:x"), "a click selects the app and expands it")
    page.tap(DSProcessRow(id: DSProcessList.otherID, kind: .other, toggleID: DSProcessList.otherID, name: "Others"))
    check(page.selectedID == "app:x" && page.list.showsMore, "a click on the bucket opens it and keeps the selection")
}

// MARK: - Small drawing fixes

@MainActor
private func runSmallDrawingFixChecks(_ check: (Bool, String) -> Void) {
    // Fine bars: an exact 4 pt pitch, so every cell edge is on a whole point.
    for width in [CGFloat(188), 388] {
        let segments = DSFineBar.metrics(.disk(width: width)).segments
        let whole = (0..<segments.count).allSatisfy { index in
            let cell = segments.cell(index)
            return cell.x == CGFloat(index * 4) && cell.width == 3
        }
        check(segments.pitch == 4 && segments.width == CGFloat(segments.count * 4 - 1) && segments.width <= width && whole,
              "the \(Int(width)) pt fine bar has 3 pt cells on a 4 pt pitch")
    }
    // Menu bar: at 1x the Latin labels, in every language.
    check(DSMenuBarDualLine.drawnLabels(["CPU", "内存"], scale: 1) == ["CPU", "MEM"]
            && DSMenuBarDualLine.drawnLabels(["CPU", "内存"], scale: 2) == ["CPU", "内存"]
            && DSMenuBarDualLine.drawnLabels(["CPU", "MEM"], scale: 1) == ["CPU", "MEM"], "menu bar labels at 1x are Latin")
    L10n.language = .simplifiedChinese
    let zh = DSMenuBarDualLine(cpuPercent: 23, memoryPercent: 71)
    check(zh.size.width >= DSMenuBarDualLine.width(labels: DSMenuBarDualLine.latinLabels), "the zh item is wide enough for MEM")
    L10n.language = .english
    // Map remainder: "Other" when it fits, else the key (nil), never "Other…".
    let sevenPerCharacter: (String) -> CGFloat = { CGFloat($0.count * 7) }
    typealias L = DSTreemapLabels
    check(L.shortName("Other apps", isOther: true, room: 40, width: sevenPerCharacter) == "Other",
          "a narrow remainder tile says Other")
    check(L.shortName("Other apps", isOther: true, room: 30, width: sevenPerCharacter) == nil
            && L.plan(cell: CGSize(width: 42, height: 60), nameWidth: 70, truncatedWidth: nil, keyWidth: 7,
                      sizeWidth: 40, shareWidth: 30) == DSTreemapLabelPlan.keyOnly,
          "a remainder tile too narrow for Other shows its key")
    check(L.shortName("Other", isOther: true, room: 30, width: sevenPerCharacter) == nil, "Other is not cut")
    check(L.shortName("Visual Studio Code", isOther: false, room: 60, width: sevenPerCharacter) == "Visual…",
          "an app tile still cuts its name")
}
