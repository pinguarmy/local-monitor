import Foundation
import AppKit
import BatteryCore
import SystemCore

// Developer mode's composed menu bar: the list of styles (one per metric, checked when read and
// stored), what the recorder reads and delivers for it, the composed content and what it says,
// and an image whose width does not depend on the readings.
@MainActor
func runMenuBarCompositionChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    // Families: every style belongs to exactly one, and a family is added with its first style.
    check(MenuBarMetric.allCases.allSatisfy { style in MenuBarMetric.Family.allCases.filter { $0.styles.contains(style) }.count == 1 },
          "every style draws exactly one metric")
    check(MenuBarMetric.Family.cpu.styles == [.cpu, .cpuGraph, .cores] && MenuBarMetric.Family.memory.styles == [.memory, .cpuMemory]
            && MenuBarMetric.Family.gpu.styles == [.gpu], "CPU in three styles, memory in two, the GPU in one")
    check(MenuBarMetric.Family.allCases.allSatisfy { !$0.label.isEmpty }, "every metric has a name")

    // Validation: order kept, one style per metric (the first wins), unknown names dropped.
    check(MenuBarMetric.composition([.cpuGraph, .memory, .cpu, .network, .cpuMemory]) == [.cpuGraph, .memory, .network],
          "a second style of a metric is dropped")
    check(MenuBarMetric.composition(names: ["network", "bogus", "cores", "cpu", "iconOnly"]) == [.network, .cores, .iconOnly],
          "unknown names are dropped, the order is kept")
    check(MenuBarMetric.composition([]) == nil && MenuBarMetric.composition(names: ["bogus", ""]) == nil, "nothing valid is nothing")
    check(MenuBarMetric.parts(of: [.cores, .network]) == [.cpu, .network] && MenuBarMetric.parts(of: [.battery, .iconOnly]).isEmpty
            && MenuBarMetric.parts(of: [.cpuGraph, .memory]) == [.cpu, .memory], "a composition reads what its styles show")
    check(HarnessOptions(arguments: ["app", "--menu-bar-items", "cpuGraph,memory,network"]).menuBarItems == [.cpuGraph, .memory, .network],
          "--menu-bar-items parsed")
    check(HarnessOptions(arguments: ["app", "--menu-bar-items", "cpu,cpuGraph,bogus"]).menuBarItems == [.cpu]
            && HarnessOptions(arguments: ["app", "--menu-bar-items", "bogus"]).menuBarItems == nil
            && HarnessOptions(arguments: ["app"]).menuBarItems == nil, "--menu-bar-items checked like a stored list")

    runMenuBarItemsSettingsChecks(check)
    runMenuBarMenuChecks(check)
    runGPUNumberChecks(check)
    runComposedFeedChecks(check)
    runComposedContentChecks(check)
    runComposedWidthChecks(check)
    runComposedModelChecks(check)
}

@MainActor
private func runMenuBarItemsSettingsChecks(_ check: (Bool, String) -> Void) {
    let suite = "local-monitor-menu-items-\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { return check(false, "test defaults suite available") }
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = MenuBarSettings(defaults: defaults, hasBattery: false)
    check(settings.composed == nil && settings.items == [.cpu], "nothing composed: developer mode shows the single style")
    check(settings.shown(developerMode: false) == [.cpu] && settings.shown(developerMode: true) == [.cpu],
          "developer mode with nothing composed shows what it shows off")
    settings.setItems([.cpuGraph, .memory, .cpu])
    check(settings.items == [.cpuGraph, .memory] && settings.shown(developerMode: true) == [.cpuGraph, .memory]
            && settings.shown(developerMode: false) == [.cpu], "a composition shows in developer mode only")
    let stored = defaults.data(forKey: MenuBarSettings.itemsKey).flatMap { try? JSONDecoder().decode([String].self, from: $0) }
    check(stored == ["cpuGraph", "memory"], "stored as a JSON array of raw values")
    check(MenuBarSettings(defaults: defaults, hasBattery: false).items == [.cpuGraph, .memory], "read back")
    settings.toggle(.network)
    check(settings.items == [.cpuGraph, .memory, .network], "a style is added at the right end")
    settings.choose(.cores)
    check(settings.items == [.cores, .memory, .network], "another style takes the same place")
    settings.move(.network, by: -1)
    check(settings.items == [.cores, .network, .memory], "moved one place left")
    settings.move(.cpu, by: -1)
    settings.move(.memory, by: 1)
    check(settings.items == [.cores, .network, .memory], "nothing moves past either end")
    settings.toggle(.cpu)
    settings.toggle(.memory)
    check(settings.items == [.network], "metrics are removed")
    settings.toggle(.network)
    check(settings.items == [.network], "the last one stays")
    settings.setItems(nil)
    check(settings.composed == nil && defaults.data(forKey: MenuBarSettings.itemsKey) == nil && settings.items == [.cpu],
          "reset forgets the composition")
    for bad in ["{", "[1, 2]", "[\"bogus\"]", "[]", "\"cpu\""] {
        defaults.set(Data(bad.utf8), forKey: MenuBarSettings.itemsKey)
        check(MenuBarSettings(defaults: defaults, hasBattery: true).composed == nil, "invalid stored JSON is nothing stored: \(bad)")
    }
    defaults.set(Data("[\"memory\",\"memory\",\"bogus\",\"battery\"]".utf8), forKey: MenuBarSettings.itemsKey)
    check(MenuBarSettings(defaults: defaults, hasBattery: true).items == [.memory, .battery], "a stored list is checked when read")
    let overridden = MenuBarSettings(defaults: defaults, hasBattery: true, itemsOverride: [.network, .cpu])
    overridden.toggle(.iconOnly)
    check(overridden.items == [.network, .cpu, .iconOnly]
            && MenuBarSettings(defaults: defaults, hasBattery: true).items == [.memory, .battery],
          "a harness composition is edited for the run, never stored")

    // The pin key of a block in edit mode shows the block's style, and takes it away again.
    check(BlockKind.cpu.menuBarStyle == .cpuGraph && BlockKind.cores.menuBarStyle == .cores
            && BlockKind.systemNetwork.menuBarStyle == .network && BlockKind.gpu.menuBarStyle == .gpu
            && BlockKind.treemap.menuBarStyle == nil && BlockKind.devices.menuBarStyle == nil, "which blocks can be pinned")
    overridden.pin(.cores)
    check(overridden.items == [.network, .cores, .iconOnly], "a pin takes the place of another style of its metric")
    overridden.pin(.cores)
    overridden.pin(.memory)
    check(overridden.items == [.network, .iconOnly, .memory], "pressed again it takes it away; a new metric goes to the right")
}

/// Developer mode's ⋯ menu: the composition in place of the single styles, which never offer the GPU.
@MainActor
private func runMenuBarMenuChecks(_ check: (Bool, String) -> Void) {
    let suite = "local-monitor-menu-bar-menu-\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { return check(false, "test defaults suite available") }
    defer { defaults.removePersistentDomain(forName: suite) }
    L10n.language = .english
    let login = LaunchAtLogin(bundleIdentifier: nil)
    let settings = MenuBarSettings(defaults: defaults, hasBattery: false, itemsOverride: [.cpuGraph, .network])
    let off = CustomPanelState(defaults: defaults, options: HarnessOptions(arguments: ["app", "--developer-mode", "off"]))
    let standard = MoreMenu.shared.makeMenu(launchAtLogin: login, menuBar: settings, custom: off, hasBattery: false)
    check(standard.items.contains { $0.title == L10n.menuBarShows } && !standard.items.contains { $0.title == L10n.menuBar }
            && !standard.items.contains { $0.title == MenuBarMetric.gpu.label },
          "developer mode off: the single styles, as before, without the GPU")
    let on = CustomPanelState(defaults: defaults, options: HarnessOptions(arguments: ["app", "--developer-mode", "on"]))
    func submenu() -> [NSMenuItem] {
        let menu = MoreMenu.shared.makeMenu(launchAtLogin: login, menuBar: settings, custom: on, hasBattery: false)
        check(!menu.items.contains { $0.title == L10n.menuBarShows }, "developer mode: no single styles")
        return menu.items.first { $0.title == L10n.menuBar }?.submenu?.items ?? []
    }
    func perform(_ title: String, _ occurrence: Int = 0) {
        let matches = submenu().filter { $0.title == title }
        guard matches.indices.contains(occurrence) else { return check(false, "menu item \(title)") }
        MoreMenu.shared.performMenuBarAction(matches[occurrence])
    }
    let items = submenu()
    check(items.map { $0.title } == ["CPU", "CPU Usage", "CPU Graph", "CPU Cores", "Move Left", "Move Right",
                                     "Network", "Move Left", "Move Right", "Memory", "GPU", "Icon", "", "Reset"],
          "shown metrics first, left to right, with their styles and moves; then the others; Battery only with a battery")
    check(items.filter { $0.state == .on }.map { $0.title } == ["CPU", "CPU Graph", "Network"], "checked: what is shown")
    check(items.filter { !$0.isSeparatorItem && !$0.isEnabled }.map { $0.title } == ["Move Left", "Move Right"],
          "no move past either end")
    perform("GPU")
    check(settings.items == [.cpuGraph, .network, .gpu], "a metric is added at the right")
    perform("CPU Cores")
    perform("Move Right", 0)
    check(settings.items == [.network, .cores, .gpu], "a style is chosen and a metric moved")
    perform("Network")
    perform("GPU")
    check(settings.items == [.cores], "metrics are removed")
    check(submenu().first { $0.title == "CPU" }?.isEnabled == false && !submenu().contains { $0.title == "Move Left" },
          "the last one cannot be removed and has nowhere to move")
    perform("Reset")
    check(settings.composed == nil && settings.items == [settings.metric], "reset: the single style again")
    check(submenu().last?.isEnabled == false, "nothing to reset")
}

/// The GPU number: a glyph and the utilisation's whole percent, averaged like the CPU's.
@MainActor
private func runGPUNumberChecks(_ check: (Bool, String) -> Void) {
    let absent = BatterySnapshot(isPresent: false, availability: .absent)
    L10n.language = .english
    let content = StatusItemPresentation.content(metric: .gpu, battery: absent, reading: MenuBarReading(gpuPercent: 7))
    check(content.symbols == StatusItemPresentation.gpuSymbols && content.title == " \u{2007}7%" && content.graphic == nil
            && content.toolTip == "Local Monitor · GPU usage 7%" && content.accessibilityValue == "GPU usage 7%",
          "GPU: glyph, padded number, tooltip")
    let waiting = StatusItemPresentation.content(metric: .gpu, battery: absent, reading: nil)
    check(waiting.title == StatusItemPresentation.placeholderTitle && waiting.accessibilityValue == "GPU usage, measuring",
          "GPU before its first reading")
    L10n.language = .simplifiedChinese
    check(L10n.statusItemGPUAccessibilityValue(percentage: "7%") == "GPU 使用率 7%"
            && L10n.statusItemGPUToolTip(percentage: nil) == "本机监控 · GPU 使用率 · 测量中…", "zh GPU text")
    L10n.language = .english
    var feed = MenuBarFeed(metrics: [.gpu], generation: 1)
    _ = feed.consume(makeSystemSnapshot(at: 0, usage: nil, gpu: 4), read: .first, divisor: 2)
    _ = feed.consume(makeSystemSnapshot(at: 2, usage: nil, gpu: 10), read: .tick, divisor: 2)
    let averaged = feed.consume(makeSystemSnapshot(at: 4, usage: nil, gpu: 31), read: .tick, divisor: 2)
    check(averaged?.first?.gpuPercent == 21, "the GPU's utilisation is averaged over the ticks")
}

/// The feed delivers one reading per style, in order, under the single style's rules.
private func runComposedFeedChecks(_ check: (Bool, String) -> Void) {
    var feed = MenuBarFeed(metrics: [.cpu, .memory, .network], generation: 1)
    let first = feed.consume(makeSystemSnapshot(at: 0, usage: nil, memoryUsed: 6), read: .first, divisor: 2)
    check(first?.count == 3 && first?[0] == MenuBarReading() && first?[1].memoryPercent == 75
            && first?[2] == MenuBarReadingBuilder.placeholder(metric: .network), "the first read: one reading per style, in order")
    let warm = feed.consume(makeSystemSnapshot(at: 1, usage: 20, download: 2_000, upload: 1_000, memoryUsed: 6), read: .early, divisor: 2)
    check(warm?[0].cpuPercent == 20 && warm?[2].network?.download?.text == "2.0 K", "an early read is delivered at once")
    let skipped = feed.consume(makeSystemSnapshot(at: 3, usage: 10, download: 2_000, upload: 1_000, memoryUsed: 6), read: .tick, divisor: 2)
    let averaged = feed.consume(makeSystemSnapshot(at: 5, usage: 30, download: 4_000, upload: 1_000, memoryUsed: 6), read: .tick, divisor: 2)
    check(skipped == nil && averaged?[0].cpuPercent == 20 && averaged?[2].network?.download?.text == "2.9 K",
          "then every other tick, averaged")
    _ = feed.consume(makeSystemSnapshot(at: 7, usage: 21, download: 3_000, upload: 1_000, memoryUsed: 6), read: .tick, divisor: 2)
    let same = feed.consume(makeSystemSnapshot(at: 9, usage: 19, download: 3_000, upload: 1_000, memoryUsed: 6), read: .tick, divisor: 2)
    check(same == nil, "readings that draw the same are not delivered")
    _ = feed.consume(makeSystemSnapshot(at: 11, usage: 20, download: 3_000, upload: 1_000, memoryUsed: 7), read: .tick, divisor: 2)
    let memory = feed.consume(makeSystemSnapshot(at: 13, usage: 20, download: 3_000, upload: 1_000, memoryUsed: 7), read: .tick, divisor: 2)
    check(memory?[1].memoryPercent == 88 && memory?[0].cpuPercent == 20, "a change of one style delivers them all")
}

@MainActor
private func runComposedContentChecks(_ check: (Bool, String) -> Void) {
    let present = BatterySnapshot(isPresent: true, percentage: 80, powerSource: "AC Power", isCharging: true)
    let absent = BatterySnapshot(isPresent: false, availability: .absent)
    var builder = MenuBarReadingBuilder()
    let values = MenuBarValues(cpu: 23.4, memory: 71, cores: nil, download: 2_527_000, upload: 188_000)
    // One style is that style, exactly as developer mode off shows it.
    for metric in MenuBarMetric.allCases {
        for reading in [nil, builder.reading(metric: metric, values)] as [MenuBarReading?] {
            for battery in [present, absent] {
                check(StatusItemPresentation.content(items: [metric], battery: battery, readings: reading.map { [$0] })
                        == StatusItemPresentation.content(metric: metric, battery: battery, reading: reading),
                      "one style is the single style (\(metric.rawValue))")
            }
        }
    }
    let items: [MenuBarMetric] = [.network, .iconOnly, .cpu, .battery]
    let readings = items.map { builder.reading(metric: $0, values) }
    for language in AppLanguage.allCases {
        L10n.language = language
        let composed = StatusItemPresentation.content(items: items, battery: present, readings: readings)
        let parts = zip(items, readings).map { StatusItemPresentation.content(metric: $0, battery: present, reading: $1) }
        check(composed.parts.map { $0.symbols } == parts.map { $0.symbols } && composed.parts.map { $0.title } == parts.map { $0.title }
                && composed.parts.map { $0.graphic } == parts.map { $0.graphic }, "each part is its style's content (\(language.rawValue))")
        check(composed.symbols.isEmpty && composed.title.isEmpty && composed.graphic == nil, "a composition is one image")
        check(composed.parts[3].glyphWidth == StatusItemPresentation.chargingGlyphSize.width && composed.parts[2].glyphWidth == nil,
              "the battery keeps room for the bolt")
        let network = L10n.statusItemNetwork(upload: "184 K", download: "2.4 M")
        let cpu = L10n.statusItemCPUAccessibilityValue(percentage: "23%")
        let battery = L10n.statusItemBatteryPart("80%", status: L10n.batteryCharging)
        check(composed.accessibilityValue == L10n.statusItemComposedValue([network, cpu, battery])
                && composed.toolTip == L10n.statusItemComposedToolTip([network, cpu, battery]),
              "tooltip and VoiceOver say every metric shown, left to right; the icon says nothing (\(language.rawValue))")
    }
    L10n.language = .english
    let english = StatusItemPresentation.content(items: items, battery: present, readings: readings)
    check(english.accessibilityValue == "Download 2.4 MB/s, upload 184 KB/s; CPU usage 23%; Battery 80%, Charging",
          "en spoken text: download before upload")
    check(english.toolTip == "Local Monitor · Download 2.4 MB/s, upload 184 KB/s · CPU usage 23% · Battery 80%, Charging", "en tooltip")
    let noBattery = StatusItemPresentation.content(items: [.battery, .iconOnly], battery: absent, readings: nil)
    check(noBattery.accessibilityValue == L10n.appName && noBattery.toolTip == L10n.appName && noBattery.parts.count == 2,
          "without a battery or a number there is only the app's name")
    let waiting = StatusItemPresentation.content(items: [.cpu, .network], battery: absent, readings: nil)
    check(waiting.accessibilityValue == "CPU usage, measuring; Network rates, measuring", "placeholders say they measure")
    L10n.language = .simplifiedChinese
    let chinese = StatusItemPresentation.content(items: [.cpu, .memory], battery: absent,
                                                  readings: [MenuBarReading(cpuPercent: 5), MenuBarReading(memoryPercent: 60)])
    check(chinese.accessibilityValue == "CPU 使用率 5%；内存已用 60%" && chinese.toolTip == "本机监控 · CPU 使用率 5% · 内存已用 60%",
          "zh spoken text and tooltip")
    L10n.language = .english

    // Only a part that draws something new touches the image.
    let before = StatusItemPresentation.content(items: [.cpu, .memory], battery: absent,
                                                 readings: [MenuBarReading(cpuPercent: 5), MenuBarReading(memoryPercent: 60)])
    let same = StatusItemPresentation.content(items: [.cpu, .memory], battery: absent,
                                               readings: [MenuBarReading(cpuPercent: 5), MenuBarReading(memoryPercent: 60)])
    let after = StatusItemPresentation.content(items: [.cpu, .memory], battery: absent,
                                                readings: [MenuBarReading(cpuPercent: 5), MenuBarReading(memoryPercent: 61)])
    check(StatusItemPresentation.changes(from: before, to: same).isEmpty, "an unchanged composition touches nothing")
    check(StatusItemPresentation.changes(from: before, to: after) == [.image, .toolTip, .accessibilityValue],
          "a new number in one part redraws the image")
    let charging = BatterySnapshot(isPresent: true, percentage: 80, powerSource: "AC Power", isCharging: true)
    let unplugged = BatterySnapshot(isPresent: true, percentage: 80, powerSource: "Battery Power", isCharging: false)
    check(StatusItemPresentation.changes(from: StatusItemPresentation.content(items: [.battery, .cpu], battery: charging, readings: nil),
                                         to: StatusItemPresentation.content(items: [.battery, .cpu], battery: unplugged, readings: nil))
            .contains(.image), "unplugging redraws the battery's part")
}

/// The image's width depends on the styles and the machine, never on the readings.
@MainActor
private func runComposedWidthChecks(_ check: (Bool, String) -> Void) {
    let images = StatusItemImageCache()
    // The cores as this Mac reports them, as the reader does: by kind where the chip says which
    // core is which, otherwise every logical core of no kind (an Intel Mac, a virtual machine).
    let facts = MachineFacts.current
    let performance = facts.performanceCores ?? 0
    let efficiency = facts.efficiencyCores ?? 0
    let split = performance + efficiency > 0
    let cores = (0..<(split ? performance + efficiency : max(1, facts.logicalCores ?? 1))).map { index in
        CPUCoreStats(index: index, kind: split ? (index < performance ? .performance : .efficiency) : .unknown, usagePercent: nil)
    }
    let percents: [Double?] = [nil, 0, 0.4, 5, 9.6, 10, 42, 99.5, 100, 140]
    let rates: [Double?] = [nil, 0, 512, 999 * 1024, 1_000 * 1024, 9.96 * 1_048_576, 123 * 1_048_576, 1.2e9, 999 * 1_073_741_824, 5e12]
    let batteries = [
        BatterySnapshot(isPresent: true, percentage: 5, powerSource: "Battery Power", isCharging: false),
        BatterySnapshot(isPresent: true, percentage: 100, powerSource: "AC Power", isCharging: true),
        BatterySnapshot(isPresent: true, percentage: 100, powerSource: "AC Power", isCharging: false),
        BatterySnapshot(isPresent: false, availability: .unknown, readErrors: [.registryUnavailable]),
    ]
    let compositions: [[MenuBarMetric]] = MenuBarMetric.Family.cpu.styles.flatMap { cpu in
        MenuBarMetric.Family.memory.styles.map { memory in [cpu, memory, .gpu, .network, .battery, .iconOnly] }
    }
    for language in AppLanguage.allCases {
        L10n.language = language
        for items in compositions {
            var widths = Set<CGFloat>()
            var builder = MenuBarReadingBuilder()
            for (index, percent) in percents.enumerated() {
                let values = MenuBarValues(cpu: percent, memory: percents[(index + 3) % percents.count],
                                           cores: cores.map { CPUCoreStats(index: $0.index, kind: $0.kind, usagePercent: percent) },
                                           download: rates[index], upload: rates[(index + 5) % rates.count],
                                           gpu: percents[(index + 7) % percents.count])
                let readings = items.map { builder.reading(metric: $0, values) }
                for battery in batteries {
                    let content = StatusItemPresentation.content(items: items, battery: battery, readings: readings)
                    widths.insert(DSMenuBarComposition.size(images.slots(content.parts)).width)
                }
            }
            let waiting = StatusItemPresentation.content(items: items, battery: batteries[0], readings: nil)
            widths.insert(DSMenuBarComposition.size(images.slots(waiting.parts)).width)
            let name = items.map { $0.rawValue }.joined(separator: "+")
            check(widths.count == 1, "one width for every reading: \(name) (\(language.rawValue)) \(widths.sorted())")
            check(widths.allSatisfy { $0 == $0.rounded() }, "whole points: \(name)")
        }
    }
    L10n.language = .english

    // The drawing: a template image of exactly that width, inked, black only.
    let content = StatusItemPresentation.content(items: [.cpuGraph, .memory, .network], battery: batteries[1],
                                                 readings: [MenuBarReading(cpuPercent: 23, graphic: .sparkline(DSMenuBarSparkline(samples: [10, 30, 20]))),
                                                            MenuBarReading(memoryPercent: 71),
                                                            MenuBarReadingBuilder.placeholder(metric: .network)])
    let slots = images.slots(content.parts)
    let size = DSMenuBarComposition.size(slots)
    check(size.height == DSMenuBar.height && slots.count == 3 && slots[0].glyph == nil && slots[1].glyph != nil,
          "graphic parts have no glyph, number parts do")
    check(abs(size.width - (slots.reduce(0) { $0 + $1.width } + 2 * DSMenuBarComposition.gap)) < 0.001, "slots and gaps add up")
    check(DSMenuBarComposition.image(slots).isTemplate && DSMenuBarComposition.image(slots).size == size, "a template image of that size")
    for scale in [1, 2] as [CGFloat] {
        let bitmap = DSMenuBar.render(size: size, scale: scale) { DSMenuBarComposition.draw(slots, in: $0) }
        var inked = 0
        var coloured = 0
        if let bitmap, let data = bitmap.dataProvider?.data, let bytes = CFDataGetBytePtr(data) {
            for y in 0..<bitmap.height {
                for x in 0..<bitmap.width {
                    let offset = y * bitmap.bytesPerRow + x * 4
                    if bytes[offset + 3] > 0 { inked += 1 }
                    if bytes[offset] != 0 || bytes[offset + 1] != 0 || bytes[offset + 2] != 0 { coloured += 1 }
                }
            }
        }
        check(bitmap?.width == Int(size.width * scale) && inked > 0 && coloured == 0, "drawn as a template at \(Int(scale))x")
    }
}

/// With the recorder off and the panel closed, the recorder reads only what the composition
/// shows, and delivers one reading per style.
@MainActor
private func runComposedModelChecks(_ check: (Bool, String) -> Void) {
    let parts = Locked<[SystemReadParts]>([])
    let monitor = MonitorModel(processRead: { emptyProcesses() }, usesDeviceMonitor: false, systemReadParts: { requested in
        parts.update { $0.append(requested) }
        return makeSystemSnapshot(at: Date().timeIntervalSince1970, usage: 42, download: 2_048, upload: 1_024, memoryUsed: 6)
    })
    monitor.setMenuBarItems([.battery, .iconOnly])
    pumpMainRunLoop(timeout: 0.4) { false }
    check(parts.get().isEmpty && monitor.menuBar.readings == nil, "battery and icon: nothing is read")
    monitor.setMenuBarItems([.cores, .network])
    check(pumpMainRunLoop(timeout: 3) { monitor.menuBar.readings?.count == 2 }, "a composition gets its readings")
    check(parts.get().allSatisfy { $0 == [.cpu, .network] } && monitor.recorder.currentHistory().isEmpty,
          "the per-core ticks and the interface counters only, nothing recorded")
    monitor.setMenuBarItems([.memory, .cores, .network])
    check(monitor.menuBar.readings == nil, "a new composition drops the old readings")
    check(pumpMainRunLoop(timeout: 2) { monitor.menuBar.readings?.count == 3 && monitor.menuBar.readings?[0].memoryPercent == 75 },
          "and gets the latest read at once, in its order")
    check(pumpMainRunLoop(timeout: 2) { parts.get().last == [.cpu, .memory, .network] }, "memory is read once it is shown")
    monitor.setMenuBarMetric(.memory)
    check(pumpMainRunLoop(timeout: 2) { monitor.menuBar.readings?.count == 1 && monitor.menuBar.reading?.memoryPercent == 75 },
          "back to one style: one reading")
    monitor.setMenuBarItems([.gpu, .iconOnly])
    check(pumpMainRunLoop(timeout: 2) { parts.get().last == .gpu }, "the GPU number reads the accelerator's statistics only")
    monitor.stopRecorder()
}
