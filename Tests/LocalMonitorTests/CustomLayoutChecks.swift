import Foundation
import AppKit
import SwiftUI
import BatteryCore
import SystemCore

// Developer mode: the packer, the layout's JSON and validation, the Default layout against the
// standard tabs, the demand of a tab and the model following it, the edits with undo, and every
// block at every size fitting its frame in both languages.

@MainActor
func runCustomLayoutChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    runGridPackerChecks(check)
    runLayoutCodingChecks(check)
    runDefaultLayoutChecks(check)
    runLayoutEditChecks(check)
    runDeveloperDemandChecks(check)
    runBlockFitChecks(check)
    runHeatStripRowChecks(check)
    L10n.language = .english
}

private func size(_ width: Int, _ height: Int) -> BlockSize { BlockSize(width: width, height: height) }

private func place(_ column: Int, _ row: Int, _ width: Int, _ height: Int, section: Bool = false) -> GridPlacement {
    GridPlacement(column: column, row: row, width: width, height: height, isSection: section)
}

@MainActor
private func runGridPackerChecks(_ check: (Bool, String) -> Void) {
    let tiles = GridPacker.pack([size(1, 1), size(1, 1), size(1, 1), size(1, 1), size(1, 1)], columns: 4)
    check(tiles == [place(0, 0, 1, 1), place(1, 0, 1, 1), place(2, 0, 1, 1), place(3, 0, 1, 1), place(0, 1, 1, 1)],
          "pack: small blocks fill a row, then the next")
    let dense = GridPacker.pack([size(2, 1), size(4, 2), size(1, 1)], columns: 4)
    check(dense == [place(0, 0, 2, 1), place(0, 1, 4, 2), place(2, 0, 1, 1)], "pack: a later small block fills the hole above")
    let narrowed = GridPacker.pack([size(8, 2), size(2, 2)], columns: 4)
    check(narrowed == [place(0, 0, 4, 2), place(0, 2, 2, 2)], "pack: a block wider than the grid is narrowed to it")
    let sections = GridPacker.pack([size(1, 1), .section, size(1, 1), .section], columns: 4)
    check(sections == [place(0, 0, 1, 1), place(0, 1, 4, 1, section: true), place(1, 0, 1, 1), place(0, 2, 4, 1, section: true)],
          "pack: a section takes a row of its own")
    let wide = GridPacker.pack([size(4, 2), size(2, 2), size(8, 2), size(1, 1)], columns: 8)
    check(wide == [place(0, 0, 4, 2), place(4, 0, 2, 2), place(0, 2, 8, 2), place(6, 0, 1, 1)], "pack: eight columns")
    // Nothing overlaps and nothing leaves the grid.
    let mixed = (0..<30).map { index in [size(1, 1), size(2, 1), size(4, 2), size(2, 2), size(4, 3), .section][index % 6] }
    for columns in [4, 6, 8, 12] {
        let placements = GridPacker.pack(mixed, columns: columns)
        var cells = Set<Int>()
        var overlaps = false
        for placement in placements {
            for row in placement.row..<(placement.row + placement.height) {
                for column in placement.column..<(placement.column + placement.width) {
                    overlaps = overlaps || !cells.insert(row * 100 + column).inserted
                }
            }
        }
        check(!overlaps && placements.allSatisfy { $0.column >= 0 && $0.column + $0.width <= columns },
              "pack: no overlap, inside \(columns) columns")
    }
    check(CustomGrid.columns(width: 420) == 4 && CustomGrid.columns(width: 808) == 8 && CustomGrid.columns(width: 300) == 4
            && CustomGrid.columns(width: 3000) == 12 && CustomGrid.panelWidth(columns: 4) == MonitorPanel.size.width,
          "window columns: what fits inside the insets, 4 to 12; four make the popover")
}

@MainActor
private func runLayoutCodingChecks(_ check: (Bool, String) -> Void) {
    let standard = CustomLayout.standard
    check(CustomLayout.decode(standard.json) == standard, "codable: the Default layout round-trips")
    var custom = CustomLayout(tabs: [LayoutTab(name: "Mine", items: [LayoutItem(.cpu, size: size(8, 2), range: .oneHour),
                                                                     LayoutItem(.gpu, size: size(2, 2)),
                                                                     LayoutItem(.systemNetwork)])])
    custom.tabs.append(LayoutTab(page: .power, items: [LayoutItem(.battery, size: size(2, 2))]))
    check(CustomLayout.decode(custom.json) == custom, "codable: names, sizes, ranges and pages round-trip")
    let text = String(decoding: custom.json, as: UTF8.self)
    check(text.contains("\"range\" : \"1h\"") && text.contains("\"kind\" : \"system.network\"") && !text.contains("\"id\""),
          "codable: readable JSON without the views' ids")

    func decode(_ json: String) -> CustomLayout? { CustomLayout.decode(Data(json.utf8)) }
    let filtered = decode("""
        {"version": 1, "tabs": [{"name": "  A tab name that is far too long to keep  ", "items": [
          {"kind": "cpu", "w": 4, "h": 2, "range": "10m"}, {"kind": "nope"}, {"kind": "gpu", "w": 3, "h": 3},
          {"kind": "memory", "w": 4}, {"kind": "system.cpu"}, {"kind": "load", "w": 1, "h": 1},
          {"kind": "network", "w": 8, "h": 2, "range": "5y"}]}]}
        """)
    let items = filtered?.tabs.first?.items ?? []
    check(items.map { $0.kind } == [.cpu, .systemCPU, .network] && items.first?.range == .tenMinutes
            && items.last?.range == .twoMinutes && items[1].size == .section,
          "validation: unknown kinds and sizes are dropped, a bad range is the default")
    check(filtered?.tabs.first?.name == String("A tab name that is far too long to keep".prefix(CustomLayout.maxNameLength)),
          "validation: names are trimmed and cut")
    check(decode("{\"version\": 2, \"tabs\": [{\"items\": []}]}") == nil && decode("{\"version\": 1, \"tabs\": []}") == nil
            && decode("not json") == nil && decode("{\"tabs\": []}") == nil,
          "validation: another version, no tab or no layout at all is refused")
    let many = (0..<12).map { _ in "{\"items\": [{\"kind\": \"cpu\"}]}" }.joined(separator: ",")
    check(decode("{\"version\": 1, \"tabs\": [\(many)]}")?.tabs.count == CustomLayout.maxTabs, "validation: at most 8 tabs")
    for kind in BlockKind.allCases {
        check(!kind.sizes.isEmpty && kind.sizes.allSatisfy { $0.isSection || ($0.width >= 1 && $0.width <= 8 && $0.height >= 1) },
              "registry: \(kind.rawValue) has sizes on the grid")
        let processes = kind.demand.processes != nil || kind.demand.link || kind.demand.sensors
        check(!processes || kind.demand.system, "registry: \(kind.rawValue) asks for the system reads its reads ride on")
    }
}

@MainActor
private func runDefaultLayoutChecks(_ check: (Bool, String) -> Void) {
    let standard = CustomLayout.standard
    check(standard.tabs.map { $0.page } == MonitorPage.allCases.map { Optional($0) }, "Default: the four standard tabs in order")
    for (tab, page) in zip(standard.tabs, MonitorPage.allCases) {
        check(tab.items.allSatisfy { $0.kind.isSection && $0.size == .section } && !tab.items.isEmpty,
              "Default (\(page.rawValue)): made of that tab's sections")
        check(tab.demand == SamplingDemand.page(page), "Default (\(page.rawValue)): reads exactly what the standard tab reads")
        for language in AppLanguage.allCases {
            L10n.language = language
            check(tab.title == page.label, "Default (\(page.rawValue)): the tab's own name (\(language.rawValue))")
        }
        L10n.language = .english
    }
    check(BlockKind.sections(of: .system).count == SystemSection.allCases.count
            && BlockKind.sections(of: .memory).count == MemorySection.allCases.count
            && BlockKind.sections(of: .power).count == PowerSection.allCases.count,
          "Default: one block for every section of the System, Memory and Power tabs")
    let mixed = LayoutTab(items: [LayoutItem(.cpu), LayoutItem(.devices)])
    check(mixed.demand == SamplingDemand(system: true, devices: true, peripherals: true) && !mixed.demand.power,
          "demand: a CPU block and a device block read the system and devices, not the battery")
    check(LayoutTab().demand == .none, "demand: an empty tab reads nothing")
    check(LayoutTab(items: [LayoutItem(.topCPU), LayoutItem(.treemap)]).demand.processes == .list,
          "demand: the faster process cadence wins")
}

@MainActor
private func runLayoutEditChecks(_ check: (Bool, String) -> Void) {
    let suite = "LocalMonitorChecks.customLayout"
    guard let defaults = UserDefaults(suiteName: suite) else { return check(false, "edits: test defaults") }
    defaults.removePersistentDomain(forName: suite)
    let store = CustomLayoutStore(defaults: defaults)
    check(store.layout == .standard && !store.canUndo, "edits: a new store starts from Default")
    store.addTab()
    check(store.layout.tabs.count == 5 && store.selectedTab == 4 && store.tab.title == L10n.newTab, "edits: a new tab is selected")
    let before = store.layout
    let cpu = store.add(.cpu)
    let after = store.layout
    check(store.tab.items.map { $0.kind } == [.cpu], "edits: a block is added in its default size")
    store.undo()
    check(store.layout == before, "undo: back to the layout before the edit")
    store.redo()
    check(store.layout == after && !store.canRedo, "redo: forward to the layout after it")
    guard let id = store.tab.items.first?.id ?? cpu else { return check(false, "edits: the block") }
    store.add(.gpu)
    store.add(.machine, at: 0)
    check(store.tab.items.map { $0.kind } == [.machine, .cpu, .gpu], "edits: a block is inserted where it was dropped")
    store.move(id, by: -1)
    check(store.tab.items.map { $0.kind } == [.cpu, .machine, .gpu], "edits: a block moves one place")
    store.cycleSize(id, columns: 4)
    check(store.item(id)?.size == size(2, 2), "edits: the badge steps to the next size that fits four columns")
    store.cycleSize(id, columns: 4)
    check(store.item(id)?.size == size(4, 2), "edits: and round to the first")
    store.resize(id, to: size(3, 3))
    check(store.item(id)?.size == size(4, 2), "edits: a size the block does not take is refused")
    store.setRange(id, .oneDay)
    check(store.item(id)?.range == .oneDay, "edits: a chart's range is part of the layout")
    store.remove(id)
    check(store.tab.items.map { $0.kind } == [.machine, .gpu], "edits: × removes the block")
    store.renameTab(4, to: "  Mine  ")
    store.renameTab(0, to: L10n.pageLabel(.system))
    check(store.layout.tabs[4].name == "Mine" && store.layout.tabs[0].name.isEmpty, "edits: rename; a tab's own name stays its own")
    store.select(tab: 4)
    store.deleteTab(1)
    check(store.layout.tabs.count == 4 && store.selectedTab == 3 && store.tab.name == "Mine", "edits: deleting a tab keeps the selection")
    for _ in 0..<5 { store.deleteTab(0) }
    check(store.layout.tabs.count == 1, "edits: the last tab stays")
    check(!store.paste("{\"version\": 1}") && store.layout.tabs.count == 1, "paste: not a layout changes nothing")
    check(store.paste(String(decoding: CustomLayout.standard.json, as: UTF8.self)) && store.layout == .standard,
          "paste: a layout replaces this one")
    store.undo()
    check(store.layout.tabs.count == 1, "undo: a paste is undone")
    store.reset()
    check(store.layout == .standard, "reset: back to Default")
    let stored = defaults.data(forKey: CustomLayoutStore.defaultsKey).flatMap(CustomLayout.decode)
    check(stored == .standard && CustomLayoutStore(defaults: defaults).layout == .standard, "edits are stored as they happen")
    for index in 0..<60 { store.renameTab(0, to: "T\(index)") }
    check(store.undoStack.count == CustomLayoutStore.undoLimit, "undo keeps the last 50 edits")
    let override = CustomLayoutStore(defaults: defaults, override: CustomLayout(tabs: [LayoutTab()]))
    override.add(.cpu)
    check(CustomLayoutStore(defaults: defaults).layout.tabs.count == 4, "a harness layout is never stored")
    defaults.removePersistentDomain(forName: suite)
}

@MainActor
private func runDeveloperDemandChecks(_ check: (Bool, String) -> Void) {
    let suite = "LocalMonitorChecks.developerMode"
    guard let defaults = UserDefaults(suiteName: suite) else { return check(false, "developer mode: test defaults") }
    defaults.removePersistentDomain(forName: suite)
    let state = CustomPanelState(defaults: defaults, options: HarnessOptions(arguments: []))
    let monitor = MonitorModel(systemRead: { makeSystemSnapshot(at: 1, usage: 1) }, processRead: { emptyProcesses() },
                               usesDeviceMonitor: false)
    let battery = BatteryModel(read: { BatterySnapshot(isPresent: true, percentage: 50, powerSource: "AC Power", isCharging: false) })
    monitor.battery = battery
    state.attach(monitor)
    check(!state.developer.enabled && monitor.demandOverride == nil, "developer mode off by default: the standard panel's reads")
    monitor.select(.memory)
    monitor.updateVisibility(true)
    check(monitor.isSampling && monitor.isSamplingProcesses && !monitor.isBatteryTimerRunning,
          "developer mode off: the Memory tab reads as before")
    monitor.stop()
    state.developer.setEnabled(true)
    check(monitor.demandOverride == SamplingDemand.page(.system) && defaults.bool(forKey: DeveloperModeSettings.defaultsKey),
          "developer mode on: Default's first tab reads what the System tab does; the choice is stored")
    check(state.layout.paste("{\"version\": 1, \"tabs\": [{\"items\": [{\"kind\": \"cpu\", \"w\": 2, \"h\": 2}, {\"kind\": \"devices\"}]}]}"),
          "developer mode: a tab with a CPU block and a device block")
    check(monitor.demandOverride == SamplingDemand(system: true, devices: true, peripherals: true), "the model follows the tab")
    monitor.updateVisibility(true)
    check(monitor.isSampling && !monitor.isSamplingProcesses && !monitor.isBatteryTimerRunning
            && monitor.extras.accessoryReadCount == 0,
          "visible: system reads for the CPU block; no process list, battery timer or accessory read")
    check(monitor.isWatchingPeripherals, "visible: the device block watches the peripherals")
    monitor.stop()
    check(!monitor.isSampling && !monitor.isWatchingPeripherals && !monitor.isBatteryTimerRunning && !monitor.isSamplingProcesses,
          "hidden: nothing is read")
    state.layout.reset()
    state.layout.select(tab: 2)
    check(monitor.demandOverride == SamplingDemand.page(.power), "selecting a tab changes the demand")
    state.setEditing(true)
    state.developer.setEnabled(false)
    check(monitor.demandOverride == nil && !state.editing, "developer mode off again: the standard panel, out of edit mode")
    withExtendedLifetime(battery) {}
    defaults.removePersistentDomain(forName: suite)
}

// MARK: - Fit

/// A block's ideal size: its texts at full length, its instruments at their own sizes.
@MainActor
private func idealSize(_ view: some View) -> CGSize {
    NSHostingView(rootView: view.fixedSize()).fittingSize
}

@MainActor
private func runBlockFitChecks(_ check: (Bool, String) -> Void) {
    _ = NSApplication.shared
    for language in AppLanguage.allCases {
        L10n.language = language
        let monitor = MonitorModel(initialDevices: PreviewFixtures.devices, initialSystem: PreviewFixtures.system,
                                   initialProcesses: PreviewFixtures.processes, initialPowerHistory: PreviewFixtures.powerHistory,
                                   extras: PreviewFixtures.extras, usesDeviceMonitor: false, previewSampling: true,
                                   initialRecorded: PreviewFixtures.recorded)
        monitor.seedPeripherals(PreviewFixtures.peripherals)
        let battery = BatteryModel(read: { PreviewFixtures.battery })
        let context = BlockContext(monitor: monitor, battery: battery, pages: PanelPageStates(), ui: PanelUIState(), showMemory: {})
        for kind in BlockKind.allCases where !kind.isSection {
            for blockSize in kind.sizes {
                let room = CustomGrid.room(width: blockSize.width)
                let ideal = idealSize(BlockView(item: LayoutItem(kind, size: blockSize), size: blockSize, room: room,
                                                context: context))
                let height = CustomGrid.contentHeight(rows: blockSize.height)
                check(ideal.width <= room + 0.5 && ideal.height <= height + 0.5 && ideal.height > 10,
                      "fit (\(language.rawValue)): \(kind.rawValue) \(blockSize.width)×\(blockSize.height) is \(Int(ideal.width))×\(Int(ideal.height)) in \(Int(room))×\(Int(height))")
            }
        }
        // Tiles: every label and value in its share of the block (they do not widen the row).
        let snapshot = PreviewFixtures.system
        let power = PowerPageModel.make(battery: PreviewFixtures.battery, history: PreviewFixtures.powerHistory,
                                        historyInterval: 5, systemPower: nil)
        let groups: [(BlockKind, [Int: [DSTile]])] = [
            (.machine, Dictionary(uniqueKeysWithValues: [4, 2, 1].map {
                ($0, MachineBlock.tiles(snapshot, temperatures: PreviewFixtures.extras.temperatures, width: $0))
            })),
            (.health, [4: PowerBlock.tiles(power.health?.tiles ?? [], kind: .health, width: 4),
                       2: PowerBlock.tiles(power.health?.tiles ?? [], kind: .health, width: 2)]),
            (.electrical, [4: PowerBlock.tiles(power.electrical, kind: .electrical, width: 4),
                           2: PowerBlock.tiles(power.electrical, kind: .electrical, width: 2)]),
        ]
        for (kind, byWidth) in groups {
            for (width, tiles) in byWidth where !tiles.isEmpty {
                let pitch = CustomGrid.room(width: width) / CGFloat(tiles.count)
                for (index, tile) in tiles.enumerated() {
                    let tileRoom = pitch - (index == 0 ? 0 : 13)
                    let label = DSTextRole.tileLabel.style.width(of: tile.label)
                    let value = DSStatTile.valueWidth(tile.value) ?? DSTextRole.word.style.width(of: tile.value.spoken) + 41
                    check(label <= tileRoom && value <= tileRoom,
                          "fit (\(language.rawValue)): \(kind.rawValue) tile \(tile.label) in a \(width)-column block")
                }
            }
        }
        withExtendedLifetime(battery) {}
    }
    L10n.language = .english
}

/// The heat strip block keeps a row per core while its height has room for the strip's own
/// row pitch and shows the cluster averages below that: rows are never set closer than their
/// labels need.
@MainActor
private func runHeatStripRowChecks(_ check: (Bool, String) -> Void) {
    let row = [Double?](repeating: 40, count: 60)
    for (performance, efficiency) in [(4, 4), (4, 6), (6, 6), (10, 4), (12, 4), (16, 8), (0, 8)] {
        let cpu = SystemPage.CPU(value: "40", samples: [], times: [], historyLabel: "2 min", performance: [], efficiency: [],
                                 other: [], heatPerformance: Array(repeating: row, count: performance),
                                 heatEfficiency: Array(repeating: row, count: efficiency), heatOther: [], top: [])
        for rows in [1, 2, 3] {
            let height = BlockMetrics.body(rows: rows)
            let strip = CoresBlock.heatStrip(cpu, width: CustomGrid.room(width: 4), height: height)
            let layout = strip.layout
            let font = NSFont.monospacedSystemFont(ofSize: layout.rowPitch < 10 ? 8 : 9, weight: .regular)
            check(layout.size.height <= height && layout.rowPitch >= font.capHeight.rounded(.up) + 2,
                  "heat strip \(performance)P+\(efficiency)E in \(rows) rows: \(layout.rowCount) rows \(layout.rowPitch) pt apart")
        }
    }
}
