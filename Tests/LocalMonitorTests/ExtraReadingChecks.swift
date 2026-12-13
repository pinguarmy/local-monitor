import Foundation
import SystemCore
import BatteryCore
import DeviceCore

// The part B wiring: each reader's snapshot mapped to its seam (nil → absent, values →
// displayed strings in both languages), the cadence rules, the model's reads by tab with fake
// readers, and the app-side leftovers (network gaps, helper names, child-row copy).
@MainActor
func runExtraReadingChecks(_ check: (Bool, String) -> Void) {
    runHostMappingChecks(check)
    runWiFiMappingChecks(check)
    runTemperatureMappingChecks(check)
    runSystemPowerMappingChecks(check)
    runAccessoryMappingChecks(check)
    runExtraCadenceChecks(check)
    runNetworkGapChecks(check)
    runHelperNameChecks(check)
    runExtraFixtureChecks(check)
    runExtraModelChecks(check)
    L10n.language = .english
}

private func metaText(_ items: [DSMetaItem]) -> String {
    items.map { item in ([item.key].compactMap { $0 } + item.values.map { $0.text }).joined(separator: " ") }
        .joined(separator: " · ")
}

private let os27 = OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 1)

// MARK: - Host

@MainActor
private func runHostMappingChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    let summary = HostSummary.make(PreviewFixtures.host, os: os27)
    let full = "Apple M2 · 4P+4E · 8 GB · macOS 27.0.1 (26A434) · Mac14,2"
    check(summary.chipName == "Apple M2" && summary.copyText == full,
          "host: chip, cores, RAM, the macOS version with its build, and the model id (FINAL-SPEC O3)")
    let copy = summary.copyText ?? ""
    check(!copy.contains("Version") && !copy.contains("Build"), "host: no Version … (Build …) string")
    check(HostSummary.make(PreviewFixtures.host, os: OperatingSystemVersion(majorVersion: 15, minorVersion: 1, patchVersion: 0))
            .copyText?.hasSuffix("macOS 15.1 (26A434) · Mac14,2") == true, "host: a .0 patch level is left out")
    // Only a model id and a build of the usual shape are copied: never a name, serial or UUID
    // that a reader might return in their place.
    check(HostSummary.modelID("MacBookPro18,3") == "MacBookPro18,3" && HostSummary.modelID("VirtualMac2,1") == "VirtualMac2,1"
            && HostSummary.modelID("C02ABC123DEF") == nil && HostSummary.modelID("Jane's MacBook Pro") == nil
            && HostSummary.modelID("Mac14,2 ") == nil && HostSummary.modelID(nil) == nil, "host: model id shape")
    check(HostSummary.buildID("24B2083") == "24B2083" && HostSummary.buildID("23F79a") == "23F79a"
            && HostSummary.buildID("8D3C1E2A-0000") == nil && HostSummary.buildID("Build 26A434") == nil
            && HostSummary.buildID("") == nil, "host: build shape")
    let odd = HostInfo(chipName: "Apple M2", modelIdentifier: "Someone's Mac", logicalCoreCount: 8, memoryBytes: 8 << 30,
                       osBuild: "not a build")
    check(HostSummary.make(odd, os: os27).copyText == "Apple M2 · \(L10n.coreCount(8)) · 8 GB · macOS 27.0.1",
          "host: an identifier of another shape is left out")
    let intel = HostInfo(chipName: "Intel(R) Core(TM) i7-9750H CPU @ 2.60GHz", logicalCoreCount: 12, memoryBytes: 16 << 30)
    L10n.language = .simplifiedChinese
    let intelSummary = HostSummary.make(intel, os: os27)
    check(intelSummary.chipName == nil && intelSummary.copyText == "12 核 · 16 GB · macOS 27.0.1",
          "host zh: no Apple chip name, logical cores, RAM, version")
    L10n.language = .english
    check(HostSummary.make(HostInfo(), os: OperatingSystemVersion(majorVersion: 0, minorVersion: 0, patchVersion: 0))
            == HostSummary(chipName: nil, copyText: nil), "host: nothing read → no chip name, no copy text")
    check(PanelChromeModel.copySummary(facts: MachineFacts(), host: summary) == full
            && PanelChromeModel.chip(facts: MachineFacts(performanceCores: 4, efficiencyCores: 4, memoryBytes: 8 << 30),
                                     host: summary) == "Apple M2 · 4P+4E · 8 GB", "host: the chip and its copy text")
    // This Mac, through the real reader: nothing personal in what the chip copies.
    let live = HostSummary.make(HostInfoReader.read(), os: ProcessInfo.processInfo.operatingSystemVersion).copyText ?? ""
    let personal = [NSUserName(), NSFullUserName()].filter { $0.count >= 3 }
    check(!live.isEmpty && !personal.contains { live.localizedCaseInsensitiveContains($0) },
          "host: the live summary names no user")
}

// MARK: - Wi-Fi

@MainActor
private func runWiFiMappingChecks(_ check: (Bool, String) -> Void) {
    let link = WiFiLinkReading.make(PreviewFixtures.wifi)
    check(link == WiFiLinkReading(rssiDBm: -52, transmitRateMbps: 866, channel: 149), "wifi: a connected link maps")
    for state in [WiFiState.noInterface, .off, .notConnected] {
        check(WiFiLinkReading.make(WiFiSnapshot(state: state)) == nil, "wifi: \(state.rawValue) → absent")
    }
    check(WiFiLinkReading.make(WiFiSnapshot(state: .connected)) == nil, "wifi: connected without link data → absent")
    let bare = WiFiLinkReading.make(WiFiSnapshot(state: .connected, link: WiFiLink(rssiDBm: -70, transmitRateMbps: .nan)))
    check(bare == WiFiLinkReading(rssiDBm: -70, transmitRateMbps: nil, channel: nil), "wifi: an unreadable rate is dropped")

    var wifiNetwork = PreviewFixtures.system.network
    let history = SystemHistory()
    for language in AppLanguage.allCases {
        L10n.language = language
        let meta = SystemPageModel.network(wifiNetwork, displayed: .none, history: history, wifi: link)?.meta ?? []
        let text = metaText(meta)
        check(text.contains("−52 dBm") && text.contains("866 Mbps") && text.contains(L10n.channelKey + " 149"),
              "wifi (\(language.rawValue)): RSSI, rate and channel in the Network meta: \(text)")
        let onlyRSSI = metaText(SystemPageModel.network(wifiNetwork, displayed: .none, history: history, wifi: bare)?.meta ?? [])
        check(onlyRSSI.contains("−70 dBm") && !onlyRSSI.contains("Mbps"), "wifi (\(language.rawValue)): absent parts leave no hole")
    }
    L10n.language = .english
    let noWiFi = metaText(SystemPageModel.network(wifiNetwork, displayed: .none, history: history, wifi: nil)?.meta ?? [])
    check(!noWiFi.contains("dBm") && noWiFi.contains("Wi-Fi"), "wifi: not read → the meta names the interface only")
    // An Ethernet interface carries the most traffic: no Wi-Fi link next to it.
    wifiNetwork = NetworkStats(receivedBytes: 10, sentBytes: 10, downloadBytesPerSecond: nil, uploadBytesPerSecond: nil,
                               intervalSeconds: nil,
                               interfaces: [NetworkInterfaceStats(name: "en0", kind: .wifi, receivedBytes: 1, sentBytes: 1,
                                                                  downloadBytesPerSecond: nil, uploadBytesPerSecond: nil),
                                            NetworkInterfaceStats(name: "en5", kind: .ethernet, receivedBytes: 9, sentBytes: 9,
                                                                  downloadBytesPerSecond: nil, uploadBytesPerSecond: nil)])
    let ethernet = metaText(SystemPageModel.network(wifiNetwork, displayed: .none, history: history, wifi: link)?.meta ?? [])
    check(!ethernet.contains("dBm") && ethernet.contains("en5"), "wifi: never shown next to an Ethernet interface")
}

// MARK: - Temperatures

@MainActor
private func runTemperatureMappingChecks(_ check: (Bool, String) -> Void) {
    check(TemperatureReadings.make(PreviewFixtures.temperatures) == TemperatureReadings(socCelsius: 46.2, ssdCelsius: 38),
          "temperatures: available values map")
    for status in [TemperatureStatus.unsupported, .unavailable] {
        check(TemperatureReadings.make(TemperatureSnapshot(status: status, socCelsius: 40)) == nil,
              "temperatures: \(status.rawValue) → absent")
    }
    check(TemperatureReadings.make(TemperatureSnapshot(status: .available)) == nil, "temperatures: no value → absent")
    check(TemperatureReadings.make(TemperatureSnapshot(status: .available, socCelsius: 140, storageCelsius: 31))
            == TemperatureReadings(socCelsius: nil, ssdCelsius: 31), "temperatures: an implausible value is dropped")

    let snapshot = PreviewFixtures.system
    let both = TemperatureReadings.make(PreviewFixtures.temperatures)
    for language in AppLanguage.allCases {
        L10n.language = language
        let tiles = SystemPageModel.tiles(snapshot, temperatures: both)
        check(tiles.map { $0.label } == [L10n.thermalTile, L10n.socTemperatureTile, L10n.ssdTemperatureTile, L10n.uptimeTile],
              "temperatures (\(language.rawValue)): Thermal · SoC · SSD · Uptime")
        check(tiles.first { $0.label == L10n.socTemperatureTile }?.value == .number("46.2", unit: "°C")
                && tiles.first { $0.label == L10n.ssdTemperatureTile }?.value == .number("38.0", unit: "°C"),
              "temperatures (\(language.rawValue)): values in °C")
        // One row at 388 pt: at most four tiles, and every value but the last fits its 97 pt pitch.
        let lowPower = SystemSnapshot(timestamp: snapshot.timestamp, cpu: snapshot.cpu, gpu: snapshot.gpu, memory: snapshot.memory,
                                      disk: snapshot.disk, network: snapshot.network, thermalState: .serious,
                                      isLowPowerModeEnabled: true, uptimeSeconds: snapshot.uptimeSeconds, limitations: [],
                                      secondsSinceBoot: 400 * 86_400)
        for row in [tiles, SystemPageModel.tiles(lowPower, temperatures: both)] {
            let fits = row.dropLast().allSatisfy { tile in
                DSStatTile.valueWidth(tile.value).map { $0 <= DSStatTile.valueRoom } ?? true
            }
            check(row.count <= SystemPageModel.maxTiles && DSTileRow.rows(row, perRow: 4).count == 1 && fits,
                  "temperatures (\(language.rawValue)): the tiles stay one row of \(row.count)")
        }
        let none = SystemPageModel.tiles(snapshot, temperatures: nil)
        check(!none.contains { $0.label == L10n.socTemperatureTile || $0.label == L10n.ssdTemperatureTile },
              "temperatures (\(language.rawValue)): not read → no tile and no hole")
    }
    L10n.language = .english
}

// MARK: - Whole-Mac power

@MainActor
private func runSystemPowerMappingChecks(_ check: (Bool, String) -> Void) {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    check(SystemPowerReading.make(nil, now: now) == nil, "system power: no telemetry → absent")
    let fresh = SystemPowerTelemetry(systemLoadWatts: 7.5, adapterInputWatts: 7.5, batteryWatts: 0,
                                     updatedAt: now.addingTimeInterval(-40))
    check(SystemPowerReading.make(fresh, now: now) == SystemPowerReading(systemWatts: 7.5, adapterInputWatts: 7.5, batteryWatts: 0,
                                                                        updatedAt: now.addingTimeInterval(-40)),
          "system power: the load, the input and the battery of one sample, and its update time")
    let stale = SystemPowerTelemetry(systemLoadWatts: 7.5, updatedAt: now.addingTimeInterval(-SystemPowerReading.staleAfter - 1))
    check(SystemPowerReading.make(stale, now: now) == nil, "system power: stale telemetry is not shown")
    check(SystemPowerReading.make(SystemPowerTelemetry(adapterInputWatts: 20, batteryWatts: 3), now: now) == nil
            && SystemPowerReading.make(SystemPowerTelemetry(systemLoadWatts: .nan), now: now) == nil
            && SystemPowerReading.make(SystemPowerTelemetry(systemLoadWatts: -1), now: now) == nil,
          "system power: no plausible load → absent")
    check(SystemPowerReading.make(SystemPowerTelemetry(systemLoadWatts: 5), now: now)?.updatedAt == nil,
          "system power: a load without an update time is kept, unlabelled")
    for language in AppLanguage.allCases {
        L10n.language = language
        let reading = SystemPowerReading.make(fresh, now: now)
        let page = PowerPageModel.make(battery: PreviewFixtures.battery, history: SystemHistory(), systemPower: reading)
        check(page.flow?.systemWatts == 7.5
                && page.flow?.meta == [.note(L10n.updated(MonitorFormat.clock(now.addingTimeInterval(-40))))],
              "system power (\(language.rawValue)): the System node and \"updated hh:mm:ss\"")
        let without = PowerPageModel.make(battery: PreviewFixtures.battery, history: SystemHistory(), systemPower: nil)
        check(without.flow?.systemWatts == nil && without.flow?.meta == [], "system power (\(language.rawValue)): absent node")
    }
    L10n.language = .english
}

// MARK: - Accessories

@MainActor
private func runAccessoryMappingChecks(_ check: (Bool, String) -> Void) {
    check(AccessoryReading.make(AccessoryBatterySnapshot(isAvailable: false)) == nil, "accessories: unavailable → no section")
    check(AccessoryReading.make(AccessoryBatterySnapshot(isAvailable: true)) == [], "accessories: none found → empty")
    let rows = AccessoryReading.make(PreviewFixtures.accessories) ?? []
    check(rows.map { $0.kind } == ["headphones", "keyboard", "mouse"], "accessories: earbuds and their case are one row")
    check(rows.first?.parts.map { $0.key } == ["L", "R", "C"] && rows.first?.parts.map { $0.percent } == [80, 85, 62],
          "accessories: L, R and the case")
    let twoPairs = AccessoryBatterySnapshot(isAvailable: true, accessories: [
        AccessoryBattery(id: "headphones-1", kind: .headphones, parts: [AccessoryBatteryPart(side: .right, percent: 50),
                                                                        AccessoryBatteryPart(side: .left, percent: 40)]),
        AccessoryBattery(id: "headphones-2", kind: .headphones, percent: 70),
        AccessoryBattery(id: "chargingCase-1", kind: .chargingCase, percent: 90),
        AccessoryBattery(id: "accessory-1", kind: .accessory),
    ])
    let unpaired = AccessoryReading.make(twoPairs) ?? []
    check(unpaired.map { $0.id } == ["headphones-1", "headphones-2", "chargingCase-1"],
          "accessories: with two pairs the case stays its own row; an accessory without a value is dropped")
    check(unpaired.first?.parts.map { $0.key } == ["L", "R"], "accessories: left before right")
    // Names are shown now (the rule changed); earbuds and a case with the same name are one row,
    // two named ones that differ never are.
    let rowNames: [String?] = rows.map { $0.name }
    check(rowNames == ["Travel Earbuds", "Desk Keyboard", "Desk Mouse"], "accessories: names carried")
    let strangers = AccessoryBatterySnapshot(isAvailable: true, accessories: [
        AccessoryBattery(id: "headphones-1", kind: .headphones, parts: [AccessoryBatteryPart(side: .left, percent: 40),
                                                                        AccessoryBatteryPart(side: .right, percent: 50)],
                         name: "Earbuds A"),
        AccessoryBattery(id: "chargingCase-1", kind: .chargingCase, percent: 90, name: "Earbuds B"),
    ])
    check((AccessoryReading.make(strangers) ?? []).count == 2, "accessories: a case named for other earbuds is not joined")
    let suffixed = AccessoryBatterySnapshot(isAvailable: true, accessories: [
        AccessoryBattery(id: "headphones-1", kind: .headphones, parts: [AccessoryBatteryPart(side: .left, percent: 90),
                                                                        AccessoryBatteryPart(side: .right, percent: 91)],
                         name: "Travel Earbuds"),
        AccessoryBattery(id: "chargingCase-1", kind: .chargingCase, percent: 78, name: "Travel Earbuds Case"),
    ])
    let suffixedRows = AccessoryReading.make(suffixed) ?? []
    let suffixedKeys: [String?] = suffixedRows.first?.parts.map { $0.key } ?? []
    check(suffixedRows.count == 1 && suffixedKeys == ["L", "R", "C"], "accessories: a case named \"<earbuds> Case\" joins its earbuds")
    check(AccessoryReading.caseName("travel earbuds charging case", belongsTo: "Travel Earbuds")
          && !AccessoryReading.caseName("Travel Earbuds 2", belongsTo: "Travel Earbuds")
          && !AccessoryReading.caseName("Earbuds B Case", belongsTo: "Earbuds A")
          && !AccessoryReading.caseName(nil, belongsTo: "Earbuds A"), "accessories: case name rule")
    let byName = AccessoryBatterySnapshot(isAvailable: true, accessories: [
        AccessoryBattery(id: "headphones-1", kind: .headphones, parts: [AccessoryBatteryPart(side: .left, percent: 40),
                                                                        AccessoryBatteryPart(side: .right, percent: 50)],
                         name: "Earbuds A"),
        AccessoryBattery(id: "headphones-2", kind: .headphones, parts: [AccessoryBatteryPart(side: .left, percent: 60),
                                                                        AccessoryBatteryPart(side: .right, percent: 70)],
                         name: "Earbuds B"),
        AccessoryBattery(id: "chargingCase-1", kind: .chargingCase, percent: 90, name: "Earbuds B"),
    ])
    let joined = AccessoryReading.make(byName) ?? []
    let joinedIDs: [String] = joined.map { $0.id }
    check(joinedIDs == ["headphones-1", "headphones-2"], "accessories: with two pairs the case joins the earbuds of its name")
    let joinedKeys: [String?] = joined.last?.parts.map { $0.key } ?? []
    check(joinedKeys == ["L", "R", "C"] && joined.first?.parts.count == 2, "accessories: and only those")
    for language in AppLanguage.allCases {
        L10n.language = language
        let shown = DevicesPageModel.make(snapshot: nil, showsProgress: false, accessories: rows)
        let shownNames: [String] = shown.accessories.map { $0.name }
        check(shownNames == ["Travel Earbuds", "Desk Keyboard", "Desk Mouse"], "accessories (\(language.rawValue)): names shown")
        let page = DevicesPageModel.make(snapshot: nil, showsProgress: false, accessories: rows, hidesNames: true)
        let names = page.accessories.map { $0.name }
        check(names == [L10n.accessoryKind("headphones"), L10n.accessoryKind("keyboard"), L10n.accessoryKind("mouse")]
                && page.accessories.first?.gauges.map { $0.key } == ["L", "R", "C"],
              "accessories (\(language.rawValue)): hidden names are kinds, with part keys: \(names)")
        check(!page.accessories.contains { $0.copyText.contains("Travel") || $0.copyText.contains("Desk") },
              "accessories (\(language.rawValue)): a hidden name is not copied either")
        check(language == .english ? names == ["Headphones", "Keyboard", "Mouse"] : names == ["耳机", "键盘", "鼠标"],
              "accessories (\(language.rawValue)): translated kinds")
        check(L10n.accessoryKind("chargingCase") != L10n.accessoryKind("accessory")
                && L10n.accessoryKind("speaker") != L10n.accessoryKind("accessory"), "accessories: every kind is named")
        check(DevicesPageModel.make(snapshot: nil, showsProgress: false, accessories: nil).accessories.isEmpty,
              "accessories (\(language.rawValue)): not read → no rows")
    }
    L10n.language = .english
}

// MARK: - Cadence

@MainActor
private func runExtraCadenceChecks(_ check: (Bool, String) -> Void) {
    check(SamplingPolicy.readsSystemExtras(page: .system, sinceLastRead: nil, lowPower: false, opening: false)
            && !SamplingPolicy.readsSystemExtras(page: .memory, sinceLastRead: nil, lowPower: false, opening: true)
            && !SamplingPolicy.readsSystemExtras(page: .power, sinceLastRead: nil, lowPower: false, opening: true)
            && !SamplingPolicy.readsSystemExtras(page: .devices, sinceLastRead: nil, lowPower: false, opening: true),
          "Wi-Fi and temperatures are read on the System tab only")
    check(!SamplingPolicy.readsSystemExtras(page: .system, sinceLastRead: 3, lowPower: false, opening: true)
            && SamplingPolicy.readsSystemExtras(page: .system, sinceLastRead: 5, lowPower: false, opening: true),
          "opening the tab reads unless the last read is younger than 5 s")
    check(!SamplingPolicy.readsSystemExtras(page: .system, sinceLastRead: 8, lowPower: false, opening: false)
            && SamplingPolicy.readsSystemExtras(page: .system, sinceLastRead: 9.6, lowPower: false, opening: false)
            && !SamplingPolicy.readsSystemExtras(page: .system, sinceLastRead: 12, lowPower: true, opening: false)
            && SamplingPolicy.readsSystemExtras(page: .system, sinceLastRead: 19, lowPower: true, opening: false),
          "on ticks: every 10 s, 20 s in Low Power Mode, a little early tolerated")
    check(SamplingPolicy.readsWiFi(primaryInterface: .wifi) && !SamplingPolicy.readsWiFi(primaryInterface: .ethernet)
            && !SamplingPolicy.readsWiFi(primaryInterface: .other) && !SamplingPolicy.readsWiFi(primaryInterface: nil),
          "the Wi-Fi link is read only next to a Wi-Fi interface")
    check(SamplingPolicy.accessoryInterval(panelVisible: true, page: .devices, isSleeping: false, lowPower: false) == 30
            && SamplingPolicy.accessoryInterval(panelVisible: true, page: .devices, isSleeping: false, lowPower: true) == 60
            && SamplingPolicy.accessoryInterval(panelVisible: false, page: .devices, isSleeping: false, lowPower: false) == nil
            && SamplingPolicy.accessoryInterval(panelVisible: true, page: .devices, isSleeping: true, lowPower: false) == nil
            && MonitorPage.allCases.filter { $0 != .devices }.allSatisfy {
                SamplingPolicy.accessoryInterval(panelVisible: true, page: $0, isSleeping: false, lowPower: false) == nil
            }, "accessories: every 30 s (60 s Low Power) on a visible Devices tab only")
    check(SamplingPolicy.temperatureResetDelay >= SamplingPolicy.systemExtrasPeriod(lowPower: true),
          "the sensor connection outlives a Low Power interval")
}

// MARK: - Network gaps and 64-bit totals

@MainActor
private func runNetworkGapChecks(_ check: (Bool, String) -> Void) {
    // One direction missed a sample (its counter was reset): a gap there, the other drawn whole.
    let mirror = ChartTime.displayMirror(download: [1, 2, 3, nil, 5], upload: [1, 2, 3, 4, 5])
    check(mirror.download == [1, 2, 3, nil, 5] && mirror.upload == [1, 2, 3, 4, 5],
          "a download gap does not blank the upload trace")
    let upGap = ChartTime.displayMirror(download: [1, 2, 3, 4, 5], upload: [1, 2, 3, 4, nil])
    check(upGap.download == [1, 2, 3, 4, 5] && upGap.upload == [1, 2, 3, 4, nil], "an upload gap stays a gap")

    var history = SystemHistory(capacity: 8)
    history.append(makeSystemSnapshot(at: 1, usage: 1, download: 100, upload: 10))
    history.append(makeSystemSnapshot(at: 2, usage: 1, download: nil, upload: 12))
    check(history.networkDownloadBytesPerSecond.values == [100, nil] && history.networkUploadBytesPerSecond.values == [10, 12],
          "a nil total rate is recorded as a gap, never as 0")
    let snapshot = makeSystemSnapshot(at: 3, usage: 1, download: nil, upload: 12, received: 5 << 32)
    let shown = SnapshotContinuity.displayed(snapshot, carried: .none)
    let network = SystemPageModel.network(snapshot.network, displayed: shown, history: history, wifi: nil)
    check(network?.downloadNow == nil && network?.uploadNow == 12, "the readout shows the measured direction only")
    let total = metaText(network?.meta ?? [])
    check(total.contains("20.0 GB"), "a 64-bit total above 4 GiB is shown whole: \(total)")
}

// MARK: - Process names and child-row copy

@MainActor
private func runHelperNameChecks(_ check: (Bool, String) -> Void) {
    for language in AppLanguage.allCases {
        L10n.language = language
        let web = MemoryPageModel.displayName("com.apple.WebKit.WebContent", isApp: false)
        check(language == .english ? web == "WebKit (Web Content)" : web == "WebKit（网页内容）",
              "helper (\(language.rawValue)): WebKit content gets a readable label")
        check(MemoryPageModel.displayName("com.apple.WebKit.Networking", isApp: false) != "WebKit.Networking"
                && MemoryPageModel.displayName("com.apple.WebKit.GPU", isApp: false) != "WebKit.GPU",
              "helper (\(language.rawValue)): the other WebKit helpers too")
    }
    L10n.language = .english
    check(MemoryPageModel.displayName("com.apple.WebKit.WebContent.CaptivePortal", isApp: false) == "WebKit (Web Content)"
            && MemoryPageModel.displayName("com.apple.WebKit.WebContentX", isApp: false) == "WebKit.WebContentX"
            && MemoryPageModel.displayName("com.apple.WebKit.WebContent", isApp: true) == "com.apple.WebKit.WebContent"
            && MemoryPageModel.displayName("node", isApp: false) == "node",
          "helper labels match whole name components of executables only")

    // The child row of an expanded app, as the table really builds it, copies its own name and PIDs.
    let snapshot = PreviewFixtures.processes
    let apps = MemoryPageModel.apps(snapshot)
    var state = DSProcessListState()
    state.expand("app:com.apple.Safari")
    let rows = MemoryPageModel.table(apps: apps, state: state, unreadableCount: 0).rows
    let child = rows.first { $0.kind == .group && $0.id.hasPrefix("app:com.apple.Safari/") && $0.name.contains("Web Content") }
    let target = child.flatMap { MemoryPageModel.copyTarget(rowID: $0.id, kind: $0.kind, snapshot: snapshot) }
    let expected = snapshot.groups.first { $0.id == "app:com.apple.Safari" }?.processes
        .filter { $0.name == "Safari Web Content" }.map { $0.pid }
    check(target?.name == "Safari Web Content" && target?.pids == expected && target?.pids.count == 12,
          "an expanded child row copies its own name and only its PIDs")
    let networking = rows.first { $0.kind == .group && $0.name.contains("Networking") }
    let networkingTarget = networking.flatMap { MemoryPageModel.copyTarget(rowID: $0.id, kind: $0.kind, snapshot: snapshot) }
    check(networkingTarget?.name == "Safari Networking" && networkingTarget?.pids.count == 1, "another child row: its one PID")
}

// MARK: - Fixtures

@MainActor
private func runExtraFixtureChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    let extras = PreviewFixtures.extras
    check(extras.host?.copyText == "Apple M2 · 4P+4E · 8 GB · macOS 27.0.1 (26A434) · Mac14,2" && extras.wifi != nil && extras.temperatures != nil
            && extras.systemPower?.systemWatts == 14.2 && extras.accessories?.count == 3,
          "the fixture fills every part B seam")
    check(SystemPowerReading.make(PreviewFixtures.battery.systemPower, now: PreviewFixtures.battery.timestamp)?.systemWatts
            == extras.systemPower?.systemWatts, "the fixture battery carries the same whole-Mac power")
    let system = SystemPageModel.make(snapshot: PreviewFixtures.system, carried: .none, history: PreviewFixtures.history,
                                      processes: PreviewFixtures.processes, extras: extras)
    check(metaText(system.network?.meta ?? []).contains("dBm")
            && system.tiles.contains { $0.label == L10n.socTemperatureTile }, "the fixture System page shows Wi-Fi and temperatures")
    let devices = DevicesPageModel.make(snapshot: PreviewFixtures.devices, showsProgress: false, accessories: extras.accessories)
    check(devices.accessories.count == 3 && devices.devices.count == 2, "the fixture Devices page shows accessories")
}

// MARK: - Model: which tab reads what

@MainActor
private func runExtraModelChecks(_ check: (Bool, String) -> Void) {
    let calls = Locked<[String]>([])
    let onMain = Locked(false)
    func note(_ name: String) {
        if Thread.isMainThread { onMain.update { $0 = true } }
        calls.update { $0.append(name) }
    }
    let sources = ExtraSources(host: { note("host"); return PreviewFixtures.host },
                               wifi: { note("wifi"); return PreviewFixtures.wifi },
                               temperatures: { note("temperatures"); return PreviewFixtures.temperatures },
                               resetTemperatures: { note("reset") },
                               accessories: { note("accessories"); return PreviewFixtures.accessories })
    func count(_ name: String) -> Int { calls.get().filter { $0 == name }.count }
    let monitor = MonitorModel(systemRead: { PreviewFixtures.system }, processRead: { emptyProcesses() },
                               extraSources: sources, usesDeviceMonitor: false)
    let battery = BatteryModel(read: { PreviewFixtures.battery })
    check(calls.get().isEmpty && monitor.extrasStore.readings == .none, "no part B read before the panel shows")

    monitor.updateVisibility(true)
    check(pumpMainRunLoop { monitor.extrasStore.readings.wifi != nil && monitor.extrasStore.readings.temperatures != nil
                              && monitor.extrasStore.readings.host != nil },
          "the System tab reads host, Wi-Fi and temperatures")
    check(count("host") == 1 && count("wifi") == 1 && count("temperatures") == 1 && count("accessories") == 0,
          "one read of each on opening; no accessories on System")
    monitor.select(.memory)
    monitor.select(.system)
    pumpMainRunLoop(timeout: 0.2) { false }
    check(count("wifi") == 1 && count("temperatures") == 1, "a quick return to System does not read again")

    monitor.select(.devices)
    check(pumpMainRunLoop { monitor.extrasStore.readings.accessories?.count == 3 } && monitor.isAccessoryTimerRunning,
          "the Devices tab reads accessories and keeps their timer")
    monitor.select(.power)
    check(!monitor.isAccessoryTimerRunning, "leaving the Devices tab stops the accessory timer")
    monitor.battery = battery
    check(monitor.extrasStore.readings.systemPower?.systemWatts == 14.2, "whole-Mac power comes with the battery read")
    check(monitor.extras.isTemperatureResetScheduled, "the sensor connection is let go later once System is hidden")

    monitor.updateVisibility(false)
    monitor.updateVisibility(true)
    monitor.updateVisibility(false)
    let before = calls.get()
    pumpMainRunLoop(timeout: 0.3) { false }
    check(calls.get() == before && count("host") == 1, "host read once; nothing read while hidden")
    check(!onMain.get(), "part B readers never run on the main thread")
    monitor.stop()
    withExtendedLifetime(battery) {}
}
