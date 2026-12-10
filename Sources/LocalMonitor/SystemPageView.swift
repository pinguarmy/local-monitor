import SwiftUI
import SystemCore

/// System tab: CPU, memory, network, GPU | disk, machine tiles. Observes the system and
/// process stores; every instrument below is an Equatable view of its own slice, so a sample
/// redraws only what changed.
@MainActor
struct SystemPageView: View {
    @ObservedObject var store: SystemStore
    @ObservedObject var processes: ProcessStore
    @ObservedObject var extras: ExtrasStore
    let state: SystemPageState
    let hover: ChartHoverState
    let ui: PanelUIState
    /// The chart range, shared with the Memory tab.
    @ObservedObject var range: ChartRangeState = ChartRangeState()
    let showMemory: () -> Void

    var body: some View {
        let selected = range.range
        let page = SystemPageModel.make(snapshot: store.snapshot, carried: store.carried, history: store.window(selected),
                                        tops: state.tops(from: processes), extras: extras.readings, range: selected,
                                        coreHistory: store.coreWindow(selected))
        let showsRange = page.cpu != nil || page.network != nil
        VStack(alignment: .leading, spacing: 0) {
            if store.snapshot == nil {
                DSSection(showsRule: false) { PageStatement(title: store.isSampling ? L10n.sampling : L10n.systemNotSampled) }
            }
            if showsRange {
                DSSection(showsRule: false, bottomPadding: 0) { ChartRangeRow(state: range) { [hover] in hover.clear() } }
            }
            if let cpu = page.cpu {
                CPUSectionView(cpu: cpu, state: state, hover: hover, ui: ui, underRange: showsRange)
            }
            if let memory = page.memory {
                DSSection(showsRule: page.cpu != nil) {
                    DSSectionHeader(L10n.memorySection, meta: memory.meta)
                    if let composition = memory.composition {
                        DSCompositionBar(composition: composition).equatable()
                    }
                    if !memory.top.isEmpty {
                        Button(action: showMemory) {
                            DSTopLine(items: memory.top, showsChevron: true).equatable()
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 7)
                        .accessibilityHint(Text(verbatim: L10n.showMemoryTab))
                    }
                }
            }
            if let network = page.network {
                NetworkSectionView(network: network, hover: hover, ui: ui)
            }
            if page.gpu != nil || page.disk != nil {
                DSRule()
                TwinCellView(gpu: page.gpu, disk: page.disk, ui: ui)
            }
            if !page.tiles.isEmpty {
                DSSection { CopyTileRow(tiles: page.tiles, ui: ui).equatable() }
            }
        }
    }
}

@MainActor
private struct CPUSectionView: View {
    let cpu: SystemPage.CPU
    @ObservedObject var state: SystemPageState
    let hover: ChartHoverState
    let ui: PanelUIState
    /// The range row sits right above: no padding of its own on top.
    var underRange = false

    var body: some View {
        DSSection(showsRule: false, topPadding: underRange ? 0 : DSGrid.sectionTopPadding) {
            HoverSectionHeader(L10n.cpuSection, meta: cpu.load.map { [$0] } ?? [], chart: .cpu, hover: hover,
                               reading: { [cpu] slot in Self.crosshair(cpu, slot: slot).reading },
                               readout: { [cpu] in
                                   ChartTime.readoutItems($0, times: cpu.times, unit: .percent, range: cpu.range)
                               }) {
                if cpu.hasCores && cpu.hasHeat {
                    DSViewToggle(labels: [L10n.coresNow, cpu.historyLabel], selection: state.showsCoreHistory ? 1 : 0) {
                        state.setCoreHistory($0 == 1)
                    }
                }
            }
            HStack(alignment: .top, spacing: 8) {
                DSReadout(value: cpu.value, unit: "%", width: 84)
                    .equatable()
                    .frame(width: 84, alignment: .leading)
                    .copyOnClick(cpu.value.map { "\(L10n.cpuSection) \($0)%" }, ui)
                DSScopeTrace(samples: cpu.samples, axis: cpu.axis, capacity: cpu.capacity, label: L10n.cpuUsageChart)
                    .equatable()
                    .overlay {
                        HoverOverlay(chart: .cpu, hover: hover) { [cpu] slot, onHover in
                            Self.crosshair(cpu, slot: slot, onHover: onHover)
                        }
                    }
            }
            if cpu.hasCores {
                Group {
                    if state.showsCoreHistory && cpu.hasHeat {
                        VStack(alignment: .leading, spacing: 4) {
                            DSHeatStrip(performance: cpu.heatPerformance, efficiency: cpu.heatEfficiency, other: cpu.heatOther)
                                .equatable()
                            DSHeatLegend().equatable()
                        }
                    } else {
                        DSCoreStrip(performance: cpu.performance, efficiency: cpu.efficiency, other: cpu.other).equatable()
                    }
                }
                .padding(.top, 9)
                .contentShape(Rectangle())
                .onTapGesture { if cpu.hasHeat { state.setCoreHistory(!state.showsCoreHistory) } }
            }
            if !cpu.top.isEmpty {
                DSTopLine(items: cpu.top).equatable().padding(.top, 7)
            }
        }
    }

    static func crosshair(_ cpu: SystemPage.CPU, slot: Int?,
                          onHover: @escaping (DSChartReading?) -> Void = { _ in }) -> DSChartCrosshair {
        DSChartCrosshair.scope(samples: cpu.samples, capacity: cpu.capacity, hoveredSlot: slot, onHover: onHover)
    }
}

@MainActor
private struct NetworkSectionView: View {
    let network: SystemPage.Network
    let hover: ChartHoverState
    let ui: PanelUIState

    var body: some View {
        DSSection {
            HoverSectionHeader(L10n.networkSection, meta: network.meta, chart: .network, hover: hover,
                               reading: { [network] slot in Self.crosshair(network, slot: slot).reading },
                               readout: { [network] in
                                   ChartTime.readoutItems($0, times: network.times, unit: .rate, prefixes: ["↓", "↑"],
                                                          range: network.range)
                               })
            HStack(alignment: .top, spacing: 8) {
                DSRateReadout(download: network.downloadNow, upload: network.uploadNow)
                    .equatable()
                    .copyOnClick(copyText, ui)
                DSMirrorChart(download: network.download, upload: network.upload, capacity: network.capacity)
                    .equatable()
                    .overlay {
                        HoverOverlay(chart: .network, hover: hover) { [network] slot, onHover in
                            Self.crosshair(network, slot: slot, onHover: onHover)
                        }
                    }
            }
        }
    }

    static func crosshair(_ network: SystemPage.Network, slot: Int?,
                          onHover: @escaping (DSChartReading?) -> Void = { _ in }) -> DSChartCrosshair {
        DSChartCrosshair.mirror(download: network.download, upload: network.upload, capacity: network.capacity,
                                hoveredSlot: slot, onHover: onHover)
    }

    private var copyText: String? {
        let parts = [network.downloadNow.flatMap(MonitorFormat.rate).map { "↓ " + $0 },
                     network.uploadNow.flatMap(MonitorFormat.rate).map { "↑ " + $0 }].compactMap { $0 }
        return parts.isEmpty ? nil : L10n.networkSection + " " + parts.joined(separator: " ")
    }
}

/// GPU | Disk side by side on the 194 pt rule; without a GPU the disk takes the whole row.
@MainActor
private struct TwinCellView: View {
    let gpu: SystemPage.GPU?
    let disk: SystemPage.Disk?
    let ui: PanelUIState
    @DSTheme() private var palette

    /// Two half columns with the vertical rule centred in the 12 pt gap between them.
    static let gap: CGFloat = DSGrid.column - 2 * DSGrid.halfColumn

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if let gpu {
                GPUCell(gpu: gpu, ui: ui)
                    .frame(width: disk == nil ? DSGrid.column : DSGrid.halfColumn, alignment: .leading)
            }
            if let disk {
                if gpu != nil {
                    Rectangle().fill(palette.color(.rule)).frame(width: 1)
                        .padding(.leading, (Self.gap - 1) / 2)
                        .padding(.trailing, Self.gap - 1 - (Self.gap - 1) / 2)
                }
                DiskCell(disk: disk, width: gpu == nil ? DSGrid.column : DSGrid.halfColumn, ui: ui)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, DSGrid.sectionTopPadding)
        .padding(.bottom, DSGrid.sectionBottomPadding)
        .padding(.horizontal, DSGrid.inset)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

@MainActor
private struct GPUCell: View {
    let gpu: SystemPage.GPU
    let ui: PanelUIState
    @DSTheme() private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DSSectionHeader(L10n.gpuSection, meta: gpu.value.map { [.reading(nil, $0, strong: true)] } ?? [])
                .copyOnClick(gpu.value.map { "\(L10n.gpuSection) \($0)" }, ui)
            if gpu.showsMatrix {
                DSDotMatrix(samples: gpu.samples, spokenWindow: gpu.spokenWindow).equatable()
            }
            if let caption = gpu.caption {
                DSType.text(caption, .meta, .ink3, in: palette)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .padding(.top, gpu.showsMatrix ? 7 : 0)
            }
        }
    }
}

@MainActor
private struct DiskCell: View {
    let disk: SystemPage.Disk
    let width: CGFloat
    let ui: PanelUIState
    @DSTheme() private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            DSSectionHeader(L10n.diskSection, meta: disk.value.map { [.reading(nil, $0, strong: true)] } ?? [])
                .copyOnClick(disk.value.map { "\(L10n.diskSection) \($0)" }, ui)
            VStack(alignment: .leading, spacing: 6) {
                ForEach(disk.volumes) { volume in
                    VStack(alignment: .leading, spacing: 5) {
                        DSFineBar.disk(usedFraction: volume.usedFraction, width: width).equatable()
                        HStack(spacing: 6) {
                            DSType.text(volume.name, .meta, .ink2, in: palette).lineLimit(1).truncationMode(.tail)
                            Spacer(minLength: 0)
                            DSType.text(volume.usage, .meta, .ink2, in: palette).dsSingleLine()
                        }
                    }
                    .copyOnClick("\(volume.name) \(volume.usage)", ui)
                }
                if disk.moreVolumes > 0 {
                    DSType.text(DSStrings.more(disk.moreVolumes), .meta, .ink3, in: palette)
                }
                if disk.read != nil || disk.write != nil {
                    HStack(spacing: 6) {
                        if let read = disk.read { rate(L10n.readKey, read) }
                        Spacer(minLength: 0)
                        if let write = disk.write { rate(L10n.writeKey, write) }
                    }
                }
            }
            .frame(width: width, alignment: .leading)
        }
    }

    private func rate(_ key: String, _ value: String) -> some View {
        (DSType.text(key + " ", .meta, .ink3, in: palette) + DSType.text(value, .meta, .ink1, in: palette))
            .dsSingleLine()
            .copyOnClick("\(key) \(value)", ui)
    }
}
