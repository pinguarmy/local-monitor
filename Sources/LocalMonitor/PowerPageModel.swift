import Foundation
import BatteryCore

/// What the Power tab shows. A Mac without a battery gets one statement and whatever adapter
/// or system power was read; a failed read gets a short retry hint.
struct PowerPage: Equatable {
    struct Charge: Equatable {
        var percent: Int
        var tone: DSTone
        var meta: [DSMetaItem]
        var isCharging: Bool
    }

    struct Flow: Equatable {
        var adapterMaxWatts: Double?
        var adapterInputWatts: Double?
        var systemWatts: Double?
        var batteryWatts: Double?
        var onBattery: Bool
        var meta: [DSMetaItem]
    }

    /// The battery power the recorder recorded, as the System and Memory charts: the window
    /// of the chart range, its time labels, the range itself and the header's "now".
    struct History: Equatable {
        var samples: [Double?]
        /// When each sample was taken, for the hover read-out.
        var times: [Date]
        var capacity: Int
        var axis: DSTimeAxis
        var range: ChartRange
        var meta: [DSMetaItem]
    }

    struct Health: Equatable {
        /// What the gauge draws, and what it measures for VoiceOver.
        var ratio: Double?
        var label: String = DSStrings.capacityRatio
        var meta: [DSMetaItem]
        var tiles: [DSTile]
    }

    struct Statement: Equatable {
        var title: String
        /// A second line only when it adds something to the title.
        var message: String?
    }

    /// Set when there is nothing but a statement to show (no battery, or a failed read).
    var statement: Statement?
    var charge: Charge?
    var flow: Flow?
    var history: History?
    var health: Health?
    var electrical: [DSTile]
    var electricalMeta: [DSMetaItem]
    var notes: [String]
}

enum PowerPageModel {
    /// `history` is the window of `range` (`SystemStore.window`).
    static func make(battery: BatterySnapshot, history: SystemHistory, range: ChartRange = .twoMinutes,
                     systemPower: SystemPowerReading?) -> PowerPage {
        var page = PowerPage(electrical: [], electricalMeta: [], notes: [])
        let rating = battery.adapterWatts.flatMap { $0 > 0 ? Double($0) : nil }
        switch battery.availability {
        case .absent:
            page.statement = PowerPage.Statement(title: L10n.batteryAbsentTitle, message: nil)
            page.flow = flow(rating: rating, sample: systemPower, battery: nil, onBattery: false)
            return page
        case .unknown:
            page.statement = PowerPage.Statement(title: L10n.batteryUnknownTitle, message: L10n.batteryUnknownMessage)
            return page
        case .present:
            break
        }
        let onBattery = battery.powerSource == "Battery Power"
        if let percent = battery.percentage {
            let clamped = min(100, max(0, percent))
            // Charging leads with the accent bolt, as in the mockup; every other state is plain text.
            let status = BatteryPresentation.status(battery)
            var meta: [DSMetaItem] = [battery.isCharging == true
                ? .symbolReading("bolt.fill", status, strong: true)
                : DSMetaItem(values: [.init(text: status, strong: true)])]
            if battery.isCharging == true, let time = battery.timeToFullChargeMinutes.flatMap(MonitorFormat.duration(minutes:)) {
                meta.append(.reading(nil, L10n.toFull(time)))
            } else if onBattery, let time = battery.timeToEmptyMinutes.flatMap(MonitorFormat.duration(minutes:)) {
                meta.append(.reading(nil, L10n.timeLeft(time)))
            }
            page.charge = PowerPage.Charge(percent: clamped, tone: DSTone.charge(percent: Double(clamped)), meta: meta,
                                           isCharging: battery.isCharging == true)
        }
        // The live value: the history's "now" and the electrical tile.
        let batteryWatts = battery.powerWatts.flatMap { $0.isFinite ? $0 : nil }
        page.flow = flow(rating: rating, sample: systemPower, battery: batteryWatts, onBattery: onBattery)
        let trace = history.batteryPower
        let samples = ChartTime.display(trace.values)
        if samples.contains(where: { $0 != nil }) {
            var meta: [DSMetaItem] = []
            if let now = batteryWatts.flatMap(DSFormat.signedWatts) {
                meta.append(DSMetaItem(key: L10n.nowKey, values: [.init(text: now + " W", strong: true)]))
            }
            page.history = PowerPage.History(samples: samples, times: trace.timestamps, capacity: trace.capacity,
                                             axis: range.axis, range: range, meta: meta)
        }
        page.health = health(battery)
        var electrical: [DSTile] = []
        if let value = battery.temperatureCelsius.flatMap(MonitorFormat.oneDecimal) {
            electrical.append(DSTile(label: L10n.temperatureTile, value: .number(value, unit: "°C")))
        }
        if let value = battery.voltageVolts.flatMap(MonitorFormat.twoDecimals) {
            electrical.append(DSTile(label: L10n.voltageTile, value: .number(value, unit: "V")))
        }
        if let current = battery.amperageMA, current.isFinite {
            electrical.append(DSTile(label: L10n.currentTile,
                                     value: .number(MonitorFormat.grouped(Int(current.rounded()), signed: true), unit: "mA")))
        }
        if let value = batteryWatts.flatMap(DSFormat.signedWatts) {
            electrical.append(DSTile(label: L10n.powerTile, value: .number(value, unit: "W")))
        }
        page.electrical = electrical
        // "updated hh:mm:ss" once per page: not again when the flow above already says that time.
        let electricalUpdated = DSMetaItem.note(L10n.updated(MonitorFormat.clock(battery.timestamp)))
        if !electrical.isEmpty, page.flow?.meta.contains(electricalUpdated) != true { page.electricalMeta = [electricalUpdated] }
        if !battery.readErrors.isEmpty { page.notes.append(L10n.batteryPartialReadWarning) }
        var footnote: [String] = []
        if batteryWatts != nil { footnote.append(L10n.batteryPowerFootnote) }
        if let estimate = battery.healthPercent.flatMap(MonitorFormat.percentOneDecimal) {
            footnote.append(maximumCapacity(battery) == nil ? L10n.capacityRatioFootnote : L10n.fullChargeRatioFootnote(estimate))
        }
        if !footnote.isEmpty { page.notes.append(footnote.joined(separator: L10n.sentenceGap)) }
        return page
    }

    /// The power flow as one telemetry sample shows it, at the sample's time ("updated
    /// hh:mm:ss"): what the adapter delivers next to its `rating`, the system's draw and the
    /// battery's power. The sample also says whether the Mac ran on its battery (no input), so
    /// a later plug or unplug never mixes into it. Without a sample: the adapter's rating and
    /// the battery read's power (`battery`), on the live power source.
    static func flow(rating: Double?, sample: SystemPowerReading?, battery: Double?, onBattery: Bool) -> PowerPage.Flow? {
        let system = sample?.systemWatts.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let input = sample?.adapterInputWatts.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        let onBattery = input.map { $0 < 0.05 } ?? onBattery
        let adapter = onBattery ? nil : rating
        let stored = sample == nil ? battery : sample?.batteryWatts
        let charge = stored.flatMap { $0.isFinite ? $0 : nil }
        guard adapter != nil || system != nil || charge != nil else { return nil }
        var meta: [DSMetaItem] = []
        if let updatedAt = sample?.updatedAt { meta.append(.note(L10n.updated(MonitorFormat.clock(updatedAt)))) }
        return PowerPage.Flow(adapterMaxWatts: adapter, adapterInputWatts: onBattery ? nil : input, systemWatts: system,
                              batteryWatts: charge, onBattery: onBattery, meta: meta)
    }

    /// System Settings' Maximum Capacity: the nominal charge capacity over the design capacity
    /// in whole percent, cut off as macOS does (86.96 is 86) and at most 100; nil where the
    /// driver does not give both.
    static func maximumCapacity(_ battery: BatterySnapshot) -> Int? {
        guard let nominal = battery.nominalChargeCapacityMAh, let design = battery.designCapacityMAh,
              nominal > 0, design > 0 else { return nil }
        return min(100, nominal * 100 / design)
    }

    /// The health section: "max capacity 86%" as System Settings says it, which the gauge
    /// draws; the full-charge capacity over the design capacity, an estimate, is then the
    /// footnote's (the header has no room for both beside the condition). Without the nominal
    /// capacity the estimate leads, as before.
    static func health(_ battery: BatterySnapshot) -> PowerPage.Health? {
        let maximum = maximumCapacity(battery)
        let estimate = battery.healthPercent.flatMap { $0.isFinite ? $0 : nil }
        var meta: [DSMetaItem] = []
        if let maximum {
            meta.append(DSMetaItem(key: L10n.maxCapacityKey, values: [.init(text: "\(maximum)%", strong: true)]))
        } else if let text = estimate.flatMap(MonitorFormat.percentOneDecimal) {
            meta.append(DSMetaItem(key: L10n.capacityRatioKey, values: [.init(text: text, strong: true)]))
        }
        if let condition = battery.condition, !condition.isEmpty {
            meta.append(.reading(L10n.conditionKey, L10n.batteryConditionValue(condition)))
        }
        var tiles: [DSTile] = []
        if let cycles = battery.cycleCount {
            tiles.append(DSTile(label: L10n.cyclesTile, value: .number(MonitorFormat.grouped(cycles))))
        }
        if let full = battery.maximumCapacityMAh {
            tiles.append(DSTile(label: L10n.fullChargeTile, value: .number(MonitorFormat.grouped(full), unit: "mAh")))
        }
        if let design = battery.designCapacityMAh {
            tiles.append(DSTile(label: L10n.designTile, value: .number(MonitorFormat.grouped(design), unit: "mAh")))
        }
        if let reported = battery.reportedHealthPercent.flatMap(MonitorFormat.wholeNumber) {
            tiles.append(DSTile(label: L10n.reportedMaxTile, value: .number(reported, unit: "%")))
        }
        let ratio = maximum.map(Double.init) ?? estimate
        guard ratio != nil || !meta.isEmpty || !tiles.isEmpty else { return nil }
        return PowerPage.Health(ratio: ratio, label: maximum == nil ? DSStrings.capacityRatio : L10n.maxCapacityKey,
                                meta: meta, tiles: tiles)
    }
}
