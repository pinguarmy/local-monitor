import SwiftUI
import BatteryCore

/// Power tab: charge, power flow, the battery power history, health and electrical readings.
/// The history is the recorder's (`SystemStore`), in the chart range of the System and Memory
/// tabs.
@MainActor
struct PowerPageView: View {
    @ObservedObject var battery: BatteryModel
    @ObservedObject var store: SystemStore
    @ObservedObject var extras: ExtrasStore
    let hover: ChartHoverState
    let ui: PanelUIState
    @ObservedObject var range: ChartRangeState

    var body: some View {
        let selected = range.range
        let page = PowerPageModel.make(battery: battery.snapshot, history: store.window(selected), range: selected,
                                       systemPower: extras.readings.systemPower)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(PowerSection.allCases, id: \.self) { section in
                PowerSectionView(section: section, page: page, hover: hover, ui: ui, range: range)
            }
        }
    }
}

/// The sections of the Power tab, in its order; each is also a block of a custom layout.
enum PowerSection: CaseIterable {
    /// The charge, or the statement of a Mac without a readable battery.
    case battery
    case flow
    case history
    case health
    case electrical
    case notes
}

/// One section of the Power tab. `ruled` false leaves the rule above it to the grid of a
/// custom layout.
@MainActor
struct PowerSectionView: View {
    let section: PowerSection
    let page: PowerPage
    let hover: ChartHoverState
    let ui: PanelUIState
    let range: ChartRangeState
    var ruled = true

    var body: some View {
        switch section {
        case .battery:
            if let statement = page.statement {
                DSSection(showsRule: false) { PageStatement(title: statement.title, detail: statement.message) }
            }
            if let charge = page.charge {
                DSSection(showsRule: false) {
                    DSSectionHeader(L10n.batterySection, meta: charge.meta)
                    HStack(alignment: .top, spacing: 10) {
                        DSReadout(value: "\(charge.percent)", unit: "%", size: .power, tone: charge.tone, width: 96)
                            .equatable()
                            .frame(width: 96, alignment: .leading)
                            .copyOnClick("\(L10n.batterySection) \(charge.percent)%", ui)
                        DSFineBar.macCharge(percent: Double(charge.percent)).equatable()
                    }
                }
            }
        case .flow:
            if let flow = page.flow {
                DSSection(showsRule: ruled && (page.charge != nil || page.statement != nil)) {
                    DSSectionHeader(L10n.powerFlowSection, meta: flow.meta)
                    DSPowerFlow(adapterMaxWatts: flow.adapterMaxWatts, adapterInputWatts: flow.adapterInputWatts,
                                systemWatts: flow.systemWatts, batteryWatts: flow.batteryWatts, onBattery: flow.onBattery)
                        .equatable()
                }
            }
        case .history:
            if let history = page.history {
                DSSection(showsRule: ruled) {
                    ChartRangeRow(state: range, since: SystemPageModel.since(times: history.times, values: history.samples,
                                                                             range: history.range)) { [hover] in hover.clear() }
                    HoverSectionHeader(L10n.batteryPowerSection, meta: history.meta, chart: .batteryPower, hover: hover,
                                       reading: { [history] slot in Self.crosshair(history, slot: slot).reading },
                                       readout: { [history] in
                                           ChartTime.readoutItems($0, times: history.times, unit: .watts, range: history.range)
                                       })
                    DSSignedHistory(samples: history.samples, capacity: history.capacity, axis: history.axis).equatable()
                        .overlay {
                            HoverOverlay(chart: .batteryPower, hover: hover) { [history] slot, onHover in
                                Self.crosshair(history, slot: slot, onHover: onHover)
                            }
                        }
                    DSSignedLegend().equatable().padding(.top, 4)
                }
            }
        case .health:
            if let health = page.health {
                DSSection(showsRule: ruled) {
                    DSSectionHeader(L10n.healthSection, meta: health.meta)
                    if let ratio = health.ratio {
                        DSTickGauge(percent: ratio, label: health.label).equatable().help(health.help ?? "")
                    }
                    CopyTileRow(tiles: health.tiles, ui: ui).equatable().padding(.top, health.ratio == nil ? 0 : 9)
                }
            }
        case .electrical:
            if !page.electrical.isEmpty {
                DSSection(showsRule: ruled) {
                    DSSectionHeader(L10n.electricalSection, meta: page.electricalMeta)
                    CopyTileRow(tiles: page.electrical, ui: ui).equatable()
                }
            }
        case .notes:
            if !page.notes.isEmpty {
                DSSection(showsRule: ruled) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(page.notes, id: \.self) { DSCaption(text: $0) }
                    }
                }
            }
        }
    }

    static func crosshair(_ history: PowerPage.History, slot: Int?,
                          onHover: @escaping (DSChartReading?) -> Void = { _ in }) -> DSChartCrosshair {
        DSChartCrosshair.signed(samples: history.samples, capacity: history.capacity, hoveredSlot: slot, onHover: onHover)
    }
}
