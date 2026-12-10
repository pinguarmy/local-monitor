import SwiftUI
import BatteryCore

/// Power tab: charge, power flow, the battery power history, health and electrical readings.
@MainActor
struct PowerPageView: View {
    @ObservedObject var battery: BatteryModel
    @ObservedObject var power: PowerStore
    @ObservedObject var extras: ExtrasStore
    let hover: ChartHoverState
    let ui: PanelUIState

    /// The spacing of the history's samples: the Power tab's refresh interval.
    private var historyInterval: TimeInterval {
        SamplingPolicy.batteryInterval(panelVisible: true, page: .power, isSleeping: false,
                                       lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled, hasBattery: true) ?? 5
    }

    var body: some View {
        let interval = historyInterval
        let page = PowerPageModel.make(battery: battery.snapshot, history: power.history, historyInterval: interval,
                                       systemPower: extras.readings.systemPower)
        VStack(alignment: .leading, spacing: 0) {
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
            if let flow = page.flow {
                DSSection(showsRule: page.charge != nil || page.statement != nil) {
                    DSSectionHeader(L10n.powerFlowSection, meta: flow.meta)
                    DSPowerFlow(adapterMaxWatts: flow.adapterMaxWatts, systemWatts: flow.systemWatts,
                                batteryWatts: flow.batteryWatts, onBattery: flow.onBattery).equatable()
                }
            }
            if let history = page.history {
                DSSection {
                    HoverSectionHeader(L10n.batteryPowerSection, meta: history.meta, chart: .batteryPower, hover: hover,
                                       reading: { [history] slot in
                                           DSChartCrosshair.signed(samples: history.samples, hoveredSlot: slot, onHover: { _ in }).reading
                                       },
                                       readout: { [history] in ChartTime.readoutItems($0, times: history.times, unit: .watts) })
                    DSSignedHistory(samples: history.samples, axis: history.axis).equatable()
                        .overlay {
                            HoverOverlay(chart: .batteryPower, hover: hover) { [history] slot, onHover in
                                DSChartCrosshair.signed(samples: history.samples, hoveredSlot: slot, onHover: onHover)
                            }
                        }
                    DSSignedLegend().equatable().padding(.top, 4)
                }
            }
            if let health = page.health {
                DSSection {
                    DSSectionHeader(L10n.healthSection, meta: health.meta)
                    if let ratio = health.ratio {
                        DSTickGauge(percent: ratio).equatable()
                    }
                    CopyTileRow(tiles: health.tiles, ui: ui).equatable().padding(.top, health.ratio == nil ? 0 : 9)
                }
            }
            if !page.electrical.isEmpty {
                DSSection {
                    DSSectionHeader(L10n.electricalSection, meta: page.electricalMeta)
                    CopyTileRow(tiles: page.electrical, ui: ui).equatable()
                }
            }
            if !page.notes.isEmpty {
                DSSection {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(page.notes, id: \.self) { DSCaption(text: $0) }
                    }
                }
            }
        }
    }
}
