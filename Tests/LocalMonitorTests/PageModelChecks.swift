import Foundation
import Combine
import BatteryCore
import SystemCore
import DeviceCore

// The pure page models behind the four tabs and the panel chrome: what each section shows for
// a given reading, what collapses when a value is missing, and that every string is translated.
// Called by PresentationRunner, which owns the assertion count.

@MainActor
func runPageModelChecks(_ check: (Bool, String) -> Void) {
    runDevicesPageChecks(check)
    runPowerPageChecks(check)
    runSystemPageChecks(check)
    runMemoryPageChecks(check)
    runChromeChecks(check)
    runPanelStateChecks(check)
    L10n.language = .english
}

private let gib: UInt64 = 1024 * 1024 * 1024
private let mib: UInt64 = 1024 * 1024

// MARK: - Devices

@MainActor
private func runDevicesPageChecks(_ check: (Bool, String) -> Void) {
    let allIssues: [DeviceReadIssue] = [.frameworkUnavailable, .subscriptionFailed, .notificationCleanupFailed,
                                        .readInProgress, .deviceUnreadable]
    let diagnostic = "DIAGNOSTIC-MESSAGE-FOR-CLI"
    let device = ConnectedDeviceSnapshot(id: "0", kind: .iPhone, batteryPercentage: 80)

    for language in AppLanguage.allCases {
        L10n.language = language
        let tag = language.rawValue
        func status(_ status: DeviceReadStatus, issue: DeviceReadIssue? = nil,
                    devices: [ConnectedDeviceSnapshot] = []) -> DevicesPage.Status? {
            DevicesPageModel.status(DeviceSnapshot(status: status, devices: devices, message: diagnostic, issue: issue))
        }

        check(status(.available) == DevicesPage.Status(title: L10n.noDeviceConnected, tone: .normal,
                                                       detail: L10n.availableButEmptyDetail,
                                                       steps: DevicesPageModel.connectSteps),
              "available without devices (\(tag))")
        let none = status(.noDevice)
        check(none?.title == L10n.noDeviceConnected && none?.detail == L10n.noDeviceDetail && none?.steps.count == 3,
              "no device (\(tag))")
        let locked = status(.requiresUnlockAndTrust)
        check(locked?.title == L10n.unlockAndTrustRequired && locked?.tone == .warning && locked?.detail == nil
                && locked?.steps == DevicesPageModel.unlockSteps, "unlock and trust (\(tag))")
        check(status(.unavailable)?.detail == L10n.unavailableDetail && status(.timedOut)?.detail == L10n.timedOutDetail,
              "unavailable and timeout explain themselves (\(tag))")
        check(status(.unavailable, issue: .notificationCleanupFailed)?.detail == L10n.deviceIssue(.notificationCleanupFailed),
              "the issue sentence replaces the default explanation (\(tag))")
        check(status(.noDevice, issue: .subscriptionFailed)?.tone == .warning, "an issue without a device is a warning (\(tag))")
        check(status(.available, devices: [device]) == nil, "devices replace the status block (\(tag))")

        // Cards replace the status block; an accompanying issue becomes a note under them.
        let withIssue = DevicesPageModel.make(snapshot: DeviceSnapshot(status: .available, devices: [device], message: diagnostic,
                                                                       issue: .deviceUnreadable),
                                              showsProgress: false, accessories: nil)
        check(withIssue.status == nil && withIssue.devices.count == 1
                && withIssue.issue == L10n.deviceIssue(.deviceUnreadable), "issue note under device cards (\(tag))")
        let busy = DevicesPageModel.make(snapshot: DeviceSnapshot(status: .timedOut, message: diagnostic, issue: .readInProgress),
                                         showsProgress: false, accessories: nil)
        check(busy.issue == nil && busy.devices.isEmpty && busy.status?.detail == L10n.deviceIssue(.readInProgress),
              "no duplicate note when the status block shows the issue (\(tag))")

        // Never the CLI message, never an empty text, for any status and issue.
        for readStatus in [DeviceReadStatus.available, .noDevice, .requiresUnlockAndTrust, .unavailable, .timedOut] {
            for issue in [nil] + allIssues.map(Optional.some) {
                let page = DevicesPageModel.make(snapshot: DeviceSnapshot(status: readStatus, message: diagnostic, issue: issue),
                                                 showsProgress: false, accessories: nil)
                let texts = [page.status?.title, page.status?.detail, page.issue].compactMap { $0 } + (page.status?.steps ?? [])
                let name = "\(readStatus.rawValue)/\(issue?.rawValue ?? "nil") (\(tag))"
                check(page.status != nil, "status block for \(name)")
                check(!texts.contains { $0.contains(diagnostic) }, "message never shown \(name)")
                check(texts.allSatisfy { !$0.isEmpty }, "no empty status text \(name)")
            }
        }
    }

    // Before the first read: progress only while one runs; nothing else.
    check(DevicesPageModel.make(snapshot: nil, showsProgress: true, accessories: nil).isReading
            && !DevicesPageModel.make(snapshot: nil, showsProgress: false, accessories: nil).isReading,
          "progress before the first result only while reading")
    check(DevicesPageModel.make(snapshot: nil, showsProgress: false, accessories: nil).status == nil, "no status before a read")

    // A card: title from the product type, tiles only for read values.
    L10n.language = .english
    let full = ConnectedDeviceSnapshot(id: "1", productType: "iPhone16,1", productVersion: "18.1", kind: .iPhone,
                                       batteryPercentage: 64, chargingState: .charging, externalPowerConnected: true,
                                       temperatureCelsius: 30.5, cycleCount: 1234, designCapacityMAh: 4000,
                                       fullChargeCapacityMAh: 3600)
    let card = DevicesPageModel.device(full)
    check(card.title != L10n.deviceKind(.iPhone) || DeviceNames.marketingName(productType: "iPhone16,1") == nil,
          "a known product type gives the marketing name")
    check(card.detail?.contains("iPhone16,1") == true && card.detail?.contains("18.1") == true, "detail line: model and OS")
    check(card.percent == 64 && card.isCharging && card.state == L10n.chargingState(.charging),
          "charging state line: Charging, without \"external power\" after it")
    let plugged = DevicesPageModel.device(ConnectedDeviceSnapshot(id: "5", kind: .iPhone, batteryPercentage: 80,
                                                                  chargingState: .notCharging, externalPowerConnected: true))
    check(plugged.state == L10n.chargingState(.notCharging) + " · " + L10n.externalPowerShort,
          "not charging on external power says so")
    check(card.tiles.map { $0.label } == [L10n.capacityRatioTile, L10n.fullChargeTile, L10n.cyclesTile, L10n.temperatureTile],
          "device tiles in order, the capacity ratio first")
    check(card.tiles.map { $0.value } == [.number("90.0", unit: "%"), .number("3,600", unit: "mAh"), .number("1,234"),
                                         .number("30.5", unit: "°C")], "device tile values")
    for language in AppLanguage.allCases {
        L10n.language = language
        let label = DSTextRole.tileLabel.style.width(of: L10n.capacityRatioTile)
        check(label <= DSGrid.tilePitch, "the capacity ratio label fits the first tile (\(language.rawValue): \(label) pt)")
    }
    L10n.language = .english
    check(PeripheralFormat.busCurrent(drawn: nil, available: 3_000) == .reading(L10n.busLimitKey, "3,000 mA")
            && PeripheralFormat.busCurrent(drawn: 896, available: 900) == .reading(L10n.busCurrentKey, "896 / 900 mA"),
          "bus current groups its thousands")
    check(SystemPageModel.wifiItems(WiFiLinkReading(rssiDBm: -40, transmitRateMbps: 1201, channel: nil))
            .contains(.reading(nil, "1,201 Mbps")), "a Wi-Fi rate groups its thousands")
    check(card.staleNote == nil, "a fresh card has no stale note")
    let bare = DevicesPageModel.device(ConnectedDeviceSnapshot(id: "2", kind: .iPad, batteryPercentage: 140))
    check(bare.tiles.isEmpty && bare.detail == nil && bare.title == L10n.deviceKind(.iPad) && bare.percent == 100
            && !bare.isCharging, "a card with only kind and charge has no tiles; the percent is clamped")
    let stale = DevicesPageModel.device(ConnectedDeviceSnapshot(id: "3", kind: .iPhone, batteryPercentage: 50,
                                                                lastReadAt: Date(timeIntervalSince1970: 0),
                                                                staleReason: .timedOut))
    check(stale.staleNote == L10n.lastRead(MonitorFormat.clock(Date(timeIntervalSince1970: 0))), "a stale card says when it was read")
    let neverRead = DevicesPageModel.device(ConnectedDeviceSnapshot(id: "4", kind: .iPhone, staleReason: .timedOut))
    check(neverRead.staleNote == L10n.notRefreshed && neverRead.percent == nil, "a stale card without a time")

    // Accessories: kind only (never a user-given name), unreadable parts dropped.
    let accessories = [
        AccessoryReading(id: "a", kind: "AirPods", parts: [.init(key: "left", percent: 80), .init(key: "R", percent: 120),
                                                           .init(key: "case", percent: .nan)]),
        AccessoryReading(id: "b", kind: "Keyboard", parts: []),
        AccessoryReading(id: "c", kind: "Mouse", parts: [.init(key: "weird", percent: 14)]),
    ]
    let page = DevicesPageModel.make(snapshot: DeviceSnapshot(status: .noDevice, message: ""), showsProgress: false,
                                     accessories: accessories)
    check(page.accessories.map { $0.id } == ["a", "c"], "an accessory without a readable part is dropped")
    check(page.accessories.first?.gauges == [DSGaugeReading(key: "L", percent: 80), DSGaugeReading(key: "R", percent: 100)],
          "parts keyed L/R/C, clamped, NaN dropped")
    check(page.accessories.last?.gauges == [DSGaugeReading(key: nil, percent: 14)] && page.accessories.last?.name == "Mouse",
          "an unknown part key is no key")
    check(DevicesPageModel.partKey("Case") == "C" && DevicesPageModel.partKey("l") == "L" && DevicesPageModel.partKey("x") == nil,
          "part keys")
    check(DevicesPageModel.make(snapshot: nil, showsProgress: false, accessories: accessories).accessories.count == 2,
          "accessories show before any device read")
    let connected = DevicesPageModel.make(snapshot: DeviceSnapshot(status: .available, devices: [full, device], message: ""),
                                          showsProgress: false, accessories: nil)
    check(connected.meta.first == .reading(nil, L10n.connectedCount(2)) && connected.meta.count == 2, "header: count and time")
}

// MARK: - Power

@MainActor
private func runPowerPageChecks(_ check: (Bool, String) -> Void) {
    let empty = SystemHistory()
    let discharging = BatterySnapshot(
        isPresent: true, percentage: 64, powerSource: "Battery Power", isCharging: false,
        condition: "Normal", maximumCapacityMAh: 4300, designCapacityMAh: 4500, healthPercent: 95.6, cycleCount: 210,
        temperatureCelsius: 31.2, voltageVolts: 12.48, amperageMA: -1500, powerWatts: -18.5, timeToEmptyMinutes: 85)
    let charging = BatterySnapshot(isPresent: true, percentage: 40, powerSource: "AC Power", isCharging: true,
                                   timeToFullChargeMinutes: 120, adapterWatts: 96)
    let absent = BatterySnapshot(isPresent: false, availability: .absent)
    let unreadable = BatterySnapshot(isPresent: false, availability: .unknown, readErrors: [.powerSourcesUnavailable])

    for language in AppLanguage.allCases {
        L10n.language = language
        let tag = language.rawValue
        func make(_ battery: BatterySnapshot, history: SystemHistory = empty, system: SystemPowerReading? = nil) -> PowerPage {
            PowerPageModel.make(battery: battery, history: history, systemPower: system)
        }

        // No battery: a statement, and the power flow only when there is something to draw.
        let desktop = make(absent)
        check(desktop.statement == PowerPage.Statement(title: L10n.batteryAbsentTitle, message: nil)
                && desktop.charge == nil && desktop.flow == nil && desktop.health == nil && desktop.electrical.isEmpty,
              "absent battery: statement only (\(tag))")
        let desktopFlow = make(absent, system: SystemPowerReading(systemWatts: 21, updatedAt: Date())).flow
        check(desktopFlow?.systemWatts == 21 && desktopFlow?.batteryWatts == nil && desktopFlow?.meta.count == 1,
              "absent battery with a system power reading draws the flow (\(tag))")
        let unknown = make(unreadable)
        check(unknown.statement?.title == L10n.batteryUnknownTitle && unknown.flow == nil && unknown.notes.isEmpty,
              "unreadable battery: its own statement (\(tag))")
        check(unknown.statement?.message == L10n.batteryUnknownMessage && desktop.statement?.message == nil,
              "a failed read says what to do; no battery needs no second line (\(tag))")

        // Discharging.
        let onBattery = make(discharging)
        check(onBattery.statement == nil && onBattery.charge?.percent == 64 && onBattery.charge?.isCharging == false,
              "charge section (\(tag))")
        check(onBattery.charge?.meta == [DSMetaItem(values: [.init(text: L10n.batteryOnBattery, strong: true)]),
                                         .reading(nil, language == .english ? "1 h 25 min left" : "还剩 1 小时 25 分钟")],
              "time left while discharging, in words (\(tag))")
        check(onBattery.flow?.onBattery == true && onBattery.flow?.adapterMaxWatts == nil && onBattery.flow?.batteryWatts == -18.5,
              "power flow on battery (\(tag))")
        check(onBattery.electrical.map { $0.label } == [L10n.temperatureTile, L10n.voltageTile, L10n.currentTile, L10n.powerTile]
                && onBattery.electrical[0].value == .number("31.2", unit: "°C")
                && onBattery.electrical[1].value == .number("12.48", unit: "V") && onBattery.electricalMeta.count == 1,
              "four electrical tiles (\(tag))")
        check(onBattery.notes.isEmpty && onBattery.electrical.last?.help == L10n.batteryPowerHelp,
              "no footnote: the Power tile's tooltip says where the power is measured (\(tag))")
        check(onBattery.health?.ratio == 95.6 && onBattery.health?.tiles.map { $0.label }
                == [L10n.cyclesTile, L10n.fullChargeTile, L10n.designTile]
                && onBattery.health?.help == L10n.capacityRatioEstimateHelp,
              "health tiles; the leading estimate's gauge says it is one (\(tag))")
        check(onBattery.health?.meta.last == .reading(L10n.conditionKey, "Normal"), "an unknown condition passes through (\(tag))")
        check(onBattery.history == nil, "no history chart without samples (\(tag))")

        // Charging from a 96 W adapter.
        let plugged = make(charging)
        check(plugged.charge?.meta.last == .reading(nil, language == .english ? "2 h to full" : "2 小时后充满")
                && plugged.charge?.isCharging == true, "time to full while charging, in words (\(tag))")
        check(plugged.flow?.adapterMaxWatts == 96 && plugged.flow?.onBattery == false, "adapter in the power flow (\(tag))")
        check(plugged.electrical.isEmpty && plugged.electricalMeta.isEmpty && plugged.notes.isEmpty && plugged.health == nil,
              "nothing read, nothing shown (\(tag))")
        let partial = make(BatterySnapshot(isPresent: true, percentage: 50, readErrors: [.registryUnavailable]))
        check(partial.notes.first == L10n.batteryPartialReadWarning, "a partial read is called out (\(tag))")
    }

    // Durations are words, never a clock: "48 min", "12 h 34 min", "2 h".
    L10n.language = .english
    check(MonitorFormat.duration(minutes: 48) == "48 min" && MonitorFormat.duration(minutes: 754) == "12 h 34 min"
            && MonitorFormat.duration(minutes: 120) == "2 h" && MonitorFormat.duration(minutes: 0) == nil
            && MonitorFormat.duration(minutes: -5) == nil, "durations in words")
    check(MonitorFormat.duration(minutes: 48).map(L10n.toFull) == "48 min to full"
            && MonitorFormat.duration(minutes: 754).map(L10n.timeLeft) == "12 h 34 min left", "en time to full and time left")
    check(L10n.batteryAbsentTitle == "No internal battery" && L10n.batteryUnknownTitle == "Couldn't read battery data",
          "statement titles are sentences")
    L10n.language = .simplifiedChinese
    check(MonitorFormat.duration(minutes: 48).map(L10n.toFull) == "48 分钟后充满"
            && MonitorFormat.duration(minutes: 754).map(L10n.timeLeft) == "还剩 12 小时 34 分钟", "zh time to full and time left")

    // History: the recorder's battery trace, from its first sample, in the chart range with
    // that range's time labels; the header says "now" with its unit once.
    L10n.language = .english
    var history = SystemHistory(capacity: 4)
    history.append(RecordedPoint(time: Date(), cpu: 30, batteryPower: -12))
    let withHistory = PowerPageModel.make(battery: PowerFixtureBattery.discharging, history: history, range: .oneHour,
                                          systemPower: nil)
    check(withHistory.history?.samples == [-12] && withHistory.history?.capacity == 4
            && withHistory.history?.range == .oneHour && withHistory.history?.axis == ChartRange.oneHour.axis,
          "the battery trace of the chosen range")
    check(withHistory.history?.meta == [DSMetaItem(key: L10n.nowKey, values: [.init(text: "\(DSStrings.minus)12.0 W", strong: true)])],
          "the history header: now, with one unit")
    var gaps = SystemHistory(capacity: 4)
    gaps.appendGap(at: Date())
    gaps.append(RecordedPoint(time: Date(), cpu: 30))
    check(PowerPageModel.make(battery: PowerFixtureBattery.discharging, history: gaps, systemPower: nil).history == nil,
          "a history without battery power draws nothing")

    // The flow is one telemetry sample, at its time: the adapter's input against its rating,
    // the system and the battery; the electrical tile keeps the live battery power.
    let at = Date(timeIntervalSince1970: 1_800_000_000)
    let sample = SystemPowerReading(systemWatts: 14.2, adapterInputWatts: 32.8, batteryWatts: 18.6, updatedAt: at)
    let live = BatterySnapshot(isPresent: true, percentage: 50, powerSource: "AC Power", isCharging: true, powerWatts: 17.9,
                               adapterWatts: 67)
    let sampled = PowerPageModel.make(battery: live, history: SystemHistory(), systemPower: sample)
    check(sampled.flow == PowerPage.Flow(adapterMaxWatts: 67, adapterInputWatts: 32.8, systemWatts: 14.2, batteryWatts: 18.6,
                                         onBattery: false, meta: [.note(L10n.updated(MonitorFormat.clock(at)))]),
          "the flow is one sample with its time")
    check(sampled.electrical.map { $0.label } == [L10n.powerTile] && sampled.electrical.first?.value == .number("+17.9", unit: "W"),
          "the electrical tile keeps the live battery power")
    // A sample from before the cable changed shows the state it measured.
    let unplugged = BatterySnapshot(isPresent: true, percentage: 50, powerSource: "Battery Power", isCharging: false,
                                    powerWatts: -9)
    let before = PowerPageModel.make(battery: unplugged, history: SystemHistory(), systemPower: sample).flow
    check(before?.onBattery == false && before?.adapterMaxWatts == nil && before?.batteryWatts == 18.6,
          "a sample taken on the adapter is not drawn as running on the battery")
    let onCell = SystemPowerReading(systemWatts: 9.1, adapterInputWatts: 0, batteryWatts: -9.1, updatedAt: at)
    let plugged = PowerPageModel.make(battery: live, history: SystemHistory(), systemPower: onCell).flow
    check(plugged?.onBattery == true && plugged?.adapterMaxWatts == nil && plugged?.adapterInputWatts == nil
            && plugged?.batteryWatts == -9.1, "a sample without input is the battery feeding the Mac")

    // Health: System Settings' Maximum Capacity (nominal over design, cut off to a whole
    // percent, at most 100) leads and drives the gauge; the full-charge estimate is the first tile.
    let nominal = BatterySnapshot(isPresent: true, percentage: 80, maximumCapacityMAh: 3968, designCapacityMAh: 4563,
                                  healthPercent: 86.96, nominalChargeCapacityMAh: 3968)
    let settings = PowerPageModel.make(battery: nominal, history: SystemHistory(), systemPower: nil)
    let maximum = DSMetaItem(key: L10n.maxCapacityKey, values: [.init(text: "86%", strong: true)])
    check(settings.health?.ratio == 86 && settings.health?.meta == [maximum] && settings.health?.label == L10n.maxCapacityKey,
          "max capacity as System Settings says it, and the gauge draws it")
    check(settings.health?.tiles.first == DSTile(label: L10n.capacityRatioTile, value: .number("87.0", unit: "%"),
                                                  help: L10n.capacityRatioHelp)
            && settings.health?.help == nil && settings.notes.isEmpty,
          "the estimate is the first tile, its tooltip saying which figure macOS shows; no footnote")
    let above = BatterySnapshot(isPresent: true, percentage: 80, designCapacityMAh: 6249, nominalChargeCapacityMAh: 6459)
    check(PowerPageModel.maximumCapacity(above) == 100 && PowerPageModel.maximumCapacity(PowerFixtureBattery.estimate) == nil,
          "max capacity stops at 100, and needs the nominal capacity")
    let estimate = PowerPageModel.make(battery: PowerFixtureBattery.estimate, history: SystemHistory(), systemPower: nil)
    check(estimate.health?.ratio == 89.4 && estimate.health?.label == DSStrings.capacityRatio
            && estimate.health?.meta.first == DSMetaItem(key: L10n.capacityRatioKey, values: [.init(text: "89.4%", strong: true)])
            && estimate.health?.help == L10n.capacityRatioEstimateHelp
            && estimate.health?.tiles.contains { $0.label == L10n.capacityRatioTile } == false,
          "without the nominal capacity the estimate leads, as before, and is not a tile too")
    L10n.language = .simplifiedChinese
    let chinese = PowerPageModel.make(battery: nominal, history: SystemHistory(), systemPower: nil)
    check(chinese.health?.meta.first?.key == "最大容量", "zh max capacity")
    L10n.language = .english

    // Every tile of the Power tab fits its tile at the 97 pt pitch, label and value: the first
    // the whole pitch, the others after the rule's 13 pt inset.
    for language in AppLanguage.allCases {
        L10n.language = language
        let page = PowerPageModel.make(battery: PreviewFixtures.battery, history: SystemHistory(), systemPower: nil)
        for row in [page.health?.tiles ?? [], page.electrical] {
            for (index, tile) in row.enumerated() {
                let room = DSGrid.tilePitch - (index == 0 ? 0 : 13)
                let label = DSTextRole.tileLabel.style.width(of: tile.label)
                let value = DSStatTile.valueWidth(tile.value) ?? DSTextRole.word.style.width(of: tile.value.spoken)
                check(label <= room && value <= room, "fit (\(language.rawValue)): the Power tile \(tile.label)")
            }
        }
    }
    L10n.language = .english

    // Condition: known strings translated, anything else passes through.
    let knownConditions: [(String, String)] = [("Good", "良好"), ("Fair", "一般"), ("Poor", "较差"),
                                               ("Check Battery", "检查电池"), ("Permanent Failure", "永久故障")]
    for (raw, chinese) in knownConditions {
        L10n.language = .english
        check(L10n.batteryConditionValue(raw) == raw, "en condition \(raw) shown as is")
        L10n.language = .simplifiedChinese
        check(L10n.batteryConditionValue(raw) == chinese, "zh condition \(raw) translated")
    }
    for language in AppLanguage.allCases {
        L10n.language = language
        for raw in ["Normal", "Service Recommended", "good", ""] {
            check(L10n.batteryConditionValue(raw) == raw, "unknown condition '\(raw)' passes through (\(language.rawValue))")
        }
    }

    // The fixture fills every section.
    L10n.language = .english
    let fixture = PowerPageModel.make(battery: PreviewFixtures.battery, history: PreviewFixtures.history,
                                      systemPower: PreviewFixtures.extras.systemPower)
    check(fixture.charge != nil && fixture.flow?.adapterMaxWatts == 67 && fixture.flow?.systemWatts == 14.2
            && fixture.history != nil && fixture.health?.tiles.count == 4 && fixture.electrical.count == 4,
          "fixture power page is complete")
}

/// A discharging battery for the history checks, and one without the nominal capacity.
private enum PowerFixtureBattery {
    static let discharging = BatterySnapshot(isPresent: true, percentage: 64, powerSource: "Battery Power", isCharging: false,
                                             powerWatts: -12)
    static let estimate = BatterySnapshot(isPresent: true, percentage: 80, maximumCapacityMAh: 4563, designCapacityMAh: 5103,
                                          healthPercent: 89.4)
}

// MARK: - System

@MainActor
private func runSystemPageChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    let none = ExtraReadings.none
    check(SystemPageModel.make(snapshot: nil, carried: .none, history: SystemHistory(), processes: nil, extras: none) == .empty,
          "no snapshot: an empty page")

    // The first snapshot of a session has no CPU usage; nothing is invented.
    let first = makeSystemSnapshot(at: 1, usage: nil)
    let firstPage = SystemPageModel.make(snapshot: first, carried: .none, history: SystemHistory(), processes: nil, extras: none)
    check(firstPage.cpu != nil && firstPage.cpu?.value == nil, "first frame: CPU section without a usage value")
    let carriedPage = SystemPageModel.make(snapshot: first, carried: DeltaValues(cpuUsagePercent: 41.5), history: SystemHistory(),
                                           processes: nil, extras: none)
    check(carriedPage.cpu?.value == "42", "a carried value fills the first frame")

    // Load: only the windows that were read, the first one strong.
    check(firstPage.cpu?.load == DSMetaItem(key: L10n.loadKey(windows: ["1", "15"]),
                                            values: [.init(text: "1.50", strong: true), .init(text: "0.80")]),
          "load shows the sampled windows only")
    let noLoad = SystemPageModel.cpu(CPUStats(logicalCoreCount: 8, physicalCoreCount: 8, usagePercent: 3, loadAverage1: nil,
                                              loadAverage5: nil, loadAverage15: nil),
                                     displayed: .none, history: SystemHistory(), processes: nil)
    check(noLoad?.load == nil && noLoad?.hasCores == false && noLoad?.hasHeat == false, "no load and no cores: both hidden")

    // Memory: unknown pressure hidden.
    check(SystemPageModel.pressureItem(.unknown) == nil && SystemPageModel.pressureItem(.normal) != nil, "unknown pressure hidden")
    check(SystemPageModel.pressureLevel(.critical) == 3, "pressure levels")

    // Disk: the startup volume first, at most three, the rest counted.
    // Decimal gigabytes, as Finder states volume sizes.
    func volume(_ name: String, root: Bool = false, total: UInt64 = 100_000_000_000,
                available: UInt64 = 40_000_000_000) -> VolumeStats {
        VolumeStats(name: name, fileSystem: "apfs", totalBytes: total, freeBytes: available, availableBytes: available,
                    isRoot: root, isRemovable: !root)
    }
    var many = makeSystemSnapshot(at: 2, usage: 5)
    many = SystemSnapshot(timestamp: many.timestamp, cpu: many.cpu, gpu: many.gpu, memory: many.memory, disk: many.disk,
                          network: many.network, thermalState: .nominal, isLowPowerModeEnabled: false, uptimeSeconds: 60,
                          limitations: [],
                          volumes: [volume("Backup"), volume("Macintosh HD", root: true), volume("Card"), volume("Stick"),
                                    volume("Full", available: 200_000_000_000)])
    let disk = SystemPageModel.disk(many)
    check(disk?.volumes.map { $0.name } == ["Macintosh HD", "Backup", "Card"] && disk?.moreVolumes == 2,
          "root volume first, three shown, the rest counted")
    check(disk?.value == "60%" && disk?.volumes.first?.usage == "60.0 / 100 GB", "disk value is the startup volume's use")
    let saturated = SystemPageModel.disk(SystemSnapshot(timestamp: Date(), cpu: nil, gpu: nil, memory: nil, disk: nil, network: nil,
                                                        thermalState: .unknown, isLowPowerModeEnabled: false, uptimeSeconds: 0,
                                                        limitations: [], volumes: [volume("Odd", root: true, available: 200 * gib)]))
    check(saturated?.volumes.first?.usedFraction == 0, "available beyond total saturates at no use")
    let fallback = SystemPageModel.disk(makeSystemSnapshot(at: 3, usage: 1))
    check(fallback?.volumes.first?.name == L10n.rootVolume && fallback?.volumes.count == 1, "without volumes the disk totals stand in")

    // Network: totals only without a Wi-Fi link reading.
    let wifiSnapshot = PreviewFixtures.system
    let linked = SystemPageModel.network(wifiSnapshot.network, displayed: .none, history: SystemHistory(),
                                         wifi: WiFiLinkReading(rssiDBm: -52, transmitRateMbps: 866, channel: 149))
    check(linked?.meta.first == .note("Wi-Fi · en0") && linked?.meta.contains { $0.key == L10n.totalKey } == false
            && linked?.meta.count == 4, "Wi-Fi link data replaces the totals")
    let unlinked = SystemPageModel.network(wifiSnapshot.network, displayed: .none, history: SystemHistory(), wifi: nil)
    check(unlinked?.meta.last?.key == L10n.totalKey, "totals without link data")
    check(SystemPageModel.wifiItems(WiFiLinkReading(rssiDBm: nil, transmitRateMbps: .nan, channel: nil)).isEmpty,
          "unread link values are hidden")

    // Tiles: thermal, temperatures, low power, uptime; unknown and invalid values hidden.
    let tiles = SystemPageModel.tiles(PreviewFixtures.system, temperatures: PreviewFixtures.extras.temperatures)
    check(tiles.map { $0.label } == [L10n.thermalTile, L10n.socTemperatureTile, L10n.ssdTemperatureTile, L10n.uptimeTile],
          "fixture: four tiles in one row; Low Power is off and has no tile")
    let bareTiles = SystemPageModel.tiles(SystemSnapshot(timestamp: Date(), cpu: nil, gpu: nil, memory: nil, disk: nil,
                                                         network: nil, thermalState: .unknown, isLowPowerModeEnabled: true,
                                                         uptimeSeconds: .nan, limitations: []), temperatures: nil)
    check(bareTiles == [DSTile(label: L10n.lowPowerTile, value: .word(L10n.onOff(true)))],
          "unknown thermal and invalid uptime give no tile")
    let parts = MonitorFormat.uptimeParts(3 * 86_400 + 4 * 3600 + 12 * 60)?.map { $0.text }.joined()
    check(parts == "3d 04h 12m", "uptime with days")
    check(MonitorFormat.uptimeParts(59 * 60)?.map { $0.text }.joined() == "0h 59m" && MonitorFormat.uptimeParts(-1) == nil,
          "uptime without days; negative is invalid")
    L10n.language = .simplifiedChinese
    check(MonitorFormat.uptimeParts(442_020)?.map { $0.text }.joined() == "5天02时47分"
            && MonitorFormat.uptimeParts(59 * 60)?.map { $0.text }.joined() == "0时59分"
            && MonitorFormat.uptimeParts(12 * 86_400 + 5 * 3600 + 7 * 60)?.map { $0.text }.joined() == "12天05时",
          "zh uptime in Chinese units, without minutes from ten days on")
    L10n.language = .english
    // Thousands are grouped wherever a number reaches four digits.
    check(MonitorFormat.diskGigabytes(245_000_000_000) == "245" && MonitorFormat.diskGigabytes(2_000_398_934_016) == "2,000"
            && MonitorFormat.diskGigabytes(9_500_000_000) == "9.5", "disk sizes group thousands")

    // GPU: nothing read, nothing shown.
    check(SystemPageModel.gpu(GPUStats(name: nil, utilizationPercent: nil), history: SystemHistory()) == nil, "empty GPU hidden")
    let named = SystemPageModel.gpu(GPUStats(name: "Apple M2", utilizationPercent: nil, coreCount: 10), history: SystemHistory())
    check(named?.value == nil && named?.showsMatrix == false && named?.caption == "Apple M2 · " + L10n.gpuCores(10),
          "GPU without utilisation keeps its caption")

    // Cell rates: two significant digits below 10.
    check(MonitorFormat.cellRate(3_100_000)?.hasPrefix("3.") == true && MonitorFormat.cellRate(3_100_000)?.count ?? 99 <= 8,
          "small rates fit the half column")
    check(MonitorFormat.cellRate(.nan) == nil, "invalid rate hidden")
    check(MonitorFormat.cellRate(66_200) == "66 KB/s" && MonitorFormat.cellRate(23_700) == "24 KB/s"
            && MonitorFormat.cellRate(3_100_000) == "3.1 MB/s" && MonitorFormat.cellRate(999_600) == "1.0 MB/s"
            && MonitorFormat.cellRate(512) == "512 B/s", "disk rates: decimal units like the sizes, whole numbers from 10 up")
    for language in AppLanguage.allCases {
        L10n.language = language
        let meta = DSTextRole.meta.style
        let widest = meta.width(of: L10n.readKey + " 999 KB/s") + 8 + meta.width(of: L10n.writeKey + " 999 KB/s")
        check(widest <= DSGrid.halfColumn, "the widest disk rates fit the half column (\(language.rawValue): \(widest) pt)")
    }
    L10n.language = .english

    // By kind adds up to the header's installed RAM: the rest of the kernel's parts is reserved.
    let hundredth = gib / 100
    let kernel = MemoryComposition(usableBytes: 744 * hundredth, appBytes: 234 * hundredth, wiredBytes: 145 * hundredth,
                                   compressedBytes: 223 * hundredth, cachedFilesBytes: 134 * hundredth, freeBytes: 8 * hundredth)
    let installed = MemoryStats(totalBytes: 8 * gib, usedBytes: 602 * hundredth, availableBytes: 142 * hundredth,
                                compressedBytes: 223 * hundredth, swapUsedBytes: nil, pressure: .normal, composition: kernel)
    let byKind = SystemPageModel.composition(installed)
    check(byKind?.total == Double(8 * gib) && byKind?.reserved.flatMap(DSFormat.gigabytes) == "0.56",
          "the bar spans the installed 8.00 GB with 0.56 GB reserved")
    check(SystemPageModel.reservedItem(byKind) == .reading(L10n.reservedKey, "0.56")
            && SystemPageModel.memory(installed, processes: nil)?.composition == byKind,
          "By kind's header states the reserved part")
    let unknownUsable = MemoryComposition(usableBytes: nil, appBytes: gib, wiredBytes: gib, compressedBytes: 0,
                                          cachedFilesBytes: gib, freeBytes: gib)
    let noUsable = MemoryStats(totalBytes: 8 * gib, usedBytes: 2 * gib, availableBytes: 2 * gib, compressedBytes: 0,
                               swapUsedBytes: nil, pressure: .normal, composition: unknownUsable)
    check(SystemPageModel.composition(noUsable)?.reserved == nil && SystemPageModel.reservedItem(SystemPageModel.composition(noUsable)) == nil,
          "no reserved part when the kernel does not say what it manages")

    // The fixture fills every section.
    let fixture = SystemPageModel.make(snapshot: PreviewFixtures.system, carried: .none, history: PreviewFixtures.history,
                                       processes: PreviewFixtures.processes, extras: PreviewFixtures.extras)
    check(fixture.cpu?.value == "23" && fixture.cpu?.hasCores == true && fixture.cpu?.hasHeat == true
            && fixture.cpu?.top.count == 3, "fixture CPU with cores, heat map and top processes")
    check(fixture.memory?.composition != nil && fixture.memory?.top.count == 3 && fixture.memory?.meta.count == 2,
          "fixture memory")
    check(fixture.network != nil && fixture.gpu?.showsMatrix == true && fixture.disk?.read != nil && fixture.tiles.count == 4,
          "fixture network, GPU, disk and tiles")
}

// MARK: - Memory

@MainActor
private func runMemoryPageChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    let apps = MemoryPageModel.apps(PreviewFixtures.processes)
    let safari = apps.first { $0.name == "Safari" }
    check(safari?.processCount == 14 && safari?.groups.map { $0.name } == ["Safari Web Content", "Safari Networking", "Safari"]
            && safari?.groups.first?.count == 12, "processes of one name fold into one group")
    check(apps.first { $0.name == "Music" }?.groups.isEmpty == true, "a single-process app has nothing to disclose")
    let terminal = apps.first { $0.name == "Terminal" }
    check(terminal?.groups.map { $0.count } == [1, 2] && terminal?.groups.last?.memoryBytes == Double(100 * mib),
          "two zsh processes: one group of two")

    // Treemap: the table's first eight and a remainder tile named like the table's bucket.
    let eight = Array(DSProcessList.sorted(apps, by: DSProcessSort()).prefix(8))
    check(MemoryPageModel.treemapItems(eight).count == 8 && !MemoryPageModel.treemapItems(eight).contains { $0.isOther },
          "eight apps: no other tile")
    let nine = eight + [DSProcessApp(id: "app:extra", name: "Extra", processCount: 1, cpuPercent: 0, memoryBytes: 1, groups: [])]
    let items = MemoryPageModel.treemapItems(nine)
    check(items.count == 9 && items.last?.isOther == true && items.last?.bytes == 1 && items.last?.name == L10n.otherProcesses,
          "nine apps: the smallest goes to the remainder, named Others")
    let mapped = MemoryPageModel.treemapItems(apps)
    let table = MemoryPageModel.table(apps: apps, state: DSProcessListState(), unreadableCount: 0)
    check(mapped.filter { !$0.isOther }.map { $0.id } == table.rows.filter { $0.kind == .app }.map { $0.id }
            && mapped.last?.bytes == table.other?.memoryBytes && mapped.last?.name == table.other?.name,
          "the map names the table's apps and its remainder equals the table's bucket, under the same name")

    // Header and activity: zero rates hidden, compression ratio first.
    let fixture = MemoryPageModel.make(snapshot: PreviewFixtures.system, history: PreviewFixtures.history,
                                       processes: PreviewFixtures.processes)
    check(fixture.header?.meta.count == 2 && fixture.header?.activity.first?.key == L10n.compressionKey,
          "header: pressure and swap; the activity line starts with compression")
    check(fixture.header?.activity.count == 4, "activity: compression and its rate, swap in, page in (zero rates hidden)")
    check(fixture.unreadableCount == 328 && fixture.apps.count == 12 && fixture.readableBytes != nil, "fixture process data")
    let quiet = MemoryActivity(pageInsPerSecond: 0, pageOutsPerSecond: 0, swapInsPerSecond: 0, swapOutsPerSecond: 0,
                               compressionsPerSecond: 0, decompressionsPerSecond: 0, intervalSeconds: 2)
    check(MemoryPageModel.activity(quiet).isEmpty && MemoryPageModel.activity(nil).isEmpty, "a quiet system has no activity line")
    check(MemoryPageModel.make(snapshot: nil, history: SystemHistory(), processes: nil) == .empty, "nothing read: an empty page")

    // The note under the table and the map: every process, the threads once read, the unreadable ones.
    let processes = PreviewFixtures.processes
    let total = processes.readableProcessCount + processes.unreadableProcessCount
    check(MemoryPageModel.processNote(processes, threads: "3,207") == DSStrings.footprintNote + " " + L10n.processCountNote(
            processes: total, threads: "3,207", unreadable: 328)
            && MemoryPageModel.processNote(processes, threads: "3,207").hasSuffix("· 3,207 threads · 328 processes of other accounts cannot be read.")
            && MemoryPageModel.processNote(nil, threads: "3,207") == DSStrings.footprintNote,
          "note: the process and thread counts with the ones that cannot be read; none without a process read")

    // The Uptime tile says since when the Mac is awake; the other tiles keep "Click to copy".
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let wake = now.addingTimeInterval(-(13 * 3_600 + 24 * 60))
    let tiles = SystemPageModel.tiles(PreviewFixtures.system, temperatures: nil)
    let helped = SystemPageModel.withAwakeHelp(tiles, awakeSince: wake, now: now)
    check(helped.first { $0.label == L10n.uptimeTile }?.help == L10n.awakeSinceHelp(MonitorFormat.shortClock(wake))
            && helped.filter { $0.label != L10n.uptimeTile }.allSatisfy { $0.help == nil }
            && SystemPageModel.withAwakeHelp(tiles, awakeSince: nil, now: now) == tiles,
          "uptime: awake since as the tile's tooltip; nothing without a reading")
    let longAgo = now.addingTimeInterval(-(2 * 86_400 + 3 * 3_600))
    check(SystemPageModel.withAwakeHelp(tiles, awakeSince: longAgo, now: now).first { $0.label == L10n.uptimeTile }?.help
            == L10n.awakeForHelp(ActivityReadings.words(2 * 86_400 + 3 * 3_600) ?? ""),
          "uptime: awake for when the wake is more than a day ago")
}

// MARK: - Chrome

@MainActor
private func runChromeChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    let battery = BatterySnapshot(isPresent: true, percentage: 82)
    let devices = DeviceSnapshot(status: .available, devices: [ConnectedDeviceSnapshot(id: "0", kind: .iPhone)], message: "")
    let values = PanelChromeModel.tabValues(system: makeSystemSnapshot(at: 1, usage: 23.4, memoryUsed: 6), carried: .none,
                                            battery: battery, devices: devices)
    check(values == PanelTabValues(cpuPercent: 23, memoryPercent: 75, batteryPercent: 82, deviceCount: 1), "tab values")
    check(MonitorPage.allCases.map { values.value(for: $0) } == ["23%", "75%", "82%", "1"], "tab value text")
    let blank = PanelChromeModel.tabValues(system: nil, carried: .none, battery: BatterySnapshot(isPresent: false, availability: .absent),
                                           devices: DeviceSnapshot(status: .timedOut, message: ""))
    check(blank == PanelTabValues(), "no reading, no tab value")
    check(PanelChromeModel.tabValues(system: makeSystemSnapshot(at: 1, usage: nil), carried: DeltaValues(cpuUsagePercent: 9),
                                     battery: nil, devices: DeviceSnapshot(status: .noDevice, message: "")).deviceCount == nil
            && PanelChromeModel.tabValues(system: makeSystemSnapshot(at: 1, usage: nil), carried: DeltaValues(cpuUsagePercent: 9),
                                          battery: nil, devices: nil).cpuPercent == 9,
          "carried CPU value, and no device count without a device")
    let tabs = PanelChromeModel.tabs(values)
    check(tabs.map { $0.id } == [0, 1, 2, 3] && tabs.map { $0.label } == ["System", "Memory", "Power", "Devices"]
            && tabs[2].value == "82%", "four tabs with live values")

    check(MonitorPage(argument: "battery") == .power && MonitorPage(argument: "power") == .power
            && MonitorPage(argument: "nope") == nil, "the old page name is an alias")
    check(MonitorPage.at(index: 0) == .system && MonitorPage.at(index: 3) == .devices && MonitorPage.at(index: 4) == nil
            && MonitorPage.allCases.allSatisfy { MonitorPage.at(index: $0.index) == $0 }, "tab positions for ⌘1…⌘4")

    let apple = MachineFacts(performanceCores: 4, efficiencyCores: 4, logicalCores: 8, memoryBytes: 8 * gib)
    let intel = MachineFacts(performanceCores: nil, efficiencyCores: nil, logicalCores: 12, memoryBytes: nil)
    check(PanelChromeModel.coreSummary(apple) == "4P+4E" && PanelChromeModel.coreSummary(intel) == L10n.coreCount(12)
            && PanelChromeModel.coreSummary(MachineFacts()) == nil, "core summary")
    check(PanelChromeModel.chip(facts: apple, host: HostSummary(chipName: "Apple M2")) == "Apple M2 · 4P+4E · 8 GB"
            && PanelChromeModel.chip(facts: MachineFacts(), host: nil) == nil, "chip line")
    check(PanelChromeModel.copySummary(facts: apple, host: HostSummary(chipName: "X", copyText: "exact")) == "exact"
            && PanelChromeModel.copySummary(facts: apple, host: nil, osVersion: "15.1") == "4P+4E · 8 GB · macOS 15.1",
          "copy summary")
    check(PanelChromeModel.liveState(interval: 2) == "live · 2 s" && PanelChromeModel.liveState(interval: nil) == "paused",
          "live state")
    check(PanelChromeModel.coreSummary(MachineFacts(superCores: 5, performanceCores: 10, efficiencyCores: 0)) == "5S+10P"
            && PanelChromeModel.coreSummary(MachineFacts(superCores: 4, efficiencyCores: 6)) == "4S+6E", "an M5's cores in the header chip")
    let m5Cores = (0..<3).map { CPUCoreStats(index: $0, kind: $0 == 2 ? .superCore : .performance, usagePercent: 10) }
    let m5CPU = SystemPageModel.cpu(CPUStats(logicalCoreCount: 3, physicalCoreCount: 3, usagePercent: 10, loadAverage1: nil, loadAverage5: nil,
                                             loadAverage15: nil, cores: m5Cores),
                                    displayed: DeltaValues(), history: SystemHistory(), processes: nil)
    check(m5CPU?.superCores == [10] && m5CPU?.performance == [10, 10] && m5CPU?.efficiency == [], "super cores are a kind of their own")
    check(PanelChromeModel.liveInterval(demand: SamplingDemand(activity: true), lowPower: false, hasBattery: true, deviceIssue: nil) == 2,
          "a custom tab with only activity blocks says live, not paused")
    check(PanelChromeModel.liveInterval(page: .memory, lowPower: false, hasBattery: false, deviceIssue: nil) == 2
            && PanelChromeModel.liveInterval(page: .power, lowPower: true, hasBattery: true, deviceIssue: nil) == 10
            && PanelChromeModel.liveInterval(page: .power, lowPower: false, hasBattery: false, deviceIssue: nil) == nil
            && PanelChromeModel.liveInterval(page: .devices, lowPower: false, hasBattery: false, deviceIssue: nil) == 30,
          "live interval per tab")
}

// MARK: - Panel state

@MainActor
private func runPanelStateChecks(_ check: (Bool, String) -> Void) {
    var copied: [String] = []
    let ui = PanelUIState(pasteboard: { copied.append($0) })
    ui.copy("")
    check(copied.isEmpty && ui.copied == nil, "nothing to copy, nothing copied")
    ui.copy("CPU 23%")
    check(copied == ["CPU 23%"] && ui.copied == "CPU 23%", "copy writes the pasteboard and shows feedback")
    check(pumpMainRunLoop(timeout: PanelUIState.feedbackDuration + 2) { ui.copied == nil }, "the feedback clears by itself")
    ui.setPinned(true)
    check(ui.pinned, "pin")

    let hover = ChartHoverState()
    var hoverChanges = 0
    let observer = hover.objectWillChange.sink { hoverChanges += 1 }
    hover.set(.cpu, slot: 41)
    hover.set(.cpu, slot: 41)
    check(hover.slot(.cpu) == 41 && hover.slot(.network) == nil && hoverChanges == 1,
          "a hovered plot position per chart, published only on change")
    hover.set(.cpu, slot: nil)
    check(hover.slot(.cpu) == nil, "leaving the chart clears it")
    observer.cancel()

    // Frozen order: frozen while the pointer is over the table, however long, released on exit.
    let apps = MemoryPageModel.apps(PreviewFixtures.processes)
    let state = MemoryPageState()
    state.tableHover(true, apps: apps)
    check(state.list.isFrozen, "hovering the table freezes the order")
    state.tableHover(false, apps: apps)
    check(!state.list.isFrozen && state.hoveredID == nil, "leaving the table releases it")
    state.tableHover(true, apps: apps)
    pumpMainRunLoop(timeout: 0.3) { false }
    check(state.list.isFrozen, "a resting pointer keeps the order frozen")
    let pages = PanelPageStates()
    pages.memory.tableHover(true, apps: apps)
    pages.pointerLeft()
    check(!pages.memory.list.isFrozen, "a tab switch or a closed panel releases the order")
    state.releaseOrder()
    state.setMode(.map)
    check(state.mode == .map, "list or map")

    // Keyboard selection walks the app rows only.
    let rows = DSProcessList.content(apps: apps, state: state.list).rows
    state.moveSelection(by: 1, rows: rows)
    check(state.selectedID == rows.first?.id, "the first step selects the first app")
    state.moveSelection(by: -1, rows: rows)
    check(state.selectedID == rows.first?.id, "selection stops at the top")
    state.moveSelection(by: 1, rows: rows)
    check(state.selectedID == rows.dropFirst().first?.id, "down moves to the next app")
    state.setSelectedExpanded(true)
    check(state.list.expanded.contains(rows[1].id), "right arrow expands the selected app")
    state.setSelectedExpanded(false)
    check(!state.list.expanded.contains(rows[1].id), "left arrow collapses it")

    // Suspension: any of the four reasons suspends; each clears on its own.
    var suspension = PanelSuspension()
    check(!suspension.isSuspended, "awake and unlocked")
    let pairs: [(PanelSuspension.Event, PanelSuspension.Event)] = [(.willSleep, .didWake), (.screensDidSleep, .screensDidWake),
                                                                   (.screenLocked, .screenUnlocked),
                                                                   (.sessionResigned, .sessionBecameActive)]
    for (start, end) in pairs {
        suspension.apply(start)
        check(suspension.isSuspended, "\(start) suspends")
        suspension.apply(end)
        check(!suspension.isSuspended, "\(end) resumes")
    }
    suspension.apply(.screenLocked)
    suspension.apply(.screensDidSleep)
    suspension.apply(.screensDidWake)
    check(suspension.isSuspended, "a locked screen stays suspended after the display wakes")
    suspension.apply(.screenUnlocked)
    check(!suspension.isSuspended, "unlocking resumes")
}
