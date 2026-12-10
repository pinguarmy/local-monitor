import Foundation
import CoreGraphics
import SwiftUI

private let megabyte = 1_048_576.0

private func app(_ id: String, _ megabytes: Double?, _ cpu: Double?, name: String? = nil, count: Int? = nil,
                 groups: [DSProcessGroup] = []) -> DSProcessApp {
    DSProcessApp(id: id, name: name ?? id, processCount: count, cpuPercent: cpu,
                 memoryBytes: megabytes.map { $0 * megabyte }, groups: groups)
}

private func ids(_ apps: [DSProcessApp]) -> [String] {
    apps.map { $0.id }
}

private func near(_ a: Double?, _ b: Double, _ tolerance: Double = 0.0000001) -> Bool {
    guard let a else { return false }
    return abs(a - b) <= tolerance
}

private func nearPoints(_ a: CGFloat, _ b: CGFloat) -> Bool {
    abs(a - b) <= 0.0001
}

/// The list model of the per-app table: sorting, expansion, the frozen order and the rows.
@MainActor
func runDSTableChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    typealias List = DSProcessList

    // MARK: Sorting

    let memoryDown = DSProcessSort()
    let memoryUp = DSProcessSort(key: .memory, ascending: true)
    let cpuDown = DSProcessSort(key: .cpu, ascending: false)
    let cpuUp = DSProcessSort(key: .cpu, ascending: true)
    let mixed = [app("a", 300, 5), app("b", 500, 1), app("c", 100, 90), app("d", nil, 50), app("e", 100, 90), app("f", 100, 2)]
    check(ids(List.sorted(mixed, by: memoryDown)) == ["b", "a", "c", "e", "f", "d"], "ds table sorts by memory, largest first")
    check(ids(List.sorted(mixed, by: memoryUp)) == ["c", "e", "f", "a", "b", "d"], "ds table sorts by memory, smallest first, unread last")
    check(ids(List.sorted(mixed, by: cpuDown)) == ["c", "e", "d", "a", "f", "b"], "ds table sorts by CPU, largest first")
    check(ids(List.sorted(mixed, by: cpuUp)) == ["b", "f", "a", "d", "c", "e"], "ds table sorts by CPU, smallest first")
    // The same data in any input order gives the same rows: ties never swap between samples.
    let reversed = Array(mixed.reversed())
    let rotated = Array(mixed[3...]) + Array(mixed[..<3])
    for sort in [memoryDown, memoryUp, cpuDown, cpuUp] {
        let expected = ids(List.sorted(mixed, by: sort))
        check(ids(List.sorted(reversed, by: sort)) == expected && ids(List.sorted(rotated, by: sort)) == expected,
              "ds table order does not depend on input order (\(sort.key), ascending \(sort.ascending))")
    }
    // A reading that is not a number counts as missing; missing rows order by the other column.
    let unread = [app("g", Double.nan, 1), app("d", nil, 50), app("a", 300, 5), app("h", Double.infinity, 80)]
    check(ids(List.sorted(unread, by: memoryDown)) == ["a", "h", "d", "g"], "ds table puts unread memory last, by CPU")
    check(ids(List.sorted(unread, by: memoryUp)) == ["a", "h", "d", "g"], "ds table keeps unread memory last when ascending")
    // Equal values: name without regard to case, then the name itself, then the id.
    let named = [app("3", 10, 0, name: "beta"), app("2", 10, 0, name: "Alpha"), app("1", 10, 0, name: "beta"), app("0", 10, 0, name: "Beta")]
    check(ids(List.sorted(named, by: memoryDown)) == ["2", "0", "1", "3"], "ds table breaks ties by name, then id")
    check(ids(List.sorted(named, by: cpuUp)) == ["2", "0", "1", "3"], "ds table breaks ties the same way when ascending")
    check(List.sorted([], by: memoryDown).isEmpty, "ds table sorts nothing to nothing")

    // Header clicks.
    check(memoryDown.clicking(.memory) == memoryUp, "ds header click on the active column reverses it")
    check(memoryUp.clicking(.memory) == memoryDown, "ds second header click restores largest first")
    check(memoryDown.clicking(.cpu) == cpuDown, "ds header click on another column sorts it largest first")
    check(memoryUp.clicking(.cpu) == cpuDown, "ds a new column never starts ascending")
    check(DSProcessHeaderRow.spokenState(.memory, sort: memoryDown) == "sorted, largest first"
          && DSProcessHeaderRow.spokenState(.memory, sort: memoryUp) == "sorted, smallest first"
          && DSProcessHeaderRow.spokenState(.cpu, sort: memoryDown) == "not sorted", "ds header states are spoken")
    // A sorted label and its chevron stay together inside the column where they fit, and move
    // right only as far as needed to keep 6 pt from the label before them.
    typealias Header = DSProcessHeaderRow
    check(Header.overhang(labelWidth: 27, column: 46) == 0 && Header.overhang(labelWidth: 35, column: 46) == 8
          && Header.overhang(labelWidth: 45, column: 64) == 0 && Header.overhang(labelWidth: .nan, column: 46) == 0, "ds header chevron overhang")
    for language in [AppLanguage.english, .simplifiedChinese] {
        L10n.language = language
        let style = DSTextRole.tileLabel.style
        let cpu = style.width(of: DSStrings.columnCPU)
        let memory = style.width(of: DSStrings.columnMemory)
        let hang = Header.overhang(labelWidth: cpu, column: DSProcessColumns.cpu)
        // Room left between the CPU chevron and the right-aligned Memory label.
        let toMemory = DSProcessColumns.memory - memory - hang
        check(cpu > 10 && toMemory >= 2 * Header.chevronGap, "ds the CPU chevron stays clear of the Memory label (\(language.rawValue): \(cpu) pt, \(toMemory) pt)")
        // The header has nothing over the bar column, so a Memory chevron may reach into it a little.
        let memoryHang = Header.overhang(labelWidth: memory, column: DSProcessColumns.memory)
        check(memoryHang <= DSProcessColumns.barInset, "ds the Memory chevron stays by its column (\(language.rawValue): \(memory) pt, hang \(memoryHang) pt)")
    }
    L10n.language = .english

    // MARK: Expansion

    var state = DSProcessListState()
    check(state.sort == memoryDown && state.expanded.isEmpty && !state.showsMore && !state.isFrozen, "ds table starts collapsed, by memory")
    state.toggle("a")
    state.toggle("b")
    check(state.expanded == ["a", "b"], "ds toggle expands")
    state.toggle("a")
    check(state.expanded == ["b"], "ds toggle collapses")
    state.expand("b")
    state.expand("c")
    check(state.expanded == ["b", "c"], "ds expand is idempotent")
    state.collapse("x")
    state.collapse("b")
    check(state.expanded == ["c"], "ds collapse of a collapsed app changes nothing")
    state.toggle(List.otherID)
    check(state.showsMore && state.expanded == ["c"], "ds toggling the bucket opens more apps, not an app")
    state.collapse(List.otherID)
    check(!state.showsMore, "ds collapsing the bucket closes it")
    state.expand(List.otherID)
    check(state.showsMore && !state.expanded.contains(List.otherID), "ds expanding the bucket opens it")

    // MARK: Frozen order

    var hover = DSProcessListState()
    let before = [app("a", 300, 5), app("b", 500, 1), app("c", 100, 90)]
    hover.freeze(apps: before)
    check(hover.frozenOrder == ["b", "a", "c"] && hover.isFrozen, "ds freeze remembers the order shown")
    // Values move, an app quits and two appear: rows stay put, newcomers go to the end sorted.
    let after = [app("c", 900, 90), app("a", 300, 5), app("n", 50, 0), app("m", 700, 0)]
    let frozenRows = List.ordered(after, state: hover)
    check(ids(frozenRows) == ["a", "c", "m", "n"], "ds frozen order keeps rows, drops quit apps, appends new ones sorted")
    check(frozenRows[1].memoryBytes == 900 * megabyte, "ds frozen rows still show current values")
    hover.clickHeader(.cpu, apps: after)
    check(hover.sort == cpuDown && hover.frozenOrder == ["c", "a", "m", "n"], "ds header click re-sorts at once while frozen")
    check(ids(List.ordered(after, state: hover)) == ["c", "a", "m", "n"], "ds the new order is the frozen one")
    hover.release()
    check(hover.frozenOrder == nil && hover.sort == cpuDown, "ds release keeps the sort")
    check(ids(List.ordered(after, state: hover)) == ["c", "a", "m", "n"], "ds released rows are sorted")
    hover.clickHeader(.memory, apps: after)
    check(hover.frozenOrder == nil && ids(List.ordered(after, state: hover)) == ["c", "m", "a", "n"], "ds header click without the pointer does not freeze")
    var stale = DSProcessListState()
    stale.frozenOrder = ["gone", "a", "a", "b"]
    check(ids(List.ordered(before, state: stale)) == ["a", "b", "c"], "ds a frozen id is used once and unknown ids are skipped")

    // MARK: Rows

    check(List.content(apps: [], state: DSProcessListState()).isEmpty
          && List.content(apps: [], state: DSProcessListState()).footnote == nil, "ds no apps: no rows and no footnote")

    let eight = (0..<8).map { index in app("app\(index)", Double(80 - index * 10), Double(index), count: index + 1) }
    let eightRows = List.content(apps: eight, state: DSProcessListState())
    check(eightRows.rows.count == 8 && eightRows.other == nil && eightRows.otherBytes == nil, "ds eight apps need no bucket")
    let eightRanks: [Int] = eightRows.rows.compactMap { $0.rank }
    let eightIndexes: [Int] = eightRows.rows.compactMap { $0.appIndex }
    check(eightRanks == Array(1...8) && eightIndexes == Array(0..<8), "ds rows are ranked in the order shown")
    check(eightRows.rows.allSatisfy { $0.kind == .app && !$0.isExpandable && $0.toggleID == nil }, "ds apps without groups disclose nothing")
    check(eightRows.listedBytes == eight.map { $0.memoryBytes ?? -1 }, "ds listed footprints follow the rows")
    check(near(eightRows.rows[0].barFraction, 1) && near(eightRows.rows[7].barFraction, 0.125), "ds bars are relative to the largest row")
    check(eightRows.footnote == DSStrings.footprintNote, "ds footnote without unreadable processes is one sentence")
    var eightMore = DSProcessListState()
    eightMore.showsMore = true
    check(List.content(apps: eight, state: eightMore).other == nil, "ds nothing to open: no bucket row")

    let ten = (0..<10).map { index in app("app\(index)", Double(100 - index * 10), 0.5, count: index == 9 ? nil : 2) }
    let tenRows = List.content(apps: ten, state: DSProcessListState())
    check(tenRows.rows.count == 8, "ds eight apps are listed before the bucket")
    if let other = tenRows.other {
        check(other.kind == .other && other.id == List.otherID && other.toggleID == List.otherID, "ds bucket row toggles the bucket")
        check(other.name == "Other apps" && other.detail == "· 2 more", "ds bucket row counts the apps in it")
        check(near(other.memoryBytes, 30 * megabyte) && near(other.cpuPercent, 1.0) && other.processCount == 2,
              "ds bucket sums what was read")
        check(near(other.barFraction, 0.3) && other.isExpandable && !other.isExpanded && other.rank == nil, "ds bucket bar shares the scale")
        check(other.spoken == "Other apps · 2 more, 30 MB, 2 processes, 1.0 percent CPU, collapsed", "ds bucket row is spoken")
    } else {
        check(false, "ds ten apps have a bucket")
    }
    check(near(tenRows.otherBytes, 30 * megabyte) && tenRows.listedBytes.count == 8, "ds bucket footprint is reported")

    var tenOpen = DSProcessListState()
    tenOpen.toggle(List.otherID)
    let tenOpenRows = List.content(apps: ten, state: tenOpen)
    check(tenOpenRows.rows.count == 10, "ds an open bucket lists the apps")
    check(tenOpenRows.other?.isExpanded == true && tenOpenRows.other?.detail == nil && tenOpenRows.other?.memoryBytes == nil
          && tenOpenRows.other?.barFraction == nil, "ds an emptied bucket stays as the way back, without values")

    // The bucket can outweigh every app: the scale includes it, so no bar overflows.
    let thirty = (0..<30).map { index in app(String(format: "app%02d", index), 10, nil) }
    let thirtyRows = List.content(apps: thirty, state: DSProcessListState())
    check(near(thirtyRows.other?.barFraction, 1) && near(thirtyRows.rows[0].barFraction, 10.0 / 220.0), "ds bar scale includes the bucket")
    check(thirtyRows.other?.detail == "· 22 more" && thirtyRows.other?.cpuPercent == nil && thirtyRows.other?.processCount == nil,
          "ds a bucket without readings shows none")
    var thirtyOpen = DSProcessListState()
    thirtyOpen.showsMore = true
    let thirtyOpenRows = List.content(apps: thirty, state: thirtyOpen)
    check(thirtyOpenRows.rows.count == 20 && thirtyOpenRows.other?.detail == "· 10 more" && thirtyOpenRows.rows.last?.rank == 20,
          "ds an open bucket adds twelve apps")

    // Groups of an expanded app.
    let groups = [
        DSProcessGroup(id: "net", name: "Network", cpuPercent: 0.1, memoryBytes: 60 * megabyte),
        DSProcessGroup(id: "ren", name: "Renderer", count: 12, cpuPercent: 31, memoryBytes: 600 * megabyte),
        DSProcessGroup(id: "gpu", name: "GPU Helper", cpuPercent: 6, memoryBytes: 150 * megabyte),
        DSProcessGroup(id: "aud", name: "Audio", count: 2, cpuPercent: 0.2, memoryBytes: 20 * megabyte),
        DSProcessGroup(id: "main", name: "Main", cpuPercent: 1.5, memoryBytes: 150 * megabyte),
    ]
    let grouped = [app("chrome", 1000, 38.6, name: "Google Chrome", count: 18, groups: groups),
                   app("small", 100, 1, groups: Array(groups.prefix(2))), app("plain", 50, 30)]
    var open = DSProcessListState()
    open.toggle("chrome")
    open.toggle("plain")
    let openRows = List.content(apps: grouped, state: open).rows
    check(openRows.map { $0.id } == ["chrome", "chrome/ren", "chrome/gpu", "chrome/main", "chrome/more", "small", "plain"],
          "ds an expanded app shows its three largest groups, then the rest")
    check(openRows.map { $0.kind } == [.app, .group, .group, .group, .groupMore, .app, .app], "ds group rows have their own kinds")
    check(openRows[1].name == "Renderer × 12" && openRows[2].name == "GPU Helper", "ds a group of several is counted")
    check(openRows[1].countSuffix == " × 12" && openRows[2].countSuffix == nil && openRows[0].countSuffix == nil
          && openRows[1].name.hasSuffix(openRows[1].countSuffix ?? "-"), "ds a group's count is a suffix the table draws in ink3")
    check(openRows[4].name == "3 more" && near(openRows[4].memoryBytes, 80 * megabyte) && near(openRows[4].cpuPercent, 0.3, 0.000001),
          "ds the rest of the groups is summed")
    check(openRows.map { $0.isLastChild } == [false, false, false, false, true, false, false], "ds only the last child ends the tree guide")
    check(near(openRows[1].barFraction, 0.6) && near(openRows[4].barFraction, 0.08), "ds group bars share the table's scale")
    check(openRows[0].isExpandable && openRows[0].isExpanded && openRows[0].toggleID == "chrome", "ds an expanded app row says so")
    check(openRows[5].isExpandable && !openRows[5].isExpanded, "ds a collapsed app with groups can be expanded")
    check(!openRows[6].isExpandable && !openRows[6].isExpanded && openRows[6].toggleID == nil, "ds an app without groups never expands")
    check(openRows[1].rank == nil && openRows[1].appIndex == nil && openRows[5].rank == 2, "ds group rows are not ranked")
    var openSmall = DSProcessListState()
    openSmall.expand("small")
    let smallRows = List.content(apps: grouped, state: openSmall).rows
    check(smallRows.map { $0.id } == ["chrome", "small", "small/ren", "small/net", "plain"] && smallRows[3].isLastChild && !smallRows[2].isLastChild,
          "ds three groups or fewer need no \"more\" row")
    check(List.groupRows(of: grouped[2], scale: 100).isEmpty, "ds no groups: no group rows")

    // The bucket's mark is two drawn strokes (+ closed, − open), centred on the half-point grid.
    let plus = DSBucketMark.path(center: CGPoint(x: 4, y: 10.3), size: DSBucketMark.rowSize).boundingRect
    check(nearPoints(plus.width, DSBucketMark.rowSize) && nearPoints(plus.height, DSBucketMark.rowSize) && nearPoints(plus.midX, 4) && nearPoints(plus.midY, 10.5),
          "ds bucket mark is a snapped plus (\(plus))")
    let minus = DSBucketMark.path(center: CGPoint(x: 4, y: 10), size: DSBucketMark.rowSize, open: true).boundingRect
    check(nearPoints(minus.width, DSBucketMark.rowSize) && nearPoints(minus.height, 0), "ds an open bucket's mark is a minus")
    check(DSBucketMark.keySize < DSBucketMark.rowSize, "ds the attribution key mark is smaller than the row's")
    check(List.groupRows(of: grouped[1], scale: 0).allSatisfy { $0.barFraction == nil }, "ds no scale: no bars")

    // A missing reading stays missing.
    let partial = List.content(apps: [app("x", nil, nil), app("y", 10, Double.nan)], state: DSProcessListState())
    check(partial.rows.map { $0.id } == ["y", "x"] && partial.rows[1].memoryBytes == nil && partial.rows[1].barFraction == nil
          && partial.rows[0].cpuPercent == nil && partial.listedBytes == [10 * megabyte, 0], "ds unread values produce empty cells")

    // MARK: Emphasis, heights, columns

    func cpuRow(_ kind: DSProcessRow.Kind, _ cpu: Double?) -> DSProcessRow {
        DSProcessRow(id: "r", kind: kind, name: "r", cpuPercent: cpu)
    }
    check(cpuRow(.app, 25).isHot && cpuRow(.app, 84.3).isHot && !cpuRow(.app, 24.9).isHot, "ds a quarter of a core is emphasised")
    check(!cpuRow(.app, nil).isHot && !cpuRow(.app, Double.nan).isHot && !cpuRow(.group, 90).isHot && !cpuRow(.other, 90).isHot,
          "ds only app rows with a reading are emphasised")
    check(DSProcessRow.height(.app) == 20 && DSProcessRow.height(.group) == 17 && DSProcessRow.height(.groupMore) == 17
          && DSProcessRow.height(.other) == 22, "ds row heights")
    typealias Columns = DSProcessColumns
    check(Columns.name() == 152, "ds name column of a 388 pt table")
    let leadingColumns: CGFloat = Columns.rank + Columns.disclosure + Columns.name()
    let trailingColumns: CGFloat = Columns.processes + Columns.cpu + Columns.memory + Columns.bar
    check(leadingColumns + trailingColumns == DSGrid.column, "ds table columns fill the content column")
    check(Columns.name(tableWidth: 100) == 0, "ds name column never goes negative")
    check(Columns.barInset + Columns.barWidth == Columns.bar, "ds bar column is inset plus bar")
    check(Columns.barFill(fraction: nil) == 0 && Columns.barFill(fraction: 0) == 0 && Columns.barFill(fraction: Double.nan) == 0
          && Columns.barFill(fraction: -1) == 0, "ds no reading: no bar fill")
    check(Columns.barFill(fraction: 1) == 60 && Columns.barFill(fraction: 0.5) == 30 && Columns.barFill(fraction: 7) == 60, "ds bar fill is proportional")
    check(Columns.barFill(fraction: 0.001) == 1.5, "ds a small footprint keeps a visible stub")

    // MARK: Text

    let chrome = List.content(apps: grouped, state: DSProcessListState()).rows[0]
    check(chrome.spoken == "Google Chrome, 0.98 GB, 18 processes, 38.6 percent CPU, collapsed", "ds app row is spoken")
    check(openRows[0].spoken.hasSuffix("expanded"), "ds expanded state is spoken")
    check(openRows[6].spoken == "plain, 50 MB, 30.0 percent CPU", "ds a row without groups has no state")
    check(DSProcessRow(id: "o", kind: .app, name: "One", processCount: 1).spoken == "One, 1 process", "ds one process is singular")
    check(List.footnote(unreadableCount: 0) == "Footprint includes compressed and swapped memory, so apps can add up to more than RAM in use.",
          "ds footnote")
    check(List.footnote(unreadableCount: 328).hasSuffix("in use. 328 system processes belong to other accounts and cannot be read."),
          "ds footnote names unreadable processes")
    check(List.footnote(unreadableCount: 1).hasSuffix("1 system process belongs to another account and cannot be read."), "ds footnote singular")
    check(List.footnote(unreadableCount: -3) == List.footnote(unreadableCount: 0), "ds a negative count is no count")
    check(List.content(apps: ten, state: DSProcessListState(), unreadableCount: 5).footnote == List.footnote(unreadableCount: 5),
          "ds content carries the footnote")

    L10n.language = .simplifiedChinese
    let chromeZH = List.content(apps: grouped, state: DSProcessListState()).rows[0]
    check(chromeZH.spoken == "Google Chrome，0.98 GB，18 个进程，CPU 38.6%，已折叠", "ds app row is spoken in Chinese")
    check(List.content(apps: ten, state: DSProcessListState()).other?.detail == "· 另外 2 个", "ds bucket detail in Chinese")
    check(List.footnote(unreadableCount: 328) == "占用量包含已压缩和已换出的内存，因此各应用之和可能超过已用内存。有 328 个系统进程属于其他账户，无法读取。",
          "ds footnote in Chinese joins without a space")
    check(DSProcessHeaderRow.spokenState(.cpu, sort: cpuUp) == "已排序，从小到大", "ds header state in Chinese")
    L10n.language = .english
}
