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
        var systemWatts: Double?
        var batteryWatts: Double?
        var onBattery: Bool
        var meta: [DSMetaItem]
    }

    struct History: Equatable {
        var samples: [Double?]
        /// When each sample was taken, for the hover read-out.
        var times: [Date]
        var axis: DSTimeAxis
        var meta: [DSMetaItem]
    }

    struct Health: Equatable {
        var ratio: Double?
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
    /// `historyInterval` is the battery refresh interval the history was recorded at.
    static func make(battery: BatterySnapshot, history: MetricHistory, historyInterval: TimeInterval,
                     systemPower: SystemPowerReading?) -> PowerPage {
        var page = PowerPage(electrical: [], electricalMeta: [], notes: [])
        let systemWatts = systemPower?.systemWatts.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
        switch battery.availability {
        case .absent:
            page.statement = PowerPage.Statement(title: L10n.batteryAbsentTitle, message: nil)
            page.flow = flow(adapter: battery.adapterWatts.map(Double.init), system: systemWatts, battery: nil,
                             onBattery: false, updatedAt: systemPower?.updatedAt)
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
        let batteryWatts = battery.powerWatts.flatMap { $0.isFinite ? $0 : nil }
        page.flow = flow(adapter: onBattery ? nil : battery.adapterWatts.flatMap { $0 > 0 ? Double($0) : nil },
                         system: systemWatts, battery: batteryWatts, onBattery: onBattery, updatedAt: systemPower?.updatedAt)
        let samples = ChartTime.display(history.values)
        if samples.contains(where: { $0 != nil }) {
            let times = history.timestamps
            let axis = timeAxis(capacity: history.capacity, interval: historyInterval, times: times)
            let window = MonitorFormat.window(seconds: ChartTime.windowSeconds(times: times, capacity: history.capacity,
                                                                               interval: historyInterval))
            var meta: [DSMetaItem] = (window.map { [DSMetaItem.note($0)] } ?? []) + [.note("W")]
            if let now = batteryWatts.flatMap(DSFormat.signedWatts) {
                meta.append(DSMetaItem(key: L10n.nowKey, values: [.init(text: now + " W", strong: true)]))
            }
            page.history = PowerPage.History(samples: samples, times: times, axis: axis, meta: meta)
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
        if battery.healthPercent != nil { footnote.append(L10n.capacityRatioFootnote) }
        if !footnote.isEmpty { page.notes.append(footnote.joined(separator: L10n.sentenceGap)) }
        return page
    }

    static func windowMinutes(_ capacity: Int, _ interval: TimeInterval) -> Int {
        max(1, Int((Double(capacity) * interval / 60).rounded()))
    }

    /// The axis of the battery power history: its window follows the refresh interval
    /// (60 samples at 5 s are 5 minutes). With `times`, the samples' own timestamps decide:
    /// when they span longer than that (the tab was left and reopened, Low Power Mode) the
    /// left label says the real span and the middle label is left out, because the samples
    /// are no longer evenly spaced and the middle of the plot is not half of it.
    static func timeAxis(capacity: Int, interval: TimeInterval, times: [Date] = []) -> DSTimeAxis {
        let minutes = windowMinutes(capacity, interval)
        guard times.isEmpty || ChartTime.isRegular(times: times, interval: interval) else {
            let seconds = ChartTime.windowSeconds(times: times, capacity: capacity, interval: interval)
            let window = MonitorFormat.window(seconds: seconds) ?? L10n.windowMinutes(minutes)
            return DSTimeAxis(labels: [L10n.timeAgo(window), DSStrings.axisNow],
                              spokenWindow: L10n.lastWindow(window))
        }
        let half = Double(minutes) / 2
        let halfText = half == half.rounded() ? String(format: "%.0f", half) : String(format: "%.1f", half)
        return DSTimeAxis(labels: [L10n.minutesAgo("\(minutes)"), L10n.minutesAgo(halfText), DSStrings.axisNow],
                          spokenWindow: L10n.lastMinutes(minutes))
    }

    static func flow(adapter: Double?, system: Double?, battery: Double?, onBattery: Bool,
                     updatedAt: Date?) -> PowerPage.Flow? {
        let nodes = [adapter, system, battery].compactMap { $0 }
        guard !nodes.isEmpty else { return nil }
        var meta: [DSMetaItem] = []
        if system != nil, let updatedAt { meta.append(.note(L10n.updated(MonitorFormat.clock(updatedAt)))) }
        return PowerPage.Flow(adapterMaxWatts: adapter, systemWatts: system, batteryWatts: battery, onBattery: onBattery,
                              meta: meta)
    }

    static func health(_ battery: BatterySnapshot) -> PowerPage.Health? {
        var meta: [DSMetaItem] = []
        if let ratio = battery.healthPercent.flatMap(MonitorFormat.percentOneDecimal) {
            meta.append(DSMetaItem(key: L10n.capacityRatioKey, values: [.init(text: ratio, strong: true)]))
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
        let ratio = battery.healthPercent.flatMap { $0.isFinite ? $0 : nil }
        guard ratio != nil || !meta.isEmpty || !tiles.isEmpty else { return nil }
        return PowerPage.Health(ratio: ratio, meta: meta, tiles: tiles)
    }
}
