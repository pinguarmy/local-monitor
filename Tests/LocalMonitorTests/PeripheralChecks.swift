import Foundation
import AppKit
import BatteryCore
import SystemCore
import DeviceCore

// The Devices tab beyond iPhone and iPad: its sections from the fixture in both languages,
// names shown and hidden (in what is drawn and in what is copied), rows that fit the column,
// the empty states, the Bluetooth switch's notes, the tab strip's count, the formats, the
// settings and the ⋯ menu item, and the sampler: active only while the tab is visible, events
// coalesced, Bluetooth asked for only when the switch is turned on, nothing while hidden.
@MainActor
func runPeripheralChecks(_ check: (Bool, String) -> Void) {
    runPeripheralCatalogChecks(check)
    runPeripheralPageChecks(check)
    runPeripheralEmptyStateChecks(check)
    runPeripheralFormatChecks(check)
    runPeripheralSettingsChecks(check)
    runPeripheralSamplerChecks(check)
    runPeripheralModelChecks(check)
    L10n.language = .english
}

// MARK: - Catalog

@MainActor
private func runPeripheralCatalogChecks(_ check: (Bool, String) -> Void) {
    var translated: [(String, () -> String)] = [
        ("phoneSection", { L10n.phoneSection }), ("displaysSection", { L10n.displaysSection }),
        ("audioSection", { L10n.audioSection }), ("controllersSection", { L10n.controllersSection }),
        ("deviceCount", { L10n.deviceCount(3) }), ("deviceCountOne", { L10n.deviceCount(1) }),
        ("displayCount", { L10n.displayCount(2) }), ("noDevicesFound", { L10n.noDevicesFound }),
        ("noDevicesFoundDetail", { L10n.noDevicesFoundDetail }), ("peripheralNote", { L10n.peripheralNote }),
        ("hideDeviceNames", { L10n.hideDeviceNames }), ("showAllBluetooth", { L10n.showAllBluetooth }),
        ("bluetoothOffHint", { L10n.bluetoothOffHint }), ("bluetoothDenied", { L10n.bluetoothDenied }),
        ("bluetoothNotAsked", { L10n.bluetoothNotAsked }), ("bluetoothRequesting", { L10n.bluetoothRequesting }),
        ("bluetoothUnavailable", { L10n.bluetoothUnavailable }), ("bluetoothNoneConnected", { L10n.bluetoothNoneConnected }),
        ("busCurrentKey", { L10n.busCurrentKey }), ("busLimitKey", { L10n.busLimitKey }),
        ("builtInDisplay", { L10n.builtInDisplay }), ("externalDisplay", { L10n.externalDisplay }),
        ("mainDisplayTag", { L10n.mainDisplayTag }), ("mirrorDisplayTag", { L10n.mirrorDisplayTag }),
        ("audioOutputKind", { L10n.audioOutputKind }), ("audioInputKind", { L10n.audioInputKind }),
        ("audioDeviceKind", { L10n.audioDeviceKind }), ("audioOutput", { L10n.audioOutput }),
        ("audioInput", { L10n.audioInput }), ("audioDefaultKey", { L10n.audioDefaultKey }),
        ("gameControllerKind", { L10n.gameControllerKind }), ("controllerCharging", { L10n.controllerCharging }),
        ("controllerFull", { L10n.controllerFull }), ("deviceNote", { L10n.deviceNote }),
        ("noDeviceDetail", { L10n.noDeviceDetail }), ("stepConnectCable", { L10n.stepConnectCable }),
        ("stepKeepConnectedAndUnlock", { L10n.stepKeepConnectedAndUnlock }),
    ]
    for kind in BluetoothDeviceKind.allCases { translated.append(("bluetooth \(kind.rawValue)", { L10n.bluetoothKind(kind) })) }
    for kind in USBDeviceKind.allCases { translated.append(("usb \(kind.rawValue)", { L10n.usbKind(kind) })) }
    for transport in [AudioTransport.builtIn, .bluetooth, .bluetoothLE, .thunderbolt, .virtual, .aggregate, .continuity] {
        translated.append(("audio transport \(transport.rawValue)", { L10n.audioTransport(transport) ?? "" }))
    }
    for (name, text) in translated {
        L10n.language = .english
        let english = text()
        L10n.language = .simplifiedChinese
        let chinese = text()
        check(!english.isEmpty && !chinese.isEmpty && english != chinese, "devices catalog \(name) translated")
        check(!containsCJK(english) && containsCJK(chinese), "devices catalog \(name) in the right script")
    }
    // Words that read the same in both languages.
    for language in AppLanguage.allCases {
        L10n.language = language
        let badges: [String] = [L10n.transportBadge(.usb), L10n.transportBadge(.wifi)]
        check(badges == ["USB", "Wi-Fi"], "transport badges (\(language.rawValue))")
        let transports: [String?] = [L10n.audioTransport(.usb), L10n.audioTransport(.hdmi), L10n.audioTransport(.airPlay),
                                     L10n.audioTransport(.unknown)]
        let expected: [String?] = ["USB", "HDMI", "AirPlay", nil]
        check(transports == expected, "audio transport names (\(language.rawValue))")
    }
    let flagged = HarnessOptions(arguments: ["app", "--hide-names", "--preview-full-height"])
    let plain = HarnessOptions(arguments: ["app"])
    check(flagged.hideNames && flagged.previewFullHeight, "--hide-names and --preview-full-height parsed")
    check(!plain.hideNames && !plain.previewFullHeight, "neither flag by default")
}

// MARK: - Page

@MainActor
private func runPeripheralPageChecks(_ check: (Bool, String) -> Void) {
    let accessories = AccessoryReading.make(PreviewFixtures.accessories)
    for language in AppLanguage.allCases {
        L10n.language = language
        let tag = language.rawValue
        // Built in the language of the check: the fixture names built-in devices in it.
        let peripherals = PreviewFixtures.peripherals
        let page = DevicesPageModel.make(snapshot: PreviewFixtures.devices, showsProgress: false, accessories: accessories,
                                         peripherals: peripherals, showsAllBluetooth: true)
        check(page.visibleSections == [.phone, .bluetooth, .usb, .displays, .audio, .controllers],
              "every section, in order (\(tag)): \(page.visibleSections)")
        check(page.phoneSection == .devices, "iPhone and iPad shown (\(tag))")
        check(page.devices.count == 2 && page.emptyState == nil, "two cards, no empty state (\(tag))")
        let accessoryNames: [String] = page.accessories.map { $0.name }
        check(accessoryNames == ["Travel Earbuds", "Desk Keyboard", "Desk Mouse"], "Bluetooth: accessories by name (\(tag))")
        let otherNames: [String] = page.bluetoothDevices.map { $0.name }
        check(otherNames == ["Trackpad", "Kitchen Speaker"], "Bluetooth: then the other connected devices, none twice (\(tag))")
        check(page.bluetoothDevices.first?.tag == L10n.bluetoothKind(.pointer), "Bluetooth rows say their kind (\(tag))")
        check(page.showsBluetoothSwitch && page.bluetoothSwitchOn && page.bluetoothNote == nil, "Bluetooth switch on (\(tag))")
        let depths: [Int] = page.usb.map { $0.depth }
        check(depths == [0, 1, 1], "USB: the devices behind the hub are indented (\(tag))")
        check(page.usb.first?.name == "USB3 Hub", "USB: the hub first (\(tag))")
        check(page.usb.first?.tag == "Generic", "USB: the vendor after the product (\(tag))")
        let drive = page.usb.count > 1 ? DSMetaLine.spoken(page.usb[1].values) : ""
        check(drive.contains("10 Gb/s") && drive.contains("896 / 900 mA") && drive.contains(L10n.busCurrentKey),
              "USB: link speed and bus current (\(tag)): \(drive)")
        let displayNames: [String] = page.displays.map { $0.name }
        let builtInName: String = PreviewFixtures.displays[0].name ?? ""
        check(displayNames == [builtInName, "27-inch Display"], "displays: built-in first (\(tag))")
        check(page.displays.first?.tag == L10n.mainDisplayTag, "displays: the main one tagged (\(tag))")
        check(page.displays.last?.tag == nil, "displays: the other one not (\(tag))")
        let screen = page.displays.first.map { DSMetaLine.spoken($0.values) } ?? ""
        check(screen.contains("1470×956 pt") && screen.contains("2940×1912 px") && screen.contains("60 Hz"),
              "displays: points, pixels and refresh (\(tag)): \(screen)")
        let speakers = page.audio.first.map { DSMetaLine.spoken($0.values) } ?? ""
        check(page.audio.count == 4, "audio: four devices (\(tag))")
        check(speakers.contains(L10n.audioDefaultKey) && speakers.contains("48 kHz"),
              "audio: the default output first, marked, with its rate (\(tag)): \(speakers)")
        check(page.audio.first?.tag == L10n.audioTransport(.builtIn), "audio: the transport after the name (\(tag))")
        let strong: Bool = page.audio.first?.values.first?.values.first?.strong ?? false
        check(strong, "audio: the default is the strong reading (\(tag))")
        let inUse = page.audio.filter { row in row.values.contains { $0.symbol == "mic.fill" && $0.values.first?.text == L10n.audioInUse } }
        check(inUse.map { $0.id } == ["audio-4"] && page.audio.allSatisfy { !$0.copyText.contains(L10n.audioPlaying) },
              "audio: the running headset is in use, the idle devices are not marked (\(tag))")
        let gauges: [DSGaugeReading] = page.controllers.first?.gauges ?? []
        check(gauges == [DSGaugeReading(key: nil, percent: 72)], "controllers: battery gauge (\(tag))")
        check(page.controllers.first?.values.first?.symbol == "bolt.fill", "controllers: charging bolt (\(tag))")
        check(page.controllers.first?.tag == "DualSense", "controllers: category (\(tag))")
        check(page.peripheralRowCount == 15, "fifteen rows besides the iPhone and iPad (\(tag))")

        // Layout: every fixture row fits one line of the column; the Bluetooth header with
        // its switch fits; the iPhone detail line fits beside its state.
        let rows = page.accessories + page.bluetoothDevices + page.usb + page.displays + page.audio + page.controllers
        let wrapped = rows.filter { $0.wraps }.map { $0.name }
        check(wrapped.isEmpty, "every fixture row fits on one line (\(tag)): \(wrapped)")
        let header = DSTextRole.sectionLabel.style.width(of: L10n.bluetoothSection) + 3 * 8
            + DevicesPageModel.metaWidth([.reading(nil, L10n.deviceCount(page.accessories.count + page.bluetoothDevices.count))])
            + DSCheckToggle.width(label: L10n.showAllBluetooth)
        check(header <= DSGrid.column, "the Bluetooth header and its switch fit (\(tag): \(header) of \(DSGrid.column) pt)")
        for label in [L10n.phoneSection, L10n.usbDevicesSection, L10n.displaysSection, L10n.audioSection, L10n.controllersSection] {
            let width = DSTextRole.sectionLabel.style.width(of: label) + 2 * 8
                + DevicesPageModel.metaWidth([.reading(nil, L10n.deviceCount(10))])
            check(width <= DSGrid.column, "section header \(label) fits (\(tag))")
        }
        if let phone = page.devices.first {
            let left = DSTextRole.meta.style.width(of: phone.detail ?? "")
            let words = DSTextRole.legendLabel.style.width(of: (phone.state ?? "") + " · ")
            let right = words + DSTextRole.meta.style.width(of: phone.watts ?? "") + 9 + 4
            check(left + 8 + right <= DSGrid.column, "the iPhone's detail line fits beside its state (\(tag): \(left) + \(right))")
            check(phone.title == "Work iPhone", "the iPhone's own name is its title (\(tag))")
            check(phone.transport == "USB", "the iPhone's transport badge (\(tag))")
            check(phone.detail == "iPhone 15 Pro · iOS 18.1", "the model is its detail (\(tag)): \(phone.detail ?? "")")
        }
        let long = DevicesPageModel.laidOut(DevicesPage.Row(
            id: "long", name: String(repeating: "Long name ", count: 4), tag: L10n.audioTransport(.builtIn),
            values: [.reading(nil, "1512×982 pt"), .reading(nil, "3024×1964 px"), .reading(nil, "120 Hz")], copyText: ""))
        check(long.wraps && DevicesPageModel.nameWidth(long) <= DSGrid.column,
              "a name too long for its readings puts them on their own line, and then fits (\(tag))")

        // Hidden names: kinds instead, in rows, tags, titles and everything copied.
        let hidden = DevicesPageModel.make(snapshot: PreviewFixtures.devices, showsProgress: false, accessories: accessories,
                                           peripherals: peripherals, hidesNames: true, showsAllBluetooth: true)
        let hiddenRows = hidden.accessories + hidden.bluetoothDevices + hidden.usb + hidden.displays + hidden.audio + hidden.controllers
        let names = ["Travel", "Desk", "Trackpad", "Kitchen", "USB3 Hub", "Generic", "Portable SSD", "Wired Keyboard", "Retina",
                     "视网膜", "27-inch", "MacBook", "Wireless Controller", "Work iPhone", "Studio iPad"]
        let leaks = hiddenRows.flatMap { row in
            names.filter { row.name.contains($0) || (row.tag ?? "").contains($0) || row.copyText.contains($0) }
        }
        check(leaks.isEmpty, "hidden names leave no name in any row or copy (\(tag)): \(leaks)")
        let titles: [String] = hidden.devices.map { $0.title }
        let modelTitles: [String] = ["iPhone 15 Pro", "iPad Air (5th generation)"]
        check(titles == modelTitles, "hidden names: the iPhone and iPad by model or kind (\(tag)): \(titles)")
        check(hidden.peripheralRowCount == page.peripheralRowCount, "hiding names hides no row (\(tag))")
        let hiddenDisplays: [String] = hidden.displays.map { $0.name }
        check(hiddenDisplays == [L10n.builtInDisplay, L10n.externalDisplay], "hidden names: displays by kind (\(tag))")
        let hiddenUSB: [String] = hidden.usb.map { $0.name }
        let usbKinds: [String] = [L10n.usbKind(.hub), L10n.usbKind(.storage), L10n.usbKind(.keyboard)]
        check(hiddenUSB == usbKinds, "hidden names: USB devices by kind (\(tag))")
        check(hidden.usb.allSatisfy { $0.tag == nil }, "hidden names: no vendor (\(tag))")
        let hiddenAudio: [String] = hidden.audio.map { $0.name }
        let audioKinds: [String] = [L10n.audioOutputKind, L10n.audioInputKind, L10n.audioOutputKind, L10n.audioDeviceKind]
        check(hiddenAudio == audioKinds, "hidden names: audio devices by direction (\(tag))")
        check(hidden.controllers.first?.name == L10n.gameControllerKind, "hidden names: a game controller (\(tag))")
        let hiddenBluetooth: [String] = hidden.bluetoothDevices.map { $0.name }
        let bluetoothKinds: [String] = [L10n.bluetoothKind(.pointer), L10n.bluetoothKind(.speaker)]
        check(hiddenBluetooth == bluetoothKinds, "hidden names: Bluetooth devices by kind (\(tag))")
        // Two external displays are numbered when their names are hidden.
        let screens: [DisplayInfo] = PreviewFixtures.displays + [PreviewFixtures.displays[1]]
        let numbered: [String] = DevicesPageModel.displayRows(screens, hidesNames: true).map { $0.name }
        let second: String = L10n.externalDisplay + " 2"
        check(numbered.last == second && numbered.count == 3, "hidden names: two external displays are told apart (\(tag))")
    }
}

// MARK: - Empty states

@MainActor
private func runPeripheralEmptyStateChecks(_ check: (Bool, String) -> Void) {
    let none = DeviceSnapshot(status: .noDevice, message: "")
    let empty = PeripheralReadings(snapshot: PeripheralSnapshot(usb: [], displays: [], audio: [], controllers: []), bluetooth: .off)
    for language in AppLanguage.allCases {
        L10n.language = language
        let tag = language.rawValue
        // Nothing anywhere: one statement says what would appear, with the iPhone steps.
        let nothing = DevicesPageModel.make(snapshot: none, showsProgress: false, accessories: [], peripherals: empty)
        check(nothing.emptyState?.title == L10n.noDevicesFound, "nothing found: the empty state (\(tag))")
        check(nothing.emptyState?.detail == L10n.noDevicesFoundDetail, "nothing found: what would appear (\(tag))")
        check(nothing.emptyState?.steps == DevicesPageModel.connectSteps, "nothing found: the iPhone steps (\(tag))")
        check(nothing.phoneSection == .hidden, "nothing found: no iPhone section besides it (\(tag))")
        let emptySections: [DevicesPage.Section] = [.empty, .bluetooth]
        check(nothing.visibleSections == emptySections, "nothing found: and the Bluetooth switch (\(tag))")
        check(nothing.bluetoothNote == L10n.bluetoothOffHint, "nothing found: the switch explained (\(tag))")
        // Other devices: an iPhone section with nothing to say is left out.
        let others = DevicesPageModel.make(snapshot: none, showsProgress: false, accessories: nil,
                                           peripherals: PreviewFixtures.peripherals)
        check(others.phoneSection == .hidden && others.emptyState == nil, "no iPhone, other devices: no iPhone section (\(tag))")
        check(others.visibleSections.first == .bluetooth, "no iPhone, other devices: Bluetooth first (\(tag))")
        // Something to say stays, first.
        for status in [DeviceReadStatus.requiresUnlockAndTrust, .timedOut, .unavailable] {
            let page = DevicesPageModel.make(snapshot: DeviceSnapshot(status: status, message: ""), showsProgress: false,
                                             accessories: nil, peripherals: PreviewFixtures.peripherals)
            check(page.phoneSection == .status && page.visibleSections.first == .phone, "\(status.rawValue) is shown (\(tag))")
        }
        let warned = DevicesPageModel.make(snapshot: DeviceSnapshot(status: .noDevice, message: "", issue: .subscriptionFailed),
                                           showsProgress: false, accessories: nil, peripherals: PreviewFixtures.peripherals)
        check(warned.phoneSection == .status, "no device with an issue is shown (\(tag))")
        // Before the first reads.
        let reading = DevicesPageModel.make(snapshot: nil, showsProgress: true, accessories: nil, peripherals: nil)
        check(reading.phoneSection == .reading, "before the iPhone read: reading (\(tag))")
        let firstRead = DevicesPageModel.make(snapshot: nil, showsProgress: true, accessories: AccessoryReading.make(PreviewFixtures.accessories),
                                              peripherals: PreviewFixtures.peripherals, showsAllBluetooth: true, waitsForFirstRead: true)
        check(firstRead.visibleSections == [DevicesPage.Section.phone] && firstRead.phoneSection == .reading,
              "the tab's first read is one statement: no section comes before it is back (\(tag))")
        let notRead = DevicesPageModel.make(snapshot: nil, showsProgress: false, accessories: nil, peripherals: nil)
        check(notRead.phoneSection == .notRead, "before the iPhone read: not read (\(tag))")
        let early = DevicesPageModel.make(snapshot: nil, showsProgress: false, accessories: nil, peripherals: PreviewFixtures.peripherals)
        check(early.phoneSection == .hidden, "before the iPhone read: other devices (\(tag))")
        // Without the peripheral readers, the iPhone status shows as it always did.
        let alone = DevicesPageModel.make(snapshot: none, showsProgress: false, accessories: nil)
        check(alone.phoneSection == .status && alone.emptyState == nil, "without peripherals the iPhone status stays (\(tag))")
        check(alone.visibleSections == [DevicesPage.Section.phone], "without peripherals, only the iPhone section (\(tag))")
        // The Bluetooth switch's notes.
        func note(_ state: BluetoothListState, on: Bool, accessories: Bool = false) -> String? {
            DevicesPageModel.bluetoothNote(state, switchOn: on, hasAccessories: accessories)
        }
        let notes: [String?] = [note(.off, on: false), note(.off, on: false, accessories: true), note(.requesting, on: true),
                                note(.denied, on: true), note(.notAsked, on: true), note(.unavailable, on: true),
                                note(.listed([]), on: true), note(.listed([]), on: true, accessories: true),
                                note(.listed(PreviewFixtures.bluetoothDevices), on: true)]
        let expectedNotes: [String?] = [L10n.bluetoothOffHint, nil, L10n.bluetoothRequesting, L10n.bluetoothDenied,
                                        L10n.bluetoothNotAsked, L10n.bluetoothUnavailable, L10n.bluetoothNoneConnected, nil, nil]
        check(notes == expectedNotes, "Bluetooth notes (\(tag))")
        let deniedRows = DevicesPageModel.bluetoothRows(.denied, accessories: [], hidesNames: false)
        let listedRows = DevicesPageModel.bluetoothRows(.listed(PreviewFixtures.bluetoothDevices), accessories: [], hidesNames: false)
        check(deniedRows.isEmpty && listedRows.count == 4, "Bluetooth rows only when listed (\(tag))")
        check(DevicesPageModel.status(none)?.detail == L10n.noDeviceDetail && L10n.noDeviceDetail.contains("Wi-Fi"),
              "the iPhone status mentions Wi-Fi now (\(tag))")
    }
}

// MARK: - Formats and tab value

@MainActor
private func runPeripheralFormatChecks(_ check: (Bool, String) -> Void) {
    let bits: [Int64] = [1_500_000, 12_000_000, 480_000_000, 5_000_000_000, 10_000_000_000, 20_000_000_000, 40_000_000_000, 0]
    let speeds: [String?] = bits.map { PeripheralFormat.linkSpeed($0) }
    let expectedSpeeds: [String?] = ["1.5 Mb/s", "12 Mb/s", "480 Mb/s", "5 Gb/s", "10 Gb/s", "20 Gb/s", "40 Gb/s", nil]
    check(speeds == expectedSpeeds, "link speeds: \(speeds)")
    let hertz: [Double] = [48_000, 44_100, 22_050, 96_000, .nan]
    let rates: [String?] = hertz.map { PeripheralFormat.sampleRate($0) }
    let expectedRates: [String?] = ["48 kHz", "44.1 kHz", "22.05 kHz", "96 kHz", nil]
    check(rates == expectedRates, "sample rates: \(rates)")
    let frames: [Double] = [120, 59.94, 60, 0]
    let refreshes: [String?] = frames.map { PeripheralFormat.refresh($0) }
    let expectedRefreshes: [String?] = ["120 Hz", "59.94 Hz", "60 Hz", nil]
    check(refreshes == expectedRefreshes, "refresh rates: \(refreshes)")
    check(PeripheralFormat.size(1512, 982, unit: "pt") == "1512×982 pt", "sizes")
    L10n.language = .english
    let both: DSMetaItem? = PeripheralFormat.busCurrent(drawn: 100, available: 900)
    check(both == DSMetaItem.reading("bus", "100 / 900 mA"), "bus current: drawn of available")
    let drawn: DSMetaItem? = PeripheralFormat.busCurrent(drawn: 100, available: nil)
    check(drawn == DSMetaItem.reading("bus", "100 mA"), "bus current: drawn only")
    let limit: DSMetaItem? = PeripheralFormat.busCurrent(drawn: nil, available: 900)
    check(limit == DSMetaItem.reading("max", "900 mA"), "bus current: the port's limit only")
    check(PeripheralFormat.busCurrent(drawn: nil, available: nil) == nil, "bus current: nothing")

    // The tab strip counts the connected external devices, each once.
    let devices = PreviewFixtures.devices
    check(PanelChromeModel.tabValues(system: nil, carried: .none, battery: nil, devices: devices, peripheralCount: 9).deviceCount == 11,
          "tab value: iPhone and iPad plus the other external devices")
    check(PanelChromeModel.tabValues(system: nil, carried: .none, battery: nil, devices: nil, peripheralCount: 3).deviceCount == 3,
          "tab value: peripherals alone")
    check(PanelChromeModel.tabValues(system: nil, carried: .none, battery: nil, devices: DeviceSnapshot(status: .timedOut, message: ""),
                                     peripheralCount: 4).deviceCount == 4, "tab value: a failed iPhone read adds nothing")
    check(PanelChromeModel.tabValues(system: nil, carried: .none, battery: nil, devices: devices, peripheralCount: 5,
                                     devicesLive: false).deviceCount == nil, "tab value: nothing from an earlier panel session")
    check(PanelChromeModel.tabValues(system: nil, carried: .none, battery: nil, devices: nil).deviceCount == nil,
          "tab value: nothing read, nothing shown")
    let fixtureCount = DevicesPageModel.peripheralRowCount(accessories: AccessoryReading.make(PreviewFixtures.accessories),
                                                           peripherals: PreviewFixtures.peripherals)
    // 3 accessories, 2 more Bluetooth devices, the drive and the keyboard (not the hub), the
    // external display and the controller; no audio endpoint and not the built-in display.
    check(fixtureCount == 9, "the devices the tab strip counts: the fixture's 9, not its 15 rows")
    check(DevicesPageModel.peripheralRowCount(accessories: nil, peripherals: nil) == nil, "nothing read: no count")
    check(DevicesPageModel.peripheralRowCount(accessories: [], peripherals: nil) == 0, "read, none found: zero")
    // Nothing plugged in: the built-in display, speakers, microphone and a Continuity
    // microphone are no device to count, and the tab shows no number.
    let builtIn = PeripheralSnapshot(usb: [], displays: [PreviewFixtures.displays[0]], audio: [
        AudioDeviceInfo(id: "audio-1", name: "Speakers", transport: .builtIn, outputChannels: 2),
        AudioDeviceInfo(id: "audio-2", name: "Microphone", transport: .builtIn, inputChannels: 1),
        AudioDeviceInfo(id: "audio-3", name: "Phone Microphone", transport: .continuity, inputChannels: 1)], controllers: [])
    let quiet = DevicesPageModel.peripheralRowCount(accessories: [], peripherals: PeripheralReadings(snapshot: builtIn))
    check(quiet == 0, "built-in and Continuity devices are not counted")
    check(PanelChromeModel.tabValues(system: nil, carried: .none, battery: nil,
                                     devices: DeviceSnapshot(status: .noDevice, message: ""), peripheralCount: quiet).deviceCount == nil,
          "tab value: nothing connected, no number")
    // One device in two lists is one device: earbuds with their audio, a display with its USB
    // parts and its audio, a keyboard on a cable with its battery, an iPhone on USB.
    let earbuds = AccessoryReading(id: "headphones-1", kind: "headphones",
                                   parts: [AccessoryReading.Part(key: "L", percent: 80)], name: "Travel Earbuds")
    let twice = PeripheralSnapshot(
        usb: [USBDeviceInfo(id: "usb-1", name: "27-inch Display Audio", kind: .audio),
              USBDeviceInfo(id: "usb-2", name: "Travel Earbuds", kind: .audio),
              USBDeviceInfo(id: "usb-3", name: "iPhone", vendor: "Apple Inc.", kind: .other),
              USBDeviceInfo(id: "usb-4", kind: .storage)],
        displays: PreviewFixtures.displays,
        audio: [AudioDeviceInfo(id: "audio-1", name: "Travel Earbuds", transport: .bluetooth, outputChannels: 2),
                AudioDeviceInfo(id: "audio-2", name: "27-inch Display", transport: .displayPort, outputChannels: 2)],
        controllers: [])
    check(DevicesPageModel.peripheralRowCount(accessories: [earbuds], peripherals: PeripheralReadings(snapshot: twice)) == 3,
          "earbuds, the external display and an unnamed drive: three, each once")
}

// MARK: - Settings and the ⋯ menu

@MainActor
private func runPeripheralSettingsChecks(_ check: (Bool, String) -> Void) {
    let suite = "local-monitor-ui-tests-\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else {
        check(false, "test defaults suite available")
        return
    }
    let settings = DeviceViewSettings(defaults: defaults)
    check(!settings.hidesNames && !settings.showsAllBluetooth, "device choices are off by default")
    settings.setHidesNames(true)
    settings.setShowsAllBluetooth(true)
    check(defaults.bool(forKey: DeviceViewSettings.hidesNamesKey) && defaults.bool(forKey: DeviceViewSettings.showsAllBluetoothKey),
          "device choices are stored")
    let again = DeviceViewSettings(defaults: defaults)
    check(again.hidesNames && again.showsAllBluetooth, "device choices are read back")
    let preview = DeviceViewSettings(defaults: defaults, persists: false)
    preview.setHidesNames(false)
    check(!preview.hidesNames && defaults.bool(forKey: DeviceViewSettings.hidesNamesKey), "a preview's choice is never written")

    let previous = DeviceViewSettings.forMenu
    let menuSettings = DeviceViewSettings(defaults: defaults, persists: false)
    menuSettings.setHidesNames(false)
    DeviceViewSettings.forMenu = menuSettings
    let menuBar = MenuBarSettings(defaults: defaults, hasBattery: false)
    let login = LaunchAtLogin(bundleIdentifier: nil)
    L10n.language = .english
    let item = MoreMenu.shared.makeMenu(launchAtLogin: login, menuBar: menuBar).items.first { $0.title == L10n.hideDeviceNames }
    check(item != nil && item?.state == .off, "the ⋯ menu offers Hide Device Names, unchecked")
    menuSettings.setHidesNames(true)
    let checked = MoreMenu.shared.makeMenu(launchAtLogin: login, menuBar: menuBar).items.first { $0.title == L10n.hideDeviceNames }
    check(checked?.state == .on, "Hide Device Names is checked while names are hidden")
    DeviceViewSettings.forMenu = nil
    check(!MoreMenu.shared.makeMenu(launchAtLogin: login, menuBar: menuBar).items.contains { $0.title == L10n.hideDeviceNames },
          "no item without the app's settings")
    DeviceViewSettings.forMenu = previous
    defaults.removePersistentDomain(forName: suite)
}

// MARK: - Sampler

/// Fake readers and watchers that count what is asked of them.
@MainActor
private final class FakePeripheralWorld {
    let backgroundReads = Locked(0)
    var foregroundReads = 0
    var watches = 0
    var stops = 0
    var access: BluetoothAuthorization = .notDetermined
    var answer: BluetoothAuthorization = .allowed
    var requests = 0
    var bluetoothReads = 0
    private var onChange: (@MainActor () -> Void)?
    private var pending: (@MainActor (BluetoothAuthorization) -> Void)?

    func sources() -> PeripheralSources {
        let counter = backgroundReads
        return PeripheralSources(
            background: {
                counter.update { $0 += 1 }
                return (PreviewFixtures.usbDevices, PreviewFixtures.audioDevices)
            },
            foreground: { [unowned self] in
                self.foregroundReads += 1
                return (PreviewFixtures.displays, PreviewFixtures.controllers)
            },
            bluetoothAccess: { [unowned self] in self.access },
            requestBluetooth: { [unowned self] completion in
                self.requests += 1
                self.pending = completion
            },
            bluetooth: { [unowned self] in
                self.bluetoothReads += 1
                return PreviewFixtures.bluetoothDevices
            },
            watch: { [unowned self] onChange in
                self.watches += 1
                self.onChange = onChange
                return PeripheralWatchToken { [unowned self] in
                    self.stops += 1
                    self.onChange = nil
                }
            })
    }

    /// A watcher reports a change.
    func fire() { onChange?() }

    /// The user answers macOS's prompt.
    func answerPrompt() {
        access = answer
        let completion = pending
        pending = nil
        completion?(answer)
    }
}

@MainActor
private func runPeripheralSamplerChecks(_ check: (Bool, String) -> Void) {
    let suite = "local-monitor-ui-tests-\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else {
        check(false, "test defaults suite available")
        return
    }
    let world = FakePeripheralWorld()
    let store = PeripheralStore()
    let settings = DeviceViewSettings(defaults: defaults, persists: false)
    let sampler = PeripheralSampler(store: store, settings: settings, sources: world.sources())
    var published = 0
    sampler.onPublish = { published += 1 }

    sampler.read()
    sampler.eventArrived()
    check(!sampler.isWatching && sampler.readCount == 0 && world.watches == 0 && world.backgroundReads.get() == 0,
          "inactive: no watcher, no read")
    sampler.setActive(true)
    check(sampler.isWatching && world.watches == 1 && sampler.readCount == 1, "active: one watcher and one read")
    check(pumpMainRunLoop { store.readings.snapshot != nil }, "the first read is published")
    let read: PeripheralSnapshot? = store.readings.snapshot
    let counts: [Int] = [read?.usb?.count ?? -1, read?.displays?.count ?? -1, read?.audio?.count ?? -1,
                         read?.controllers?.count ?? -1, published]
    check(counts == [3, 2, 4, 1, 1], "every reader's result is in it: \(counts)")
    check(store.readings.bluetooth == .off && world.bluetoothReads == 0 && world.requests == 0,
          "with the switch off, Bluetooth is neither read nor asked for")
    sampler.setActive(true)
    check(world.watches == 1 && sampler.readCount == 1, "activating twice changes nothing")

    // A burst of events is one read, no sooner than a second after the previous read.
    world.fire()
    world.fire()
    world.fire()
    check(sampler.isChangePending && sampler.eventCount == 3 && sampler.readCount == 1, "events wait for the coalescing delay")
    check(pumpMainRunLoop(timeout: 3) { sampler.readCount == 2 && !sampler.isChangePending }, "a burst of events is one read")
    check(pumpMainRunLoop { world.backgroundReads.get() == 2 && published == 2 }, "and is published")

    // The switch: asked for once, when turned on; listed once allowed.
    sampler.setShowsAllBluetooth(true)
    check(world.requests == 1 && store.readings.bluetooth == .requesting && settings.showsAllBluetooth,
          "turning the switch on asks macOS once")
    sampler.setShowsAllBluetooth(true)
    check(world.requests == 1, "turning it on again while macOS asks does not ask twice")
    world.answerPrompt()
    check(store.readings.bluetooth == .listed(PreviewFixtures.bluetoothDevices) && world.bluetoothReads == 1,
          "allowed: the connected devices are listed")
    sampler.read()
    check(pumpMainRunLoop { world.backgroundReads.get() == 3 } && pumpMainRunLoop { world.bluetoothReads == 2 }
            && world.requests == 1, "later reads list again and never ask")
    let requestsSoFar = world.requests
    sampler.setShowsAllBluetooth(false)
    check(store.readings.bluetooth == .off && !settings.showsAllBluetooth, "switched off: nothing listed")
    world.access = .denied
    sampler.setShowsAllBluetooth(true)
    check(store.readings.bluetooth == .denied && world.requests == requestsSoFar, "denied: a note, and no new prompt")
    world.access = .notDetermined
    sampler.read()
    check(pumpMainRunLoop { store.readings.bluetooth == .notAsked } && world.requests == requestsSoFar,
          "a read never asks, even when the answer was reset")

    // Inactive again: the watcher goes, and nothing is read any more.
    sampler.setActive(false)
    check(!sampler.isWatching && world.stops == 1 && !sampler.isChangePending, "deactivating stops the watcher")
    pumpMainRunLoop(timeout: 0.3) { false }
    let reads = sampler.readCount
    let background = world.backgroundReads.get()
    let foreground = world.foregroundReads
    world.fire()
    sampler.eventArrived()
    sampler.read()
    pumpMainRunLoop(timeout: 1.5) { false }
    check(sampler.readCount == reads && world.backgroundReads.get() == background && world.foregroundReads == foreground,
          "nothing is read while inactive")
    defaults.removePersistentDomain(forName: suite)
}

// MARK: - Model

@MainActor
private func runPeripheralModelChecks(_ check: (Bool, String) -> Void) {
    let world = FakePeripheralWorld()
    let extras = ExtraSources(host: { PreviewFixtures.host }, wifi: { PreviewFixtures.wifi },
                              temperatures: { PreviewFixtures.temperatures },
                              accessories: { AccessoryBatterySnapshot(isAvailable: true) })
    let monitor = MonitorModel(systemRead: { makeSystemSnapshot(at: 1, usage: 1) }, processRead: { emptyProcesses() },
                               extraSources: extras, usesDeviceMonitor: false)
    monitor.usePeripheralSources(world.sources())
    check(!monitor.isWatchingPeripherals && world.watches == 0, "no peripheral work before the panel opens")
    monitor.updateVisibility(true)
    monitor.select(.power)
    check(!monitor.isWatchingPeripherals && world.watches == 0 && monitor.peripheralReadCount == 0,
          "no peripheral work off the Devices tab")
    monitor.select(.devices)
    check(monitor.isWatchingPeripherals && monitor.isMonitoringDevices && world.watches == 1, "the Devices tab watches")
    check(pumpMainRunLoop { monitor.peripheralStore.readings.snapshot != nil }, "and reads")
    check(pumpMainRunLoop { monitor.tabValues.values.deviceCount == 4 },
          "the tab value counts the peripherals: \(String(describing: monitor.tabValues.values.deviceCount))")
    monitor.refreshVisiblePage()
    check(monitor.peripheralReadCount == 2, "⌘R reads the peripherals too")
    pumpMainRunLoop(timeout: 0.3) { false }
    monitor.updateVisibility(true, sleeping: true)
    check(!monitor.isWatchingPeripherals && world.stops == 1, "a locked screen releases the watchers")
    monitor.updateVisibility(true)
    check(monitor.isWatchingPeripherals && world.watches == 2, "waking watches again")
    monitor.select(.system)
    check(!monitor.isWatchingPeripherals && !monitor.isMonitoringDevices && world.stops == 2, "leaving the tab stops watching")
    let reads = monitor.peripheralReadCount
    world.fire()
    monitor.stop()
    pumpMainRunLoop(timeout: 1.5) { false }
    check(monitor.peripheralReadCount == reads && !monitor.isWatchingPeripherals, "nothing is read once the panel is closed")

    // A preview shows the fixture and counts it in the tab strip, reading nothing.
    let preview = MonitorModel(initialDevices: PreviewFixtures.devices, extras: PreviewFixtures.extras,
                               usesDeviceMonitor: false, previewSampling: true)
    preview.seedPeripherals(PreviewFixtures.peripherals)
    check(preview.tabValues.values.deviceCount == 11 && !preview.isWatchingPeripherals && preview.peripheralReadCount == 0,
          "a preview counts the fixture's 11 devices without reading: \(String(describing: preview.tabValues.values.deviceCount))")
}
