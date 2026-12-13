import Foundation
import AppKit
import BatteryCore
import SystemCore

// Menu bar metric rules: default and stored choice, status item content for every metric and
// state in both languages, glyph fallbacks, and the background sampler's lifecycle.
@MainActor
func runMenuBarChecks(_ check: (Bool, String) -> Void) {
    // Default and stored choice.
    check(MenuBarMetric.defaultMetric(hasBattery: true) == .battery, "default is battery with a battery")
    check(MenuBarMetric.defaultMetric(hasBattery: false) == .cpu, "default is CPU without a battery")
    check(MenuBarMetric.resolve(stored: nil, hasBattery: false) == .cpu, "nothing stored uses the default")
    check(MenuBarMetric.resolve(stored: "memory", hasBattery: true) == .memory, "stored choice wins")
    check(MenuBarMetric.resolve(stored: "iconOnly", hasBattery: false) == .iconOnly, "stored icon only")
    check(MenuBarMetric.resolve(stored: "bogus", hasBattery: true) == .battery, "invalid stored value falls back")
    check(MenuBarMetric.allCases.map { $0.rawValue }
            == ["battery", "cpu", "cpuGraph", "cores", "memory", "cpuMemory", "network", "iconOnly"],
          "raw values are stable (the four old ones keep their spelling)")
    check(MenuBarMetric.resolve(stored: "cpu", hasBattery: true) == .cpu && MenuBarMetric.resolve(stored: "battery", hasBattery: false) == .battery,
          "an old stored value still resolves")
    check(MenuBarMetric.allCases.filter { !$0.needsLoadSampling } == [.battery, .iconOnly], "battery and icon only never sample")
    // The cheapest reader that gives the shown values: the load reader for CPU and memory, the
    // narrow per-core reader for the core bars and the interface rate reader for network.
    check(MenuBarMetric.allCases.filter { $0.reader == .load } == [.cpu, .cpuGraph, .memory, .cpuMemory],
          "CPU and memory variants use the load reader")
    check(MenuBarMetric.allCases.filter { $0.reader == .cores } == [.cores], "core bars use the per-core reader")
    check(MenuBarMetric.allCases.filter { $0.reader == .network } == [.network], "network uses the interface rate reader")
    check(MenuBarMetric.allCases.filter { $0.isGraphic } == [.cpuGraph, .cores, .cpuMemory, .network], "graphic variants")

    let suite = "local-monitor-ui-tests-\(UUID().uuidString)"
    if let defaults = UserDefaults(suiteName: suite) {
        let settings = MenuBarSettings(defaults: defaults, hasBattery: false)
        check(settings.metric == .cpu && defaults.string(forKey: MenuBarSettings.defaultsKey) == nil,
              "default choice is not written")
        settings.select(.memory)
        check(settings.metric == .memory && defaults.string(forKey: MenuBarSettings.defaultsKey) == "memory",
              "explicit choice is stored")
        check(MenuBarSettings(defaults: defaults, hasBattery: true).metric == .memory, "stored choice is read back")
        let overridden = MenuBarSettings(defaults: defaults, hasBattery: true, override: .iconOnly)
        check(overridden.metric == .iconOnly, "harness override applies")
        overridden.select(.battery)
        check(overridden.metric == .battery && defaults.string(forKey: MenuBarSettings.defaultsKey) == "memory",
              "harness override is never persisted")
        defaults.removePersistentDomain(forName: suite)
    } else {
        check(false, "test defaults suite available")
    }
    check(HarnessOptions(arguments: ["app", "--menu-bar-metric", "cpu"]).menuBarMetric == .cpu, "--menu-bar-metric parsed")
    check(HarnessOptions(arguments: ["app", "--menu-bar-metric", "gpu"]).menuBarMetric == nil, "unknown --menu-bar-metric ignored")
    check(HarnessOptions(arguments: ["app"]).menuBarMetric == nil, "no override by default")
    check(HarnessOptions(arguments: ["app", "--smoke-test", "--preview-fixture"]).previewFixture
            && !HarnessOptions(arguments: ["app", "--smoke-test"]).previewFixture, "--preview-fixture parsed")

    // Percent formatting: whole numbers, clamped, nothing for invalid values.
    check(StatusItemPresentation.wholePercent(23.4) == "23%", "rounds down")
    check(StatusItemPresentation.wholePercent(23.5) == "24%", "rounds half up")
    check(StatusItemPresentation.wholePercent(0) == "0%" && StatusItemPresentation.wholePercent(100) == "100%", "bounds")
    check(StatusItemPresentation.wholePercent(-3) == "0%" && StatusItemPresentation.wholePercent(140) == "100%", "clamped")
    check(StatusItemPresentation.wholePercent(nil) == nil && StatusItemPresentation.wholePercent(Double.nan) == nil
            && StatusItemPresentation.wholePercent(Double.infinity) == nil, "invalid values have no percent")

    // Glyph candidates resolve on this system.
    for (name, symbols) in [("cpu", StatusItemPresentation.cpuSymbols), ("memory", StatusItemPresentation.memorySymbols)] {
        check(NSImage(systemSymbolName: symbols[0], accessibilityDescription: nil) != nil, "\(name) glyph resolves: \(symbols[0])")
        check(StatusItemImageCache().firstAvailable(symbols)?.name == symbols[0], "\(name) resolves to its first glyph")
        check(!symbols.contains { $0.hasPrefix("battery") }, "\(name) never shows a battery glyph")
    }

    let present = BatterySnapshot(isPresent: true, percentage: 80, powerSource: "AC Power", isCharging: true)
    let absent = BatterySnapshot(isPresent: false, availability: .absent)
    let unreadable = BatterySnapshot(isPresent: false, availability: .unknown, readErrors: [.registryUnavailable])
    var builder = MenuBarReadingBuilder()
    let firstLoad = builder.reading(metric: .memory, load: SystemLoadSample(timestamp: Date(), cpuUsagePercent: nil,
                                                                             memoryUsedBytes: 6, memoryTotalBytes: 10))
    let load = MenuBarReading(cpuPercent: 23, memoryPercent: 60)
    let noMemory = builder.reading(metric: .memory, load: SystemLoadSample(timestamp: Date(), cpuUsagePercent: 5,
                                                                            memoryUsedBytes: nil, memoryTotalBytes: nil))
    check(firstLoad == MenuBarReading(memoryPercent: 60) && noMemory == MenuBarReading(), "memory reading from the load sample")

    for language in AppLanguage.allCases {
        L10n.language = language
        let tag = language.rawValue

        // Battery mode reuses the battery rules, including the neutral gauge without a battery.
        let battery = StatusItemPresentation.content(metric: .battery, battery: present, reading: load)
        check(battery == StatusItemContent(symbols: BatteryPresentation.statusItemSymbols(present),
                                           title: " 80%", toolTip: BatteryPresentation.statusItemToolTip(present),
                                           accessibilityValue: BatteryPresentation.statusItemAccessibilityValue(present),
                                           showsChargingIndicator: true),
              "battery mode follows the battery rules (\(tag))")
        let noBattery = StatusItemPresentation.content(metric: .battery, battery: absent, reading: load)
        check(noBattery.symbols == BatteryPresentation.noBatterySymbols && noBattery.title == ""
                && noBattery.toolTip == L10n.appName && !noBattery.showsChargingIndicator,
              "battery mode without a battery falls back to the neutral gauge (\(tag))")
        let failed = StatusItemPresentation.content(metric: .battery, battery: unreadable, reading: nil)
        check(failed.symbols.first == "battery.0" && failed.title == " —", "battery read failure stays a battery (\(tag))")

        // CPU.
        let cpu = StatusItemPresentation.content(metric: .cpu, battery: present, reading: load)
        check(cpu.symbols == StatusItemPresentation.cpuSymbols && cpu.title == " 23%" && !cpu.showsChargingIndicator,
              "cpu glyph and title (\(tag))")
        check(cpu.toolTip == L10n.statusItemCPUToolTip(percentage: "23%") && cpu.toolTip.contains("23%")
                && cpu.toolTip.hasPrefix(L10n.appName), "cpu tooltip (\(tag))")
        check(cpu.accessibilityValue == L10n.statusItemCPUAccessibilityValue(percentage: "23%"), "cpu a11y (\(tag))")
        for pending in [nil, firstLoad] as [MenuBarReading?] {
            let waiting = StatusItemPresentation.content(metric: .cpu, battery: absent, reading: pending)
            check(waiting.title == StatusItemPresentation.placeholderTitle && waiting.title == " \u{2007}\u{2012}%",
                  "cpu placeholder before the first delta (\(tag))")
            check(waiting.symbols == StatusItemPresentation.cpuSymbols, "cpu placeholder keeps the glyph (\(tag))")
            check(waiting.toolTip == L10n.statusItemCPUToolTip(percentage: nil)
                    && waiting.accessibilityValue == L10n.statusItemCPUAccessibilityValue(percentage: nil),
                  "cpu placeholder tooltip and a11y (\(tag))")
        }

        // Memory.
        let memory = StatusItemPresentation.content(metric: .memory, battery: absent, reading: firstLoad)
        check(memory.symbols == StatusItemPresentation.memorySymbols && memory.title == " 60%",
              "memory shows the used percentage from the first read (\(tag))")
        check(memory.toolTip == L10n.statusItemMemoryToolTip(percentage: "60%")
                && memory.accessibilityValue == L10n.statusItemMemoryAccessibilityValue(percentage: "60%"),
              "memory tooltip and a11y (\(tag))")
        let memoryMissing = StatusItemPresentation.content(metric: .memory, battery: absent, reading: noMemory)
        check(memoryMissing.title == StatusItemPresentation.placeholderTitle
                && memoryMissing.toolTip == L10n.statusItemMemoryToolTip(percentage: nil),
              "memory placeholder when not read (\(tag))")

        // Icon only: neutral glyph, no number, even with a charging battery.
        let icon = StatusItemPresentation.content(metric: .iconOnly, battery: present, reading: load)
        check(icon == StatusItemContent(symbols: BatteryPresentation.noBatterySymbols, title: "", toolTip: L10n.appName,
                                        accessibilityValue: L10n.appName, showsChargingIndicator: false),
              "icon only (\(tag))")

        // Layout.
        check(StatusItemPresentation.layout(title: " 23%", hasGlyph: true) == StatusItemLayout(title: " 23%", image: .imageLeading),
              "glyph and title (\(tag))")
        check(StatusItemPresentation.layout(title: "", hasGlyph: true) == StatusItemLayout(title: "", image: .imageOnly),
              "glyph alone (\(tag))")
        check(StatusItemPresentation.layout(title: "", hasGlyph: false) == StatusItemLayout(title: L10n.appName, image: .titleOnly),
              "app name when nothing else shows (\(tag))")
        check(StatusItemPresentation.layout(title: " 23%", hasGlyph: false) == StatusItemLayout(title: " 23%", image: .titleOnly),
              "title alone without a glyph (\(tag))")
        check(MenuBarMetric.allCases.allSatisfy { !$0.label.isEmpty }, "menu labels (\(tag))")
    }

    L10n.language = .english
    check(L10n.statusItemCPUToolTip(percentage: "23%") == "Local Monitor · CPU usage 23%", "en cpu tooltip")
    check(L10n.statusItemCPUToolTip(percentage: nil) == "Local Monitor · CPU usage · measuring…", "en cpu tooltip pending")
    check(L10n.statusItemCPUAccessibilityValue(percentage: "23%") == "CPU usage 23%", "en cpu a11y")
    check(L10n.statusItemMemoryToolTip(percentage: "60%") == "Local Monitor · Memory used 60%", "en memory tooltip")
    check(L10n.statusItemMemoryAccessibilityValue(percentage: nil) == "Memory used, measuring", "en memory a11y pending")
    check(MenuBarMetric.allCases.map { $0.label } == ["Battery", "CPU Usage", "CPU Graph", "CPU Cores", "Memory Usage",
                                                       "CPU and Memory", "Network Rates", "Icon Only"], "en menu labels")
    check(L10n.statusItemCPUMemory(cpu: "23%", memory: nil) == "CPU 23%, memory measuring", "en cpu and memory text")
    check(L10n.statusItemNetwork(upload: nil, download: "2.4 M") == "Network rates, measuring", "en network pending")
    check(L10n.menuBarShows == "Menu Bar Shows", "en menu title")
    L10n.language = .simplifiedChinese
    check(L10n.statusItemCPUToolTip(percentage: "23%") == "本机监控 · CPU 使用率 23%", "zh cpu tooltip")
    check(L10n.statusItemCPUToolTip(percentage: nil) == "本机监控 · CPU 使用率 · 测量中…", "zh cpu tooltip pending")
    check(L10n.statusItemCPUAccessibilityValue(percentage: "23%") == "CPU 使用率 23%", "zh cpu a11y")
    check(L10n.statusItemMemoryToolTip(percentage: "60%") == "本机监控 · 内存已用 60%", "zh memory tooltip")
    check(L10n.statusItemMemoryAccessibilityValue(percentage: nil) == "内存已用，测量中", "zh memory a11y pending")
    check(MenuBarMetric.allCases.map { $0.label } == ["电池", "CPU 使用率", "CPU 曲线", "CPU 各核心", "内存使用率",
                                                       "CPU 与内存", "网络速率", "仅图标"], "zh menu labels")
    check(L10n.statusItemCPUMemory(cpu: "23%", memory: "71%") == "CPU 23%，内存 71%", "zh cpu and memory text")
    check(L10n.menuBarShows == "菜单栏显示", "zh menu title")

    // Sampler lifecycle: runs only for CPU / memory, pauses for sleep, never restarts after stop.
    let sampler = LoadSampler()
    check(!sampler.isRunning && sampler.reading == nil, "sampler idle at start")
    sampler.update(metric: .battery)
    check(!sampler.isRunning && sampler.interval == nil, "battery mode does not sample")
    sampler.update(metric: .cpu)
    let expected = SamplingPolicy.menuBarInterval(metric: .cpu, isSleeping: false,
                                                  lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
    check(sampler.isRunning && sampler.interval == expected, "cpu mode samples")
    sampler.setSleeping(true)
    check(!sampler.isRunning, "sampling pauses across sleep")
    sampler.setSleeping(false)
    check(sampler.isRunning, "sampling resumes on wake")
    sampler.update(metric: .iconOnly)
    check(!sampler.isRunning && sampler.reading == nil, "icon only stops sampling and clears the value")
    sampler.update(metric: .memory)
    check(sampler.isRunning, "memory mode samples")
    sampler.stop()
    check(!sampler.isRunning, "stop ends sampling")
    sampler.update(metric: .cpu)
    sampler.powerStateChanged()
    check(!sampler.isRunning, "nothing restarts after stop")
    runMenuBarVariantChecks(check)
}

/// The graphic variants: placeholders of a fixed width, readings reduced to their quantised
/// content (so a sample that changes nothing on screen compares equal), and the status item
/// content each one gives.
@MainActor
private func runMenuBarVariantChecks(_ check: (Bool, String) -> Void) {
    // The two-line labels are the language's, and so is the width: run in one language.
    L10n.language = .english
    let facts = MachineFacts(performanceCores: 4, efficiencyCores: 4, logicalCores: 8)
    // Placeholders: one per graphic variant, with the width of a real reading.
    for metric in MenuBarMetric.allCases {
        let placeholder = MenuBarReadingBuilder.placeholder(metric: metric, facts: facts)
        check((placeholder.graphic != nil) == metric.isGraphic, "placeholder graphic only for graphic variants (\(metric.rawValue))")
        check(placeholder.cpuPercent == nil && placeholder.memoryPercent == nil, "a placeholder has no numbers (\(metric.rawValue))")
    }
    let corePlaceholder = MenuBarReadingBuilder.placeholder(metric: .cores, facts: facts).graphic
    if case .cores(let bars)? = corePlaceholder {
        check(bars.groups == [[0, 0, 0, 0], [0, 0, 0, 0]], "core placeholder: empty tracks per cluster")
    } else {
        check(false, "core placeholder is a core graphic")
    }
    let unknownMachine = MenuBarReadingBuilder.placeholder(metric: .cores, facts: MachineFacts())
    check(unknownMachine.graphic.map { $0.width > 0 } == true, "a machine without core facts still gets a placeholder bar")

    // The CPU sparkline keeps its own short history; a gap is not recorded.
    var builder = MenuBarReadingBuilder()
    func load(_ cpu: Double?, _ memory: Double? = 50) -> SystemLoadSample {
        SystemLoadSample(timestamp: Date(), cpuUsagePercent: cpu, memoryUsedBytes: memory.map { UInt64($0 * 10) },
                         memoryTotalBytes: memory == nil ? nil : 1000)
    }
    _ = builder.reading(metric: .cpuGraph, load: load(nil))
    check(builder.cpuHistory.isEmpty, "the first read without a delta adds nothing to the sparkline")
    for index in 0..<40 { _ = builder.reading(metric: .cpuGraph, load: load(Double(index))) }
    check(builder.cpuHistory.count == DSMenuBarSparkline.sampleCount && builder.cpuHistory.last == 39,
          "the sparkline history is bounded at its sample count")
    let graph = builder.reading(metric: .cpuGraph, load: load(12.4))
    check(graph.cpuPercent == 12 && graph.graphic.map { $0.width } == DSMenuBarSparkline.size.width, "sparkline reading")
    builder.reset()
    check(builder.cpuHistory.isEmpty, "reset clears the sparkline")

    // CPU and memory: equal whole percentages give equal readings (no redraw).
    let dualA = builder.reading(metric: .cpuMemory, load: load(23.4, 71.2))
    let dualB = builder.reading(metric: .cpuMemory, load: load(22.6, 70.8))
    let dualC = builder.reading(metric: .cpuMemory, load: load(25, 71))
    check(dualA == dualB && dualA != dualC, "cpu and memory reading is quantised to whole percents")
    check(dualA.cpuPercent == 23 && dualA.memoryPercent == 71, "cpu and memory numbers")

    // Cores and network come from the narrow readers.
    func rates(_ download: Double?, _ upload: Double?) -> InterfaceRateSample {
        InterfaceRateSample(timestamp: Date(), downloadBytesPerSecond: download, uploadBytesPerSecond: upload,
                            intervalSeconds: download == nil && upload == nil ? nil : 2, interfaces: [])
    }
    let network = builder.reading(metric: .network, rates: rates(2_527_000, 188_000))
    check(network.network?.download?.text == "2.4 M" && network.network?.upload?.text == "184 K", "network rates as printed")
    let networkSame = builder.reading(metric: .network, rates: rates(2_530_000, 188_100))
    check(network == networkSame, "network reading is quantised to the printed rates")
    check(builder.reading(metric: .network, rates: rates(nil, nil))
            == MenuBarReadingBuilder.placeholder(metric: .network), "network before the first delta is the placeholder")
    func cores(_ rows: [CPUCoreStats]?, usage: Double?) -> PerCoreLoadSample {
        PerCoreLoadSample(timestamp: Date(), usagePercent: usage, cores: rows, performanceCoreCount: 4, efficiencyCoreCount: 4)
    }
    let noCores = builder.reading(metric: .cores, cores: cores(nil, usage: 30), facts: facts)
    check(noCores == MenuBarReadingBuilder.placeholder(metric: .cores, facts: facts), "a sample without cores keeps the placeholder")
    let rows = (0..<8).map { index in
        CPUCoreStats(index: index, kind: index < 4 ? .performance : .efficiency, usagePercent: Double(index * 10))
    }
    let coreReading = builder.reading(metric: .cores, cores: cores(rows, usage: 35.4), facts: facts)
    check(coreReading.graphic == .cores(DSMenuBarCoreBars(performance: [0, 10, 20, 30], efficiency: [40, 50, 60, 70])),
          "core bars split by kind in kernel order")
    check(coreReading.cpuPercent == 35, "core bars carry the total CPU percent")
    check(builder.reading(metric: .cpu, cores: cores(rows, usage: 35), facts: facts) == MenuBarReading()
            && builder.reading(metric: .cpu, rates: rates(1, 1)) == MenuBarReading(),
          "a load-reader metric reads nothing from a narrow sample")

    // Status item content for graphic variants: no glyph, no title, the graphic, spoken text.
    let absent = BatterySnapshot(isPresent: false, availability: .absent)
    for metric in MenuBarMetric.allCases where metric.isGraphic {
        let waiting = StatusItemPresentation.content(metric: metric, battery: absent, reading: nil)
        let expectedTitle = metric == .cpuGraph ? StatusItemPresentation.placeholderTitle : ""
        check(waiting.symbols.isEmpty && waiting.title == expectedTitle && waiting.graphic != nil,
              "graphic variant shows its placeholder image (\(metric.rawValue))")
        check(!waiting.toolTip.isEmpty && !waiting.accessibilityValue.isEmpty, "graphic variant has spoken text (\(metric.rawValue))")
    }
    let dualContent = StatusItemPresentation.content(metric: .cpuMemory, battery: absent, reading: dualA)
    check(dualContent.toolTip == "CPU 23%, memory 71%" && dualContent.accessibilityValue == dualContent.toolTip,
          "cpu and memory tooltip")
    let networkContent = StatusItemPresentation.content(metric: .network, battery: absent, reading: network)
    check(networkContent.toolTip == "Download 2.4 MB/s, upload 184 KB/s", "network tooltip: download first, as the icon")
    check(StatusItemPresentation.changes(from: dualContent,
                                         to: StatusItemPresentation.content(metric: .cpuMemory, battery: absent, reading: dualB)).isEmpty,
          "an unchanged quantised reading touches nothing")
    check(StatusItemPresentation.changes(from: dualContent,
                                         to: StatusItemPresentation.content(metric: .cpuMemory, battery: absent, reading: dualC))
            .contains(.image), "a new whole percent redraws the image")
    // Fixed width: the image does not change size with the reading.
    let widths = Set([dualA, dualC, MenuBarReadingBuilder.placeholder(metric: .cpuMemory)].compactMap { $0.graphic?.width })
    check(widths.count == 1, "cpu and memory image has one width")
    L10n.language = .simplifiedChinese
    let chineseWidths = Set([builder.reading(metric: .cpuMemory, load: load(23.4, 71.2)),
                             MenuBarReadingBuilder.placeholder(metric: .cpuMemory)].compactMap { $0.graphic?.width })
    check(chineseWidths.count == 1, "cpu and memory image has one width in Chinese too")
    L10n.language = .english
    let networkWidths = Set([network, MenuBarReadingBuilder.placeholder(metric: .network)].compactMap { $0.graphic?.width })
    check(networkWidths.count == 1, "network image has one width")
}
