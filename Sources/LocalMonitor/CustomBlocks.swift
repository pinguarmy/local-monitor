import SwiftUI
import SystemCore
import BatteryCore
import DeviceCore

// The blocks of a custom layout. A section block is a section of a standard tab, drawn by the
// same view with the same page model; a compact block is one of those sections' instruments on
// the grid, at its own size or reduced (fewer gauge segments, a narrower chart). Every block
// observes only the stores it draws, like the pages.

/// What blocks read their data from: the app's (or a preview's) model and the panel's state.
@MainActor
struct BlockContext {
    let monitor: MonitorModel
    let battery: BatteryModel
    let pages: PanelPageStates
    let ui: PanelUIState
    /// The System memory line's chevron: shows the first tab with the Memory sections.
    let showMemory: () -> Void
}

/// Height of a section header and the gap under it.
enum BlockMetrics {
    static let header: CGFloat = DSGrid.headerHeight + DSGrid.headerGap

    /// What a block `rows` high leaves under its header.
    static func body(rows: Int) -> CGFloat { CustomGrid.contentHeight(rows: rows) - header }
}

/// One block. `size` is its size on this grid (a wide block narrowed to a narrow grid) and
/// `room` the width its content has.
@MainActor
struct BlockView: View {
    let item: LayoutItem
    let size: BlockSize
    let room: CGFloat
    let context: BlockContext

    var body: some View {
        let monitor = context.monitor
        let pages = context.pages
        // One view, whatever the block draws: the grid places and frames each block as a whole
        // (a section such as the System tab's CPU is a history row and a section).
        VStack(alignment: .leading, spacing: 0) {
            content(monitor: monitor, pages: pages)
        }
    }

    @ViewBuilder
    private func content(monitor: MonitorModel, pages: PanelPageStates) -> some View {
        switch item.kind {
        case .systemCPU, .systemMemory, .systemNetwork, .systemGPUDisk, .systemMachine:
            SystemSectionBlock(section: Self.systemSection(item.kind), store: monitor.systemStore, processes: monitor.processStore,
                               extras: monitor.extrasStore, range: pages.range, context: context)
        case .memoryUsed, .memoryApps, .memoryTable:
            MemorySectionBlock(section: item.kind == .memoryUsed ? .used : item.kind == .memoryApps ? .apps : .table,
                               store: monitor.systemStore, processes: monitor.processStore, state: pages.memory,
                               range: pages.range, context: context)
        case .powerBattery, .powerFlow, .powerHistory, .powerHealth, .powerElectrical, .powerNotes:
            PowerSectionBlock(section: Self.powerSection(item.kind), battery: context.battery, store: monitor.systemStore,
                              extras: monitor.extrasStore, range: pages.range, context: context)
        case .devicesPhone, .devicesBluetooth, .devicesUSB, .devicesDisplays, .devicesAudio, .devicesControllers, .devicesNote:
            DevicesSectionBlock(kind: item.kind, store: monitor.deviceStore, extras: monitor.extrasStore,
                                peripherals: monitor.peripheralStore, settings: monitor.deviceSettings, context: context)
        case .cpu, .memory, .network:
            ChartBlock(item: item, size: size, room: room, store: monitor.systemStore, context: context)
        case .cores, .heat:
            CoresBlock(kind: item.kind, size: size, room: room, store: monitor.systemStore)
        case .gpu, .disk:
            CellBlock(kind: item.kind, size: size, room: room, store: monitor.systemStore, ui: context.ui)
        case .machine:
            MachineBlock(size: size, room: room, store: monitor.systemStore, extras: monitor.extrasStore, ui: context.ui)
        case .topCPU, .topMemory:
            TopLineBlock(kind: item.kind, processes: monitor.processStore, state: pages.system)
        case .composition:
            CompositionBlock(size: size, room: room, store: monitor.systemStore)
        case .treemap, .processes:
            AppsBlock(kind: item.kind, size: size, room: room, processes: monitor.processStore, state: pages.memory)
        case .battery, .flow, .powerChart, .health, .electrical:
            PowerBlock(kind: item.kind, size: size, room: room, battery: context.battery, store: monitor.systemStore,
                       extras: monitor.extrasStore, ui: context.ui)
        case .accessories, .devices:
            DeviceListBlock(kind: item.kind, size: size, room: room, store: monitor.deviceStore, extras: monitor.extrasStore,
                            peripherals: monitor.peripheralStore, settings: monitor.deviceSettings, ui: context.ui)
        case .thermalPressure, .inputIdle, .processCounts, .capture:
            ActivityTilesBlock(kind: item.kind, size: size, room: room, activity: monitor.activityStore, ui: context.ui)
        case .gpuApps:
            GPUAppsBlock(activity: monitor.activityStore)
        case .sleepWake:
            SleepWakeBlock(size: size, room: room, activity: monitor.activityStore, store: monitor.systemStore,
                           range: context.pages.range)
        case .purgeable:
            PurgeableBlock(room: room, store: monitor.systemStore, activity: monitor.activityStore, ui: context.ui)
        }
    }

    static func systemSection(_ kind: BlockKind) -> SystemSection {
        switch kind {
        case .systemMemory: return .memory
        case .systemNetwork: return .network
        case .systemGPUDisk: return .gpuDisk
        case .systemMachine: return .machine
        default: return .cpu
        }
    }

    static func powerSection(_ kind: BlockKind) -> PowerSection {
        switch kind {
        case .powerFlow: return .flow
        case .powerHistory: return .history
        case .powerHealth: return .health
        case .powerElectrical: return .electrical
        case .powerNotes: return .notes
        default: return .battery
        }
    }
}

// MARK: - Sections of the standard tabs

@MainActor
private struct SystemSectionBlock: View {
    let section: SystemSection
    @ObservedObject var store: SystemStore
    @ObservedObject var processes: ProcessStore
    @ObservedObject var extras: ExtrasStore
    @ObservedObject var range: ChartRangeState
    let context: BlockContext

    var body: some View {
        let pages = context.pages
        let page = SystemPageView.page(store: store, processes: processes, extras: extras, state: pages.system,
                                       range: range.range, only: section)
        SystemSectionView(section: section, page: page, store: store, state: pages.system, hover: pages.hover,
                          ui: context.ui, range: range, showMemory: context.showMemory, ruled: false)
    }
}

@MainActor
private struct MemorySectionBlock: View {
    let section: MemorySection
    @ObservedObject var store: SystemStore
    @ObservedObject var processes: ProcessStore
    @ObservedObject var state: MemoryPageState
    @ObservedObject var range: ChartRangeState
    let context: BlockContext

    var body: some View {
        let apps = state.apps(from: processes)
        let selected = range.range
        let page = MemoryPageModel.make(snapshot: store.snapshot, history: store.window(selected), processes: processes.snapshot,
                                        apps: apps, carried: store.carried, range: selected)
        MemorySectionView(section: section, page: page, apps: apps, content: state.table(from: processes),
                          isSampling: store.isSampling, processes: processes, state: state, hover: context.pages.hover,
                          ui: context.ui, range: range, ruled: false, activity: context.monitor.activityStore)
    }
}

@MainActor
private struct PowerSectionBlock: View {
    let section: PowerSection
    @ObservedObject var battery: BatteryModel
    @ObservedObject var store: SystemStore
    @ObservedObject var extras: ExtrasStore
    @ObservedObject var range: ChartRangeState
    let context: BlockContext

    var body: some View {
        let selected = range.range
        let page = PowerPageModel.make(battery: battery.snapshot, history: store.window(selected), range: selected,
                                       systemPower: extras.readings.systemPower)
        PowerSectionView(section: section, page: page, hover: context.pages.hover, ui: context.ui, range: range, ruled: false)
    }
}

@MainActor
private struct DevicesSectionBlock: View {
    let kind: BlockKind
    @ObservedObject var store: DeviceStore
    @ObservedObject var extras: ExtrasStore
    @ObservedObject var peripherals: PeripheralStore
    @ObservedObject var settings: DeviceViewSettings
    let context: BlockContext

    var body: some View {
        if kind == .devicesNote {
            DSSection(showsRule: false) { DSCaption(text: L10n.deviceNote + L10n.sentenceGap + L10n.peripheralNote) }
        } else {
            let page = DevicesPageModel.make(snapshot: store.snapshot, showsProgress: store.showsProgress,
                                             accessories: extras.readings.accessories, peripherals: peripherals.readings,
                                             hidesNames: settings.hidesNames, showsAllBluetooth: settings.showsAllBluetooth)
            if let section = Self.section(kind, of: page) {
                DSSection(showsRule: false) {
                    DevicesSectionView(section: section, page: page, hasSnapshot: store.snapshot != nil, ui: context.ui) {
                        [monitor = context.monitor] in monitor.setShowsAllBluetooth($0)
                    }
                }
            }
        }
    }

    /// The section this block shows, when the page shows it; the iPhone block also says when
    /// nothing at all was found.
    static func section(_ kind: BlockKind, of page: DevicesPage) -> DevicesPage.Section? {
        let wanted: [DevicesPage.Section]
        switch kind {
        case .devicesPhone: wanted = [.empty, .phone]
        case .devicesBluetooth: wanted = [.bluetooth]
        case .devicesUSB: wanted = [.usb]
        case .devicesDisplays: wanted = [.displays]
        case .devicesAudio: wanted = [.audio]
        case .devicesControllers: wanted = [.controllers]
        default: wanted = []
        }
        return page.visibleSections.first { wanted.contains($0) }
    }
}

// MARK: - Charts

/// The range toggle of a chart block, in its header.
@MainActor
private struct BlockRangeToggle: View {
    let item: LayoutItem
    let context: BlockContext

    var body: some View {
        DSViewToggle(labels: ChartRange.allCases.map { $0.label }, selection: item.range.rawValue,
                     spoken: ChartRange.allCases.map { L10n.chartRangeSpoken($0) }) { [layout = context.pages.custom.layout, id = item.id] in
            if let range = ChartRange(rawValue: $0) { layout.setRange(id, range) }
        }
    }
}

/// CPU, memory used and network: the readout and the chart of their sections, with the
/// block's own range; at two columns the chart alone under a header that carries the value.
@MainActor
private struct ChartBlock: View {
    let item: LayoutItem
    let size: BlockSize
    let room: CGFloat
    @ObservedObject var store: SystemStore
    let context: BlockContext

    var body: some View {
        let range = item.kind.hasRange(size) ? item.range : .twoMinutes
        let history = store.window(range)
        let displayed = SnapshotContinuity.displayed(store.snapshot, carried: store.carried)
        let plot = BlockMetrics.body(rows: size.height) - DSScopeGeometry.labelRow
        let wide = item.kind.hasRange(size)
        VStack(alignment: .leading, spacing: 0) {
            switch item.kind {
            case .cpu:
                if let snapshot = store.snapshot,
                   let cpu = SystemPageModel.cpu(snapshot.cpu, displayed: displayed, history: history, processes: nil, range: range) {
                    header(L10n.cpuSection, value: wide ? nil : cpu.value.map { $0 + "%" })
                    HStack(alignment: .top, spacing: 8) {
                        if wide {
                            DSReadout(value: cpu.value, unit: "%", width: 84).equatable().frame(width: 84, alignment: .leading)
                        }
                        DSScopeTrace(samples: cpu.samples, size: .fitted(width: room - (wide ? 92 : 0), plotHeight: plot),
                                     axis: cpu.axis, capacity: cpu.capacity, label: L10n.cpuUsageChart).equatable()
                    }
                } else {
                    BlockPlaceholder(kind: item.kind)
                }
            case .memory:
                if let memory = store.snapshot?.memory {
                    let header = MemoryPageModel.header(memory, history: history, range: range)
                    self.header(L10n.memoryUsedSection, value: nil)
                    if wide, let total = header.totalBytes {
                        HStack(alignment: .top, spacing: 8) {
                            DSReadout(value: header.value, unit: "GB", sub: header.sub, width: 132).equatable()
                                .frame(width: 132, alignment: .leading)
                            DSScopeTrace(samples: header.samples, scale: .memory(totalBytes: total),
                                         size: .fitted(width: room - 140, plotHeight: plot), axis: header.axis,
                                         capacity: header.capacity, label: L10n.memoryUsedChart).equatable()
                        }
                    } else {
                        DSReadout(value: header.value, unit: "GB", sub: header.sub).equatable()
                        if !header.meta.isEmpty {
                            DSMetaLine(items: Array(header.meta.prefix(1))).equatable().padding(.top, 8)
                        }
                    }
                } else {
                    BlockPlaceholder(kind: item.kind)
                }
            default:
                if let snapshot = store.snapshot,
                   let network = SystemPageModel.network(snapshot.network, displayed: displayed, history: history, wifi: nil,
                                                         range: range) {
                    header(L10n.networkSection, value: nil)
                    HStack(alignment: .top, spacing: 8) {
                        DSRateReadout(download: network.downloadNow, upload: network.uploadNow).equatable()
                        DSMirrorChart(download: network.download, upload: network.upload, capacity: network.capacity,
                                      width: room - DSRateReadout.size.width - 8).equatable()
                    }
                } else {
                    BlockPlaceholder(kind: item.kind)
                }
            }
        }
    }

    /// The section's header: the range toggle when the block has room for it, else the value.
    @ViewBuilder
    private func header(_ label: String, value: String?) -> some View {
        if item.kind.hasRange(size) {
            DSSectionHeader(label) { BlockRangeToggle(item: item, context: context) }
        } else {
            DSSectionHeader(label, meta: value.map { [.reading(nil, $0, strong: true)] } ?? [])
        }
    }
}

// MARK: - Cores

/// The System tab's per-core bars or heat strip. The heat strip keeps a row per core while
/// the block is tall enough for the strip's own row pitch (10 pt, or its 8 pt compact rows);
/// below that it shows the P and E averages: rows are never squeezed under their labels.
@MainActor
struct CoresBlock: View {
    let kind: BlockKind
    let size: BlockSize
    let room: CGFloat
    @ObservedObject var store: SystemStore

    var body: some View {
        let range = ChartRange.twoMinutes
        let displayed = SnapshotContinuity.displayed(store.snapshot, carried: store.carried)
        if let snapshot = store.snapshot,
           let cpu = SystemPageModel.cpu(snapshot.cpu, displayed: displayed, history: store.window(range), processes: nil,
                                         range: range, coreHistory: store.coreWindow(range)),
           cpu.hasCores {
            VStack(alignment: .leading, spacing: 0) {
                if kind == .cores {
                    DSSectionHeader(L10n.coresTile, meta: PanelChromeModel.coreSummary(.current).map { [.note($0)] } ?? [])
                    DSCoreStrip(performance: cpu.performance, efficiency: cpu.efficiency, other: cpu.other, width: room).equatable()
                } else {
                    // The window the strip spans, as the System tab's legend says it; one row
                    // has no room for the legend, so the header says it.
                    DSSectionHeader(L10n.coresTile, meta: size.height > 1 ? [] : [.note(cpu.historyLabel)]) {
                        if size.height > 1 { DSHeatLegend(window: L10n.lastWindow(cpu.historyLabel)).equatable() }
                    }
                    Self.heatStrip(cpu, width: room, height: BlockMetrics.body(rows: size.height)).equatable()
                }
            }
        } else {
            BlockPlaceholder(kind: kind)
        }
    }

    /// How high the bars of a Mac with `facts`' cores are (`DSCoreStrip`): the sizes offered
    /// for the block follow it.
    static func barsHeight(_ facts: MachineFacts) -> CGFloat {
        func idle(_ count: Int?) -> [Double] { Array(repeating: 0, count: count ?? 0) }
        let split = (facts.performanceCores ?? 0) + (facts.efficiencyCores ?? 0) > 0
        return DSCoreStripLayout.make(performance: idle(facts.performanceCores), efficiency: idle(facts.efficiencyCores),
                                      other: split ? [] : idle(facts.logicalCores)).size.height
    }

    /// The first of: a row per core, compact rows, the cluster averages, compact averages, that
    /// fits `height`.
    static func heatStrip(_ cpu: SystemPage.CPU, width: CGFloat, height: CGFloat) -> DSHeatStrip {
        var strip = DSHeatStrip(performance: cpu.heatPerformance, efficiency: cpu.heatEfficiency, other: cpu.heatOther,
                                spokenWindow: cpu.historySpoken)
        strip.width = width
        for (averaged, compact) in [(false, false), (false, true), (true, false), (true, true)] {
            strip.averaged = averaged
            strip.compact = compact
            if strip.layout.size.height <= height { break }
        }
        return strip
    }
}

// MARK: - GPU and disk

/// The System tab's GPU and disk cells: at one row the header and the dot matrix or the
/// volumes' bars, from two rows the whole cell.
@MainActor
private struct CellBlock: View {
    let kind: BlockKind
    let size: BlockSize
    let room: CGFloat
    @ObservedObject var store: SystemStore
    let ui: PanelUIState

    var body: some View {
        if kind == .gpu, let gpu = store.snapshot.flatMap({ SystemPageModel.gpu($0.gpu, history: store.window(.twoMinutes)) }) {
            GPUCell(gpu: gpu, ui: ui, columns: DSDotMatrixLayout.columns(fitting: room), showsCaption: size.height > 1)
        } else if kind == .disk, let snapshot = store.snapshot,
                  let disk = SystemPageModel.disk(snapshot, displayed: SnapshotContinuity.displayed(snapshot, carried: store.carried)) {
            DiskCell(disk: Self.fitted(disk, rows: size.height), width: room, ui: ui, compact: size.height == 1)
        } else {
            BlockPlaceholder(kind: kind)
        }
    }

    /// The volumes a disk block has rows for: one on one row; two below a header otherwise,
    /// or one and "N more" when there are more.
    static func fitted(_ disk: SystemPage.Disk, rows: Int) -> SystemPage.Disk {
        var fitted = disk
        let shown = rows == 1 ? 1 : (disk.volumes.count + disk.moreVolumes > 2 ? 1 : 2)
        fitted.volumes = Array(disk.volumes.prefix(shown))
        fitted.moreVolumes = disk.moreVolumes + disk.volumes.count - fitted.volumes.count
        return fitted
    }
}

// MARK: - Tiles and lines

/// The machine tiles of the System tab (thermal state, temperatures, uptime), as many as the
/// block is wide. Narrower than the whole row, the temperatures come first.
@MainActor
struct MachineBlock: View {
    let size: BlockSize
    let room: CGFloat
    @ObservedObject var store: SystemStore
    @ObservedObject var extras: ExtrasStore
    let ui: PanelUIState

    var body: some View {
        if let snapshot = store.snapshot {
            let tiles = Self.tiles(snapshot, temperatures: extras.readings.temperatures, width: size.width)
            CopyTileRow(tiles: tiles, perRow: max(1, tiles.count), ui: ui, pitch: room / CGFloat(max(1, tiles.count))).equatable()
        } else {
            BlockPlaceholder(kind: .machine)
        }
    }

    static func tiles(_ snapshot: SystemSnapshot, temperatures: TemperatureReadings?, width: Int) -> [DSTile] {
        let all = SystemPageModel.tiles(snapshot, temperatures: temperatures)
        guard width < 4 else { return Array(all.prefix(SystemPageModel.maxTiles)) }
        let thermal = all.filter { $0.label == L10n.thermalTile }
        return Array((all.filter { $0.label != L10n.thermalTile } + thermal).prefix(width))
    }
}

/// The System tab's "Top" line of CPU or memory, under its section's name.
@MainActor
private struct TopLineBlock: View {
    let kind: BlockKind
    @ObservedObject var processes: ProcessStore
    let state: SystemPageState

    var body: some View {
        let tops = state.tops(from: processes)
        VStack(alignment: .leading, spacing: 0) {
            DSSectionHeader(kind == .topCPU ? L10n.cpuSection : L10n.memorySection)
            DSTopLine(items: kind == .topCPU ? tops.cpu : tops.memory, note: kind == .topCPU ? L10n.perCore : nil).equatable()
        }
    }
}

/// Memory "By kind": the composition bar, with its legend from two rows.
@MainActor
private struct CompositionBlock: View {
    let size: BlockSize
    let room: CGFloat
    @ObservedObject var store: SystemStore

    var body: some View {
        if let memory = store.snapshot?.memory, let composition = SystemPageModel.composition(memory) {
            VStack(alignment: .leading, spacing: 0) {
                DSSectionHeader(L10n.byKindSection, meta: size.height > 1 ? [.note(L10n.byKindNote)] : [])
                DSCompositionBar(composition: composition, showsLegend: size.height > 1, width: room).equatable()
            }
        } else {
            BlockPlaceholder(kind: .composition)
        }
    }
}

/// Memory by app: the treemap, or the first rows of the process table in its sort order.
@MainActor
private struct AppsBlock: View {
    let kind: BlockKind
    let size: BlockSize
    let room: CGFloat
    @ObservedObject var processes: ProcessStore
    @ObservedObject var state: MemoryPageState

    var body: some View {
        let apps = state.apps(from: processes)
        if apps.isEmpty {
            BlockPlaceholder(kind: kind)
        } else if kind == .treemap {
            VStack(alignment: .leading, spacing: 0) {
                DSSectionHeader(L10n.byAppSection, meta: footprint)
                TreemapHost(items: MemoryPageModel.treemapItems(apps), state: state, highlight: state.highlight,
                            size: CGSize(width: room, height: BlockMetrics.body(rows: size.height)))
            }
        } else {
            let rows = state.table(from: processes).rows.filter { $0.kind == .app }
            let shown = Int((CustomGrid.contentHeight(rows: size.height) - 18) / DSProcessRow.height(.app))
            VStack(alignment: .leading, spacing: 0) {
                DSProcessHeaderRow(sort: state.list.sort) { [state, apps] in state.sort($0, apps: apps) }
                ForEach(rows.prefix(max(0, shown))) { row in
                    DSProcessRowView(row: row).equatable()
                }
            }
        }
    }

    private var footprint: [DSMetaItem] {
        guard let bytes = processes.snapshot.map({ Double($0.readableFootprintBytes) }), bytes > 0,
              let total = MonitorFormat.bytes(bytes) else { return [] }
        return [.reading(L10n.footprintKey, total)]
    }
}

// MARK: - Power

/// The Power tab's instruments: the charge with its segmented gauge and scale (fewer
/// segments when narrower), the power flow, the battery power chart, health and the
/// electrical tiles.
@MainActor
struct PowerBlock: View {
    let kind: BlockKind
    let size: BlockSize
    let room: CGFloat
    @ObservedObject var battery: BatteryModel
    @ObservedObject var store: SystemStore
    @ObservedObject var extras: ExtrasStore
    let ui: PanelUIState

    var body: some View {
        let page = PowerPageModel.make(battery: battery.snapshot, history: store.history, systemPower: extras.readings.systemPower)
        VStack(alignment: .leading, spacing: 0) {
            switch kind {
            case .battery:
                if let charge = page.charge {
                    charged(charge)
                } else if let statement = page.statement {
                    PageStatement(title: statement.title)
                } else {
                    BlockPlaceholder(kind: kind)
                }
            case .flow:
                if let flow = page.flow {
                    DSSectionHeader(L10n.powerFlowSection, meta: flow.meta)
                    DSPowerFlow(adapterMaxWatts: flow.adapterMaxWatts, adapterInputWatts: flow.adapterInputWatts,
                                systemWatts: flow.systemWatts, batteryWatts: flow.batteryWatts, onBattery: flow.onBattery,
                                width: room).equatable()
                } else {
                    BlockPlaceholder(kind: kind)
                }
            case .powerChart:
                if let history = page.history {
                    DSSectionHeader(L10n.batteryPowerSection, meta: history.meta)
                    DSSignedHistory(samples: history.samples, capacity: history.capacity, axis: history.axis, width: room)
                        .equatable()
                    DSSignedLegend().equatable().padding(.top, 4)
                } else {
                    BlockPlaceholder(kind: kind)
                }
            case .health:
                if let health = page.health {
                    if size.height > 1 {
                        DSSectionHeader(L10n.healthSection, meta: health.meta)
                        if let ratio = health.ratio {
                            DSTickGauge(percent: ratio, width: room, label: health.label).equatable().help(health.help ?? "")
                        }
                    }
                    tiles(health.tiles).padding(.top, size.height > 1 && health.ratio != nil ? 9 : 0)
                } else {
                    BlockPlaceholder(kind: kind)
                }
            default:
                if page.electrical.isEmpty {
                    BlockPlaceholder(kind: kind)
                } else {
                    tiles(page.electrical)
                }
            }
        }
    }

    /// The charge: the readout beside the gauge, under the section's header from two rows;
    /// at two columns the gauge under the readout and the state.
    @ViewBuilder
    private func charged(_ charge: PowerPage.Charge) -> some View {
        let readout = DSReadout(value: "\(charge.percent)", unit: "%", size: .power, tone: charge.tone, width: 96)
        if size.width >= 4 {
            if size.height > 1 { DSSectionHeader(L10n.batterySection, meta: charge.meta) }
            HStack(alignment: .top, spacing: 10) {
                readout.equatable().frame(width: 96, alignment: .leading)
                DSFineBar.macCharge(percent: Double(charge.percent), segments: Self.segments(room - 106)).equatable()
            }
            .copyOnClick("\(L10n.batterySection) \(charge.percent)%", ui)
        } else {
            readout.equatable()
            DSMetaLine(items: charge.meta).equatable().padding(.top, 4)
            DSFineBar.macCharge(percent: Double(charge.percent), segments: Self.segments(room)).equatable().padding(.top, 6)
        }
    }

    /// Segments of the charge gauge that fit `width` at the Power tab's pitch.
    static func segments(_ width: CGFloat) -> Int {
        min(DSFineBar.macSegments, max(5, Int(width / DSFineBar.macPitch)))
    }

    /// The tiles a block shows: two at two columns; at four the electrical four, and the first
    /// three of health (its fourth label needs the Power tab's whole tile).
    static func tiles(_ all: [DSTile], kind: BlockKind, width: Int) -> [DSTile] {
        Array(all.prefix(width < 4 ? 2 : (kind == .health ? 3 : 4)))
    }

    private func tiles(_ all: [DSTile]) -> some View {
        let tiles = Self.tiles(all, kind: kind, width: size.width)
        return CopyTileRow(tiles: tiles, perRow: max(1, tiles.count), ui: ui, pitch: room / CGFloat(max(1, tiles.count))).equatable()
    }
}

// MARK: - Devices

/// Rows of the Devices tab: accessory batteries with their gauges, or every device (iPhones
/// and iPads with a gauge of their charge, then USB devices, displays, audio and controllers),
/// as many as the block has room for.
@MainActor
private struct DeviceListBlock: View {
    let kind: BlockKind
    let size: BlockSize
    let room: CGFloat
    @ObservedObject var store: DeviceStore
    @ObservedObject var extras: ExtrasStore
    @ObservedObject var peripherals: PeripheralStore
    @ObservedObject var settings: DeviceViewSettings
    let ui: PanelUIState
    @DSTheme() private var palette

    var body: some View {
        let accessories = kind == .accessories
        let page = DevicesPageModel.make(snapshot: accessories ? nil : store.snapshot, showsProgress: false,
                                         accessories: accessories ? extras.readings.accessories : nil,
                                         peripherals: accessories ? nil : peripherals.readings, hidesNames: settings.hidesNames)
        let rows = (accessories ? page.accessories : Self.deviceRows(page)).map { DevicesPageModel.laidOut($0, width: room) }
        let title = accessories ? L10n.bluetoothSection : L10n.pageLabel(.devices)
        if rows.isEmpty {
            BlockPlaceholder(kind: kind)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                if size.height > 1 {
                    DSSectionHeader(title, meta: [.reading(nil, L10n.deviceCount(rows.count))])
                } else {
                    DSType.text(title, .tileLabel, .ink3, in: palette).dsSingleLine().padding(.bottom, 2)
                }
                ForEach(Self.fitting(rows, height: size.height > 1 ? BlockMetrics.body(rows: size.height) : DevicesLayout.rowHeight)) {
                    PeripheralRowView(row: $0, ui: ui).equatable()
                }
            }
        }
    }

    /// iPhones and iPads (their charge as a gauge), then the peripherals of the first level.
    static func deviceRows(_ page: DevicesPage) -> [DevicesPage.Row] {
        let phones = page.devices.map { device in
            DevicesPage.Row(id: device.id, name: device.title, tag: device.transport,
                            gauges: device.percent.map { [DSGaugeReading(percent: Double($0))] } ?? [],
                            copyText: device.title + (device.percent.map { " \($0)%" } ?? ""))
        }
        return phones + (page.usb + page.displays + page.audio + page.controllers).filter { $0.depth == 0 }
    }

    /// The rows that fit `height`: a row whose readings wrap to a second line counts twice.
    static func fitting(_ rows: [DevicesPage.Row], height: CGFloat) -> [DevicesPage.Row] {
        var used: CGFloat = 0
        return Array(rows.prefix { row in
            used += DevicesLayout.rowHeight * (row.wraps ? 2 : 1)
            return used <= height
        })
    }
}

// MARK: - Activity

/// The activity readings as tiles: thermal pressure on its ladder of five, the time since the
/// last input, the process and thread counts (from four columns the current user's too), and
/// the microphone and camera in words, warm while in use (side by side, or one over the other
/// at two columns). A reading that was not read has no tile.
@MainActor
struct ActivityTilesBlock: View {
    let kind: BlockKind
    let size: BlockSize
    let room: CGFloat
    @ObservedObject var activity: ActivityStore
    let ui: PanelUIState

    var body: some View {
        let tiles = Self.tiles(kind, readings: activity.readings, width: size.width)
        if tiles.isEmpty {
            BlockPlaceholder(kind: kind)
        } else {
            let perRow = size.height > 1 ? 1 : tiles.count
            CopyTileRow(tiles: tiles, perRow: perRow, ui: ui, pitch: room / CGFloat(perRow)).equatable()
        }
    }

    static func tiles(_ kind: BlockKind, readings: ActivityReadings, width: Int) -> [DSTile] {
        switch kind {
        case .thermalPressure:
            guard let word = readings.thermalPressure, let level = readings.thermalPressureLevel else { return [] }
            let ladder = DSLadderLevel(steps: ThermalPressure.allCases.count, level: level)
            return [DSTile(label: L10n.activityThermalPressure, value: .ladder(ladder, word: word))]
        case .inputIdle:
            return readings.inputIdleParts.map { [DSTile(label: L10n.activityInputIdle, value: .reading($0))] } ?? []
        case .processCounts:
            let counts: [(String, String?)] = [(L10n.activityProcesses, readings.processes),
                                               (L10n.activityUserProcesses, width >= 4 ? readings.userProcesses : nil),
                                               (L10n.activityThreads, readings.threads)]
            return counts.compactMap { label, value in value.map { DSTile(label: label, value: .number($0)) } }
        default:
            let states: [(String, String?, Bool)] = [(L10n.activityMicrophone, readings.microphone, readings.microphoneInUse),
                                                     (L10n.activityCamera, readings.camera, readings.cameraInUse)]
            return states.compactMap { label, word, inUse in
                word.map { DSTile(label: label, value: .word($0), tone: inUse ? .warning : .normal) }
            }
        }
    }
}

/// The current user's apps by GPU time as a "Top" line, as the System tab's CPU and memory
/// have them; "none" when none used the GPU in the window.
@MainActor
private struct GPUAppsBlock: View {
    @ObservedObject var activity: ActivityStore

    var body: some View {
        if let apps = activity.gpuApps {
            VStack(alignment: .leading, spacing: 0) {
                DSSectionHeader(L10n.gpuAppsSection, meta: apps.isEmpty ? [.note(L10n.gpuAppsNone)] : [])
                DSTopLine(items: apps.map { DSTopItem(name: $0.name, unit: $0.percent) }).equatable()
            }
        } else {
            BlockPlaceholder(kind: .gpuApps)
        }
    }
}

/// How long the Mac has been awake and since when, and its last sleep; at four columns and two
/// rows the last 24 hours as a band, lit where the recorder recorded (awake, screen on: it
/// stops while the Mac sleeps, the display sleeps or the screen is locked). No read of its
/// own: the band is the recorded history the charts draw.
@MainActor
private struct SleepWakeBlock: View {
    let size: BlockSize
    let room: CGFloat
    @ObservedObject var activity: ActivityStore
    let store: SystemStore
    @ObservedObject var range: ChartRangeState

    var body: some View {
        let readings = activity.readings
        if let awake = readings.awakeFor {
            let wide = size.width >= 4
            let since = readings.awakeSince.map { DSMetaItem.reading(nil, L10n.sinceTime($0)) }
            VStack(alignment: .leading, spacing: 0) {
                DSSectionHeader(L10n.activityAwakeFor,
                                meta: [.reading(nil, awake, strong: true)] + (wide ? [since].compactMap { $0 } : []))
                DSMetaLine(items: wide ? Self.lastSleep(readings) : [since].compactMap { $0 }).equatable()
                if size.height > 1 {
                    if range.recording {
                        DSStateBand(cells: Self.band(store.recorded.minutes.window(), cells: DSStateBand.cells(width: room)),
                                    axis: ChartRange.oneDay.axis, label: L10n.blockName(.sleepWake))
                            .equatable()
                            .help(L10n.awakeBandHelp)
                            .padding(.top, 10)
                        // What the cells mean: the recorder stops while the Mac sleeps, and also
                        // while the display sleeps or the screen is locked.
                        DSMetaLine(items: [.symbolReading("square.fill", L10n.awakeBandAwake),
                                           .symbolReading("square.fill", L10n.awakeBandAsleep, ink: .track)])
                            .equatable()
                            .padding(.top, 2)
                    } else {
                        DSCaption(text: L10n.awakeBandNeedsRecording).padding(.top, 8)
                    }
                }
            }
        } else {
            BlockPlaceholder(kind: .sleepWake)
        }
    }

    /// "last sleep 23:41 · 7 h 40 min", "last sleep 2d 03h ago", or that it has not slept.
    static func lastSleep(_ readings: ActivityReadings) -> [DSMetaItem] {
        if let at = readings.sleptAt {
            return [.reading(L10n.lastSleepKey, at)] + (readings.sleptFor.map { [.reading(nil, $0)] } ?? [])
        }
        if let ago = readings.lastSleep { return [.reading(L10n.lastSleepKey, ago)] }
        return [.note(L10n.noSleepSinceStartup)]
    }

    /// The minutes of the day in `cells` stretches, oldest first: lit where most of a
    /// stretch's minutes were recorded, nil before the first recorded minute.
    static func band(_ minutes: [RecordedPoint], cells: Int) -> [Bool?] {
        guard cells > 0, let first = minutes.firstIndex(where: { !$0.isGap }) else { return [] }
        return (0..<cells).map { cell -> Bool? in
            let start = max(first, cell * minutes.count / cells)
            let end = (cell + 1) * minutes.count / cells
            guard start < end else { return nil }
            let recorded = minutes[start..<end].filter { !$0.isGap }.count
            return recorded * 2 >= end - start
        }
    }
}

/// The System tab's disk cell with each volume's purgeable space under it (what macOS can free
/// for important work), read for this block only; one volume and "N more".
@MainActor
private struct PurgeableBlock: View {
    let room: CGFloat
    @ObservedObject var store: SystemStore
    @ObservedObject var activity: ActivityStore
    let ui: PanelUIState

    var body: some View {
        if let snapshot = store.snapshot,
           let disk = SystemPageModel.disk(snapshot, displayed: SnapshotContinuity.displayed(snapshot, carried: store.carried)) {
            DiskCell(disk: CellBlock.fitted(disk, rows: 1), width: room, ui: ui, purgeable: activity.purgeable)
        } else {
            BlockPlaceholder(kind: .purgeable)
        }
    }
}

/// A block whose reading is not there (yet): its name, as its section's header would say it.
@MainActor
private struct BlockPlaceholder: View {
    let kind: BlockKind

    var body: some View {
        DSSectionHeader(kind.name)
    }
}
