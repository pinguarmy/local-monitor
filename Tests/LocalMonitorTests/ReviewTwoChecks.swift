import Foundation
import AppKit
import SwiftUI
import SystemCore
import DeviceCore

// Rules behind the fixes of the second design review: the System tab within the viewport on
// every core count, and the strings and layouts the fixes added. Called by
// `runPanelReviewChecks`.

@MainActor
func runReviewTwoChecks(_ check: (Bool, String) -> Void) {
    runCoreCountLayoutChecks(check)
    runTabSlotChecks(check)
    runHeaderFitChecks(check)
    runHistoryNoteChecks(check)
    runTreemapStripChecks(check)
    runMoreMenuChecks(check)
    runScrollKeeperChecks(check)
    L10n.language = .english
}

/// The fixture's System snapshot with `performance` P cores, `efficiency` E cores and `other`
/// cores without a P/E split.
private func system(performance: Int, efficiency: Int, other: Int = 0) -> SystemSnapshot {
    let base = PreviewFixtures.system
    let count = performance + efficiency + other
    let cores: [CPUCoreStats] = (0..<count).map { index in
        let kind: CPUCoreKind = index < performance ? .performance : (index < performance + efficiency ? .efficiency : .unknown)
        return CPUCoreStats(index: index, kind: kind, usagePercent: Double(5 + (index * 17) % 80))
    }
    let cpu = CPUStats(logicalCoreCount: count, physicalCoreCount: count, usagePercent: 23.4, loadAverage1: 2.14,
                       loadAverage5: 1.87, loadAverage15: 1.62, cores: cores,
                       performanceCoreCount: performance > 0 ? performance : nil,
                       efficiencyCoreCount: efficiency > 0 ? efficiency : nil)
    return SystemSnapshot(timestamp: base.timestamp, cpu: cpu, gpu: base.gpu, memory: base.memory, disk: base.disk,
                          network: base.network, thermalState: base.thermalState, isLowPowerModeEnabled: false,
                          uptimeSeconds: base.uptimeSeconds, limitations: [], secondsSinceBoot: base.secondsSinceBoot,
                          volumes: base.volumes, diskIO: base.diskIO)
}

/// Measures a page as the panel lays it out: 420 pt wide, its natural height.
@MainActor
private func height<Content: View>(_ content: Content) -> CGFloat {
    NSHostingView(rootView: content.frame(width: MonitorPanel.size.width).fixedSize(horizontal: false, vertical: true))
        .fittingSize.height
}

/// 8 cores, 10 (P and E unbalanced), 10P+4E, 12P+4E, 5P+10E and beyond 16: the System tab
/// in its default per-core view never runs past the 550 pt viewport.
@MainActor
private func runCoreCountLayoutChecks(_ check: (Bool, String) -> Void) {
    _ = NSApplication.shared
    let machines: [(Int, Int, Int)] = [(4, 4, 0), (4, 6, 0), (8, 2, 0), (10, 4, 0), (12, 4, 0), (5, 10, 0), (16, 8, 0), (0, 0, 20)]
    for language in AppLanguage.allCases {
        L10n.language = language
        for (performance, efficiency, other) in machines {
            let monitor = MonitorModel(initialSystem: system(performance: performance, efficiency: efficiency, other: other),
                                       initialHistory: PreviewFixtures.history, initialProcesses: PreviewFixtures.processes,
                                       extras: PreviewFixtures.extras, usesDeviceMonitor: false, previewSampling: true)
            let pages = PanelPageStates()
            let page = height(SystemPageView(store: monitor.systemStore, processes: monitor.processStore,
                                             extras: monitor.extrasStore, state: pages.system, hover: pages.hover,
                                             ui: PanelUIState(), showMemory: {}))
            let name = other > 0 ? "\(other) cores" : "\(performance)P+\(efficiency)E"
            check(page > 300 && page <= MonitorPanel.viewportHeight,
                  "System with \(name) fits the viewport (\(language.rawValue): \(Int(page)) pt)")
        }
    }
    L10n.language = .english
    let m5 = PreviewFixtures.coreCounts(HarnessOptions(arguments: ["app", "--preview-cores", "5P+10e"]))
    let standard = PreviewFixtures.coreCounts(HarnessOptions(arguments: ["app", "--preview-cores", "lots"]))
    check(m5.performance == 5 && m5.efficiency == 10 && standard.performance == 4 && standard.efficiency == 4
            && PreviewFixtures.cores.count == 8, "--preview-cores renders another Mac's cores; the fixture keeps 4P+4E")
}

/// A tab's label stays where it is when its value appears or goes: the slot is kept without one.
@MainActor
private func runTabSlotChecks(_ check: (Bool, String) -> Void) {
    for (label, value, field) in [("Devices", "4", 2), ("Power", "100%", 4), ("设备", "12", 2)] {
        let without = NSHostingView(rootView: DSTabCell(label: label, value: nil, valueField: field).fixedSize()).fittingSize.width
        let with = NSHostingView(rootView: DSTabCell(label: label, value: value, valueField: field).fixedSize()).fittingSize.width
        check(abs(without - with) < 0.5, "a tab keeps its value's room without a value (\(label): \(without) vs \(with) pt)")
    }
    for selected in [false, true] {
        let cell = DSTabCell(label: "Memory", value: "71%", selected: selected, valueField: 4)
        let drawn = NSHostingView(rootView: cell.fixedSize()).fittingSize.width
        let needed = DSTabCell.width(label: "Memory", value: "71%", valueField: 4, selected: selected)
        check(abs(drawn - needed) < 1.5, "a tab's measured width is the drawn one: \(needed) vs \(drawn) pt")
    }
    check(PanelChromeModel.tabs(PanelTabValues()).map { $0.valueField } == [4, 4, 4, 2], "every standard tab keeps its value's room")
}

/// The natural width of a section header: its label, meta and accessory side by side.
@MainActor
private func width<Content: View>(_ content: Content) -> CGFloat {
    NSHostingView(rootView: content.fixedSize()).fittingSize.width
}

/// The headers the fixes lengthened fit the 388 pt column in both languages: the System tab's
/// memory line with "reserved 0.56" (normal pressure), By kind with it, the CPU line with the
/// bars | heat toggle, and the CPU "Top" line with its "per core" note.
@MainActor
private func runHeaderFitChecks(_ check: (Bool, String) -> Void) {
    _ = NSApplication.shared
    let reserved = DSMetaItem.reading(L10n.reservedKey, "0.56")
    for language in AppLanguage.allCases {
        L10n.language = language
        let byKind = width(DSSectionHeader(L10n.byKindSection, meta: [.note(L10n.byKindNote), reserved]))
        check(byKind <= DSGrid.column, "By kind states the reserved part (\(language.rawValue): \(byKind) pt)")
        let load = DSMetaItem(key: L10n.loadKey(windows: ["1", "5", "15"]),
                              values: [.init(text: "12.14", strong: true), .init(text: "11.87"), .init(text: "10.62")])
        let cpu = width(DSSectionHeader(L10n.cpuSection, meta: [load]) {
            DSViewToggle(labels: [L10n.coresBars, L10n.coresHeat], selection: 1) { _ in }
        })
        check(cpu <= DSGrid.column, "the CPU header with bars | heat fits (\(language.rawValue): \(cpu) pt)")
        let natural = [("Google Chrome", "38.6%"), ("Safari", "9.2%"), ("Mail", "1.1%")].map { name, value in
            DSTextRole.nameSmall.style.width(of: name) + DSTopLine.nameValueGap + DSTextRole.meta.style.width(of: value)
        }
        let room = DSGrid.column - DSTextRole.tileLabel.style.width(of: DSStrings.top(count: 3)) - 2 * DSTopLine.keyGap
            - DSTextRole.meta.style.width(of: L10n.perCore)
        check(DSTopLine.widths(natural: natural, available: room) == natural,
              "Google Chrome fits the CPU Top line beside \"per core\" (\(language.rawValue))")
        check(DSStrings.top(count: 3) == (language == .english ? "Top" : "前三") && DSStrings.top(count: 2) == DSStrings.top,
              "前三 only where three items show (\(language.rawValue))")
        let byApp = width(DSSectionHeader(L10n.byAppSection, meta: [.reading(L10n.footprintKey, "12.3 GB"), .note(L10n.cpuPerCore)]) {
            DSViewToggle(labels: [DSStrings.viewList, DSStrings.viewMap], selection: 0) { _ in }
        })
        check(byApp <= DSGrid.column, "By app says the table's CPU % is per core (\(language.rawValue): \(byApp) pt)")
    }
    L10n.language = .english
}

/// The History note says since when while the recording does not cover the range, and fits
/// beside the range toggle in both languages, with a 24-hour or a 12-hour clock.
@MainActor
private func runHistoryNoteChecks(_ check: (Bool, String) -> Void) {
    _ = NSApplication.shared
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let launch = now.addingTimeInterval(-420)
    check(ChartRangeRow.note(recording: true, since: nil) == L10n.historyRecorded
            && ChartRangeRow.note(recording: false, since: launch) == L10n.historyPanelOnly
            && ChartRangeRow.note(recording: true, since: launch) == L10n.historyRecordedSince(MonitorFormat.shortClock(launch)),
          "the note says since when only while recording")
    // Seven minutes recorded: a 24-hour or 1-hour chart says since when, a full 2-minute one does not.
    let minutes = (0...7).map { launch.addingTimeInterval(Double($0) * 60) }
    let day = [now.addingTimeInterval(-86_400)] + minutes
    let values: [Double?] = [nil] + minutes.map { _ -> Double? in 5 }
    check(SystemPageModel.since(times: day, values: values, range: .oneDay) == launch, "24 h after a launch: since the launch")
    let full = (0..<60).map { now.addingTimeInterval(Double($0 - 59) * 2) }
    check(SystemPageModel.since(times: full, values: full.map { _ -> Double? in 5 }, range: .twoMinutes) == nil,
          "a full window: nothing to say")
    check(SystemPageModel.since(times: [], values: [], range: .oneHour) == nil
            && SystemPageModel.since(times: day, values: day.map { _ -> Double? in nil }, range: .oneDay) == nil,
          "no reading: nothing to say")
    for language in AppLanguage.allCases {
        L10n.language = language
        for time in ["00:58", "12:58 AM", "上午12:58"] {
            let row = width(DSSectionHeader(L10n.historySection, meta: [.note(L10n.historyRecordedSince(time))]) {
                DSViewToggle(labels: ChartRange.allCases.map { $0.label }, selection: 3) { _ in }
            })
            check(row <= DSGrid.column, "the History note fits beside the range (\(language.rawValue), \(time): \(row) pt)")
        }
    }
    L10n.language = .english
}

/// The other apps are a strip along the map's bottom, so the map's area is the named apps;
/// their shares stay shares of everything.
@MainActor
private func runTreemapStripChecks(_ check: (Bool, String) -> Void) {
    let gigabyte = 1_073_741_824.0
    let items = [
        DSTreemapItem(id: "a", name: "A", bytes: 1.48 * gigabyte), DSTreemapItem(id: "b", name: "B", bytes: 1.23 * gigabyte),
        DSTreemapItem(id: "c", name: "C", bytes: 0.55 * gigabyte), DSTreemapItem(id: "d", name: "D", bytes: 0.36 * gigabyte),
        DSTreemapItem(id: "e", name: "E", bytes: 0.26 * gigabyte), DSTreemapItem(id: "f", name: "F", bytes: 0.16 * gigabyte),
        DSTreemapItem(id: "o", name: L10n.otherProcesses, bytes: 3.03 * gigabyte, isOther: true),
    ]
    let size = MemoryPageView.treemapSize
    let cells = DSTreemap.cells(items, size: size)
    let strip = cells.last
    check(strip?.isStrip == true && items[strip?.index ?? 0].isOther
            && strip?.rect == CGRect(x: 0, y: size.height - DSTreemap.stripHeight, width: size.width, height: DSTreemap.stripHeight),
          "the other apps are a strip along the map's bottom")
    let apps = cells.dropLast()
    check(apps.count == 6 && apps.allSatisfy { $0.rect.maxY <= size.height - DSTreemap.stripHeight + 0.001 && !$0.isStrip },
          "the named apps fill the area above it")
    let smallest = apps.map { $0.rect.width * $0.rect.height }.min() ?? 0
    check(smallest >= 1_500, "the sixth app has room for its name (\(Int(smallest)) pt²)")
    check(DSTreemap.id(at: CGPoint(x: 300, y: size.height - 5), items: items, size: size) == "o", "the strip answers the pointer")
    let low = DSTreemap.cells(items, size: CGSize(width: 388, height: 80))
    check(!low.contains { $0.isStrip } && low.last.map { items[$0.index].isOther } == true,
          "a low map keeps the other apps as its last cell")
    check(DSTreemap.cells(Array(items.dropLast()), size: size).allSatisfy { !$0.isStrip }, "without other apps there is no strip")
}

/// The ⋯ menu offers the Battery style only to a Mac with a battery (or one that chose it).
@MainActor
private func runMoreMenuChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    let suite = "LocalMonitorReviewTwoChecks"
    guard let defaults = UserDefaults(suiteName: suite) else { return }
    defaults.removePersistentDomain(forName: suite)
    let login = LaunchAtLogin(bundleIdentifier: nil)
    let desktop = MenuBarSettings(defaults: defaults, hasBattery: false)
    func offersBattery(_ menu: NSMenu) -> Bool { menu.items.contains { $0.title == MenuBarMetric.battery.label } }
    check(!offersBattery(MoreMenu.shared.makeMenu(launchAtLogin: login, menuBar: desktop, hasBattery: false)),
          "a Mac without a battery is not offered the Battery style")
    check(offersBattery(MoreMenu.shared.makeMenu(launchAtLogin: login, menuBar: desktop, hasBattery: true)),
          "a Mac with a battery is")
    let chosen = MenuBarSettings(defaults: defaults, hasBattery: false, override: .battery)
    check(offersBattery(MoreMenu.shared.makeMenu(launchAtLogin: login, menuBar: chosen, hasBattery: false)),
          "the style that is chosen stays listed")
    defaults.removePersistentDomain(forName: suite)
}

@MainActor
private func scrollView(in view: NSView) -> NSScrollView? {
    if let scroll = view as? NSScrollView { return scroll }
    for subview in view.subviews {
        if let found = scrollView(in: subview) { return found }
    }
    return nil
}

/// A tab's scroll view records how far it is scrolled, and the next one of that tab (a tab
/// switch builds it anew) goes back there.
@MainActor
private func runScrollKeeperChecks(_ check: (Bool, String) -> Void) {
    _ = NSApplication.shared
    let positions = PanelScrollPositions()
    func page() -> (NSWindow, NSHostingView<AnyView>) {
        let content = ScrollView {
            Color.clear.frame(width: 200, height: 1_000)
                .background(ScrollPositionKeeper(page: .memory, positions: positions))
        }
        .frame(width: 200, height: 100)
        let view = NSHostingView(rootView: AnyView(content))
        view.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = view
        view.layoutSubtreeIfNeeded()
        return (window, view)
    }
    let (first, firstView) = page()
    pumpMainRunLoop(timeout: 0.2) { false }
    guard let scroll = scrollView(in: firstView) else {
        check(false, "a page's scroll view is found")
        return
    }
    scroll.contentView.scroll(to: NSPoint(x: 0, y: 300))
    scroll.reflectScrolledClipView(scroll.contentView)
    pumpMainRunLoop(timeout: 0.2) { false }
    check(positions.offset(.memory) == 300, "a scrolled tab records where it is (\(positions.offset(.memory)))")
    first.contentView = nil
    let (second, secondView) = page()
    pumpMainRunLoop(timeout: 0.3) { false }
    let restored = scrollView(in: secondView)?.contentView.bounds.origin.y
    check(restored == 300, "the tab's next scroll view goes back there (\(String(describing: restored)))")
    check(positions.offset(.system) == 0, "a tab never scrolled starts at the top")
    second.contentView = nil
}
