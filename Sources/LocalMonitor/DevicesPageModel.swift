import Foundation
import CoreGraphics
import DeviceCore

/// What the Devices tab shows, in its sections: iPhone & iPad · Bluetooth · USB · Displays ·
/// Audio · Controllers. A section without anything to show is absent; when nothing at all is
/// found, one statement says what would appear here.
struct DevicesPage: Equatable {
    struct Status: Equatable {
        var title: String
        var tone: DSTone
        var detail: String?
        var steps: [String]
    }

    struct Device: Equatable, Identifiable {
        let id: String
        var title: String
        var detail: String?
        var percent: Int?
        var tone: DSTone
        /// "Charging", "Not charging · external power", in words (SF Pro).
        var state: String?
        /// "6.0 W" while charging, a number set in SF Mono after the words.
        var watts: String?
        var isCharging: Bool
        var tiles: [DSTile]
        /// "last read 14:32:08" on a card that could not be refreshed; the card is dimmed.
        var staleNote: String?
        /// "USB" or "Wi-Fi", drawn as a small badge after the title.
        var transport: String? = nil
    }

    /// One line of a section: a name (ink1) with an optional tag after it (ink3: a vendor, a
    /// transport, a kind), readings on the right (a meta line, battery gauges). When the two
    /// do not fit on one line of the column, the readings go on a line of their own.
    struct Row: Equatable, Identifiable {
        let id: String
        var name: String
        var tag: String? = nil
        var values: [DSMetaItem] = []
        var gauges: [DSGaugeReading] = []
        /// 1 for a device behind a listed hub, 2 behind two, and so on.
        var depth: Int = 0
        var wraps = false
        /// What a click copies: the shown name (a kind when names are hidden) and readings.
        var copyText: String
    }

    /// A Bluetooth accessory with a battery is a row with gauges.
    typealias Accessory = Row

    enum Section: Hashable {
        case empty, phone, bluetooth, usb, displays, audio, controllers
    }

    /// What the iPhone & iPad section shows.
    enum PhoneSection: Equatable {
        /// Nothing to say (no device, no problem) while other sections have content.
        case hidden
        case reading
        case notRead
        case status
        case devices
    }

    /// Nothing read yet: "Reading…" while the first read runs.
    var isReading: Bool
    var meta: [DSMetaItem]
    var status: Status?
    var devices: [Device]
    var issue: String?
    /// Bluetooth accessories with their batteries.
    var accessories: [Row]
    var phoneSection: PhoneSection = .notRead
    /// Set instead of every section when nothing at all was found.
    var emptyState: Status? = nil
    /// Connected Bluetooth devices without a battery reading (behind the switch).
    var bluetoothDevices: [Row] = []
    /// Whether the "Show all Bluetooth devices" switch is offered, and its state.
    var showsBluetoothSwitch = false
    var bluetoothSwitchOn = false
    /// What the switch's state means right now ("Waiting for Bluetooth access…").
    var bluetoothNote: String? = nil
    var usb: [Row] = []
    var displays: [Row] = []
    var audio: [Row] = []
    var controllers: [Row] = []

    static let empty = DevicesPage(isReading: false, meta: [], devices: [], accessories: [])

    /// Rows outside the iPhone section.
    var peripheralRowCount: Int {
        accessories.count + bluetoothDevices.count + usb.count + displays.count + audio.count + controllers.count
    }

    var bluetoothVisible: Bool {
        showsBluetoothSwitch || !accessories.isEmpty || !bluetoothDevices.isEmpty
    }

    /// The sections to draw, in order.
    var visibleSections: [Section] {
        var sections: [Section] = []
        if emptyState != nil { sections.append(.empty) }
        if phoneSection != .hidden && emptyState == nil { sections.append(.phone) }
        if bluetoothVisible { sections.append(.bluetooth) }
        if !usb.isEmpty { sections.append(.usb) }
        if !displays.isEmpty { sections.append(.displays) }
        if !audio.isEmpty { sections.append(.audio) }
        if !controllers.isEmpty { sections.append(.controllers) }
        return sections
    }
}

/// Measures of the rows, shared by the model (does it fit?) and the view.
enum DevicesLayout {
    static let rowHeight: CGFloat = 22
    /// Indentation per hub level.
    static let indent: CGFloat = 12
    /// The least space between a name and its readings.
    static let nameGap: CGFloat = 8
    /// Space between a meta line and gauges.
    static let valuesGap: CGFloat = 8
    /// What goes between a name and its tag.
    static let tagSeparator = "  "
}

enum DevicesPageModel {
    /// The page for the given readings. `peripherals` nil: the peripheral readers are not part
    /// of this model (the Bluetooth switch is not offered and nothing is listed besides
    /// accessories). `hidesNames` replaces every name with its kind, in what is shown and in
    /// what is copied. `waitsForFirstRead` (the tab): during the first iPhone read the page is
    /// one statement, and the whole page comes at once when it is back, instead of sections
    /// appearing and the iPhone section going as the readers answer.
    static func make(snapshot: DeviceSnapshot?, showsProgress: Bool, accessories: [AccessoryReading]?,
                     peripherals: PeripheralReadings? = nil, hidesNames: Bool = false,
                     showsAllBluetooth: Bool = false, waitsForFirstRead: Bool = false) -> DevicesPage {
        var page = DevicesPage.empty
        if snapshot == nil && showsProgress && waitsForFirstRead {
            page.isReading = true
            page.phoneSection = .reading
            return page
        }
        let accessoryReadings = accessories ?? []
        page.accessories = accessoryReadings.compactMap { accessory($0, hidesNames: hidesNames) }.map(laidOut)
        if let peripherals {
            page.showsBluetoothSwitch = true
            page.bluetoothSwitchOn = showsAllBluetooth
            page.bluetoothDevices = bluetoothRows(peripherals.bluetooth, accessories: accessoryReadings,
                                                  hidesNames: hidesNames).map(laidOut)
            page.bluetoothNote = bluetoothNote(peripherals.bluetooth, switchOn: showsAllBluetooth,
                                               hasAccessories: !page.accessories.isEmpty)
            let snapshot = peripherals.snapshot
            page.usb = usbRows(snapshot?.usb ?? [], hidesNames: hidesNames).map(laidOut)
            page.displays = displayRows(snapshot?.displays ?? [], hidesNames: hidesNames).map(laidOut)
            page.audio = audioRows(snapshot?.audio ?? [], hidesNames: hidesNames).map(laidOut)
            page.controllers = controllerRows(snapshot?.controllers ?? [], hidesNames: hidesNames).map(laidOut)
        }
        let hasRows = page.peripheralRowCount > 0
        let peripheralsRead = peripherals?.snapshot != nil
        guard let snapshot else {
            page.isReading = showsProgress
            if showsProgress {
                page.phoneSection = .reading
            } else {
                page.phoneSection = hasRows ? .hidden : .notRead
            }
            return page
        }
        page.status = status(snapshot)
        page.devices = page.status == nil ? snapshot.devices.map { device($0, hidesNames: hidesNames) } : []
        page.issue = page.status == nil ? snapshot.issue.map { L10n.deviceIssue($0) } : nil
        var meta: [DSMetaItem] = []
        if !page.devices.isEmpty { meta.append(.reading(nil, L10n.connectedCount(page.devices.count))) }
        // While ⌘R reads again: "Reading…" in place of the time of the read before.
        meta.append(.note(showsProgress ? L10n.reading : L10n.updated(MonitorFormat.clock(snapshot.capturedAt))))
        page.meta = meta
        if page.status == nil {
            page.phoneSection = .devices
        } else if isQuiet(snapshot) {
            if hasRows {
                page.phoneSection = .hidden
            } else if peripheralsRead {
                page.phoneSection = .hidden
                page.emptyState = DevicesPage.Status(title: L10n.noDevicesFound, tone: .normal,
                                                     detail: L10n.noDevicesFoundDetail, steps: connectSteps)
            } else {
                page.phoneSection = .status
            }
        } else {
            page.phoneSection = .status
        }
        return page
    }

    /// What the tab strip counts besides iPhones and iPads: the connected external devices, each
    /// once. Bluetooth rows (an accessory's row already stands for its device), USB devices
    /// other than hubs, external displays and game controllers. A controller or USB device named
    /// like a device counted before it (a Bluetooth device, a display and its parts such as
    /// "… Audio", an iPhone or iPad on a cable) is that device again. Audio is never counted:
    /// an endpoint is built in, virtual, Continuity, or the sound of a device counted elsewhere.
    /// Nil when neither accessories nor peripherals were read.
    static func peripheralRowCount(accessories: [AccessoryReading]?, peripherals: PeripheralReadings?) -> Int? {
        guard accessories != nil || peripherals?.snapshot != nil else { return nil }
        let readings = accessories ?? []
        let accessoryCount = readings.compactMap { accessory($0) }.count
        let bluetoothCount = bluetoothRows(peripherals?.bluetooth ?? .off, accessories: readings, hidesNames: false).count
        var bluetoothNames = Set(readings.compactMap { $0.name })
        if case .listed(let devices)? = peripherals?.bluetooth { bluetoothNames.formUnion(devices.compactMap { $0.name }) }
        let snapshot = peripherals?.snapshot
        let displays = (snapshot?.displays ?? []).filter { !$0.isBuiltIn }
        let controllers = (snapshot?.controllers ?? []).filter { !isNamed($0.name, after: bluetoothNames) }
        let counted = bluetoothNames.union(displays.compactMap { $0.name }).union(controllers.compactMap { $0.name })
            .union(["iPhone", "iPad"])
        let usb = (snapshot?.usb ?? []).filter { $0.kind != .hub && !isNamed($0.name, after: counted) }
        return accessoryCount + bluetoothCount + usb.count + displays.count + controllers.count
    }

    /// Whether `name` is one of `names`, alone or followed by more words ("Studio Display Audio").
    private static func isNamed(_ name: String?, after names: Set<String>) -> Bool {
        guard let name else { return false }
        return names.contains { name == $0 || name.hasPrefix($0 + " ") }
    }

    /// No device and nothing wrong: a status that says only that nothing is connected.
    static func isQuiet(_ snapshot: DeviceSnapshot) -> Bool {
        guard snapshot.issue == nil, snapshot.devices.isEmpty else { return false }
        return snapshot.status == .noDevice || snapshot.status == .available
    }

    static var connectSteps: [String] {
        [L10n.stepConnectCable, L10n.stepUnlockAndTrustYourself, L10n.stepClickRefresh]
    }

    static var unlockSteps: [String] {
        [L10n.stepKeepConnectedAndUnlock, L10n.stepConfirmTrust, L10n.stepClickRefresh]
    }

    /// Nil when device blocks are shown instead (available with at least one device). An issue
    /// sentence, when present, replaces the status's default explanation.
    static func status(_ snapshot: DeviceSnapshot) -> DevicesPage.Status? {
        let issueText: String? = snapshot.issue.map { L10n.deviceIssue($0) }
        switch snapshot.status {
        case .available:
            guard snapshot.devices.isEmpty else { return nil }
            return DevicesPage.Status(title: L10n.noDeviceConnected, tone: issueText == nil ? .normal : .warning,
                                      detail: issueText ?? L10n.availableButEmptyDetail, steps: connectSteps)
        case .noDevice:
            return DevicesPage.Status(title: L10n.noDeviceConnected, tone: issueText == nil ? .normal : .warning,
                                      detail: issueText ?? L10n.noDeviceDetail, steps: connectSteps)
        case .requiresUnlockAndTrust:
            return DevicesPage.Status(title: L10n.unlockAndTrustRequired, tone: .warning, detail: issueText, steps: unlockSteps)
        case .unavailable:
            return DevicesPage.Status(title: L10n.interfaceUnavailable, tone: .warning,
                                      detail: issueText ?? L10n.unavailableDetail, steps: [])
        case .timedOut:
            return DevicesPage.Status(title: L10n.readTimedOut, tone: .warning,
                                      detail: issueText ?? L10n.timedOutDetail, steps: [])
        }
    }

    // MARK: iPhone and iPad

    /// Marketing name when the product type is known ("iPhone 15 Pro"), else the kind.
    static func title(_ device: ConnectedDeviceSnapshot) -> (title: String, productType: String?) {
        let productType = device.productType.flatMap { $0.isEmpty ? nil : $0 }
        if let productType, let name = DeviceNames.marketingName(productType: productType) {
            return (name, productType)
        }
        return (L10n.deviceKind(device.kind), productType)
    }

    /// The block of one device. Its title is the device's own name unless names are hidden;
    /// then, and for a device without a name, the marketing name or the kind. The detail line
    /// names the model: the marketing name under a device's own name when it is known, else
    /// the model code; then the OS version.
    static func device(_ device: ConnectedDeviceSnapshot, hidesNames: Bool = false) -> DevicesPage.Device {
        let named = title(device)
        let ownName = hidesNames ? nil : device.name
        let version = device.productVersion.flatMap { $0.isEmpty ? nil : L10n.osVersionValue(kind: device.kind, version: $0) }
        let knownModel = named.productType.flatMap { DeviceNames.marketingName(productType: $0) }
        let model: String? = ownName != nil && knownModel != nil ? knownModel : named.productType
        let detail = [model, version].compactMap { $0 }.joined(separator: " · ")
        let percent = device.batteryPercentage.map { min(100, max(0, $0)) }
        let tone = percent.map { DSTone.charge(percent: Double($0)) } ?? .normal
        var state: [String] = []
        if let charging = device.chargingState { state.append(L10n.chargingState(charging)) }
        // Charging says it is on power; only another state needs the words.
        if device.externalPowerConnected == true, device.chargingState != .charging { state.append(L10n.externalPowerShort) }
        var watts: String?
        if device.chargingState == .charging, let power = device.batteryPowerWatts, power > 0.05,
           let text = DSFormat.watts(power) {
            watts = text + " W"
        }
        // The word matches the tone: "very low" in the critical red, "low" in the warning one.
        if tone == .critical { state.append(DSStrings.veryLow) } else if tone != .normal { state.append(DSStrings.low) }
        // The capacity ratio first: its label, the Mac's own name for it, needs the first tile's
        // 97 pt (the others have 84 pt beside their rule).
        var tiles: [DSTile] = []
        if let full = device.fullChargeCapacityMAh, let design = device.designCapacityMAh, design > 0,
           let ratio = MonitorFormat.oneDecimal(Double(full) / Double(design) * 100) {
            tiles.append(DSTile(label: L10n.capacityRatioTile, value: .number(ratio, unit: "%")))
        }
        if let full = device.fullChargeCapacityMAh {
            tiles.append(DSTile(label: L10n.fullChargeTile, value: .number(MonitorFormat.grouped(full), unit: "mAh")))
        }
        if let cycles = device.cycleCount {
            tiles.append(DSTile(label: L10n.cyclesTile, value: .number(MonitorFormat.grouped(cycles))))
        }
        if let value = device.temperatureCelsius.flatMap(MonitorFormat.oneDecimal) {
            tiles.append(DSTile(label: L10n.temperatureTile, value: .number(value, unit: "°C")))
        }
        let stale = device.isStale ? (device.lastReadAt.map { L10n.lastRead(MonitorFormat.clock($0)) } ?? L10n.notRefreshed) : nil
        return DevicesPage.Device(id: device.id, title: ownName ?? named.title, detail: detail.isEmpty ? nil : detail,
                                  percent: percent, tone: tone, state: state.isEmpty ? nil : state.joined(separator: " · "),
                                  watts: watts, isCharging: device.chargingState == .charging, tiles: tiles,
                                  staleNote: stale, transport: device.transport.map(L10n.transportBadge))
    }

    // MARK: Bluetooth

    /// An accessory row: the accessory's name, or its kind when names are hidden or it has none.
    static func accessory(_ reading: AccessoryReading, hidesNames: Bool = false) -> DevicesPage.Row? {
        let gauges = reading.parts.compactMap { part -> DSGaugeReading? in
            guard part.percent.isFinite else { return nil }
            return DSGaugeReading(key: part.key.flatMap(partKey), percent: min(100, max(0, part.percent)))
        }
        guard !gauges.isEmpty else { return nil }
        let kind = L10n.accessoryKind(reading.kind)
        let name = hidesNames ? kind : (reading.name ?? kind)
        let readings = gauges.map { gauge in (gauge.key.map { $0 + " " } ?? "") + "\(Int(gauge.percent.rounded()))%" }
        return DevicesPage.Row(id: reading.id, name: name, gauges: gauges,
                               copyText: ([name] + readings).joined(separator: " "))
    }

    static func partKey(_ key: String) -> String? {
        switch key.lowercased() {
        case "left", "l": return "L"
        case "right", "r": return "R"
        case "case", "c": return "C"
        default: return nil
        }
    }

    /// Connected Bluetooth devices, without those an accessory row already shows (same name).
    static func bluetoothRows(_ state: BluetoothListState, accessories: [AccessoryReading],
                              hidesNames: Bool) -> [DevicesPage.Row] {
        guard case .listed(let devices) = state else { return [] }
        let shown = Set(accessories.compactMap { $0.name })
        return devices.filter { device in device.name.map { !shown.contains($0) } ?? true }.map { device -> DevicesPage.Row in
            let kind = L10n.bluetoothKind(device.kind)
            let ownName = hidesNames ? nil : device.name
            return DevicesPage.Row(id: device.id, name: ownName ?? kind, tag: ownName == nil ? nil : kind,
                                   copyText: ownName.map { "\($0) \(kind)" } ?? kind)
        }
    }

    static func bluetoothNote(_ state: BluetoothListState, switchOn: Bool, hasAccessories: Bool) -> String? {
        guard switchOn else { return hasAccessories ? nil : L10n.bluetoothOffHint }
        switch state {
        case .off: return nil
        case .requesting: return L10n.bluetoothRequesting
        case .notAsked: return L10n.bluetoothNotAsked
        case .denied: return L10n.bluetoothDenied
        case .unavailable: return L10n.bluetoothUnavailable
        case .listed(let devices): return devices.isEmpty && !hasAccessories ? L10n.bluetoothNoneConnected : nil
        }
    }

    // MARK: USB

    static func usbRows(_ devices: [USBDeviceInfo], hidesNames: Bool) -> [DevicesPage.Row] {
        devices.map { device -> DevicesPage.Row in
            let kind = L10n.usbKind(device.kind)
            let product = hidesNames ? nil : device.name
            let vendor = hidesNames ? nil : device.vendor
            let name = product ?? kind
            // The vendor after the product, unless the product already says it.
            var tag: String? = vendor
            if let vendor, let product, product.localizedCaseInsensitiveContains(vendor) { tag = nil }
            var values: [DSMetaItem] = []
            if let bits = device.linkSpeedBitsPerSecond, let speed = PeripheralFormat.linkSpeed(bits) {
                values.append(.reading(nil, speed))
            }
            if let current = PeripheralFormat.busCurrent(drawn: device.powerDrawMilliamps,
                                                         available: device.powerAvailableMilliamps) {
                values.append(current)
            }
            return DevicesPage.Row(id: device.id, name: name, tag: tag, values: values, depth: max(0, min(device.depth, 4)),
                                   copyText: copyText(name: name, tag: tag, values: values))
        }
    }

    // MARK: Displays

    static func displayRows(_ displays: [DisplayInfo], hidesNames: Bool) -> [DevicesPage.Row] {
        let externals = displays.filter { !$0.isBuiltIn }.count
        let builtIns = displays.count - externals
        var externalNumber = 0
        var builtInNumber = 0
        return displays.map { display -> DevicesPage.Row in
            var kind = display.isBuiltIn ? L10n.builtInDisplay : L10n.externalDisplay
            if display.isBuiltIn, builtIns > 1 {
                builtInNumber += 1
                kind += " \(builtInNumber)"
            } else if !display.isBuiltIn, externals > 1 {
                externalNumber += 1
                kind += " \(externalNumber)"
            }
            let name = (hidesNames ? nil : display.name) ?? kind
            let tag: String? = display.isMirror ? L10n.mirrorDisplayTag
                : (display.isMain && displays.count > 1 ? L10n.mainDisplayTag : nil)
            var values: [DSMetaItem] = [
                .reading(nil, PeripheralFormat.size(display.pointWidth, display.pointHeight, unit: "pt")),
                .reading(nil, PeripheralFormat.size(display.pixelWidth, display.pixelHeight, unit: "px")),
            ]
            if let hertz = display.refreshHertz.flatMap(PeripheralFormat.refresh) { values.append(.reading(nil, hertz)) }
            return DevicesPage.Row(id: display.id, name: name, tag: tag, values: values,
                                   copyText: copyText(name: name, tag: tag, values: values))
        }
    }

    // MARK: Audio

    static func audioRows(_ devices: [AudioDeviceInfo], hidesNames: Bool) -> [DevicesPage.Row] {
        devices.map { device -> DevicesPage.Row in
            let kind = device.isOutput && device.isInput ? L10n.audioDeviceKind
                : (device.isOutput ? L10n.audioOutputKind : L10n.audioInputKind)
            let name = (hidesNames ? nil : device.name) ?? kind
            let tag = L10n.audioTransport(device.transport)
            var values: [DSMetaItem] = []
            if device.isOutput {
                values.append(DSMetaItem(key: device.isDefaultOutput ? L10n.audioDefaultKey : nil,
                                         values: [DSMetaItem.Value(text: L10n.audioOutput, strong: device.isDefaultOutput)]))
            }
            if device.isInput {
                values.append(DSMetaItem(key: device.isDefaultInput ? L10n.audioDefaultKey : nil,
                                         values: [DSMetaItem.Value(text: L10n.audioInput, strong: device.isDefaultInput)]))
            }
            // Some app runs it: an input records (a headset may only be playing, which is in
            // use too), an output plays.
            if device.isRunning == true {
                values.append(device.isInput ? .symbolReading("mic.fill", L10n.audioInUse)
                                             : .symbolReading("speaker.wave.2.fill", L10n.audioPlaying))
            }
            if let rate = device.sampleRateHertz.flatMap(PeripheralFormat.sampleRate) { values.append(.reading(nil, rate)) }
            return DevicesPage.Row(id: device.id, name: name, tag: tag, values: values,
                                   copyText: copyText(name: name, tag: tag, values: values))
        }
    }

    // MARK: Controllers

    static func controllerRows(_ controllers: [ControllerInfo], hidesNames: Bool) -> [DevicesPage.Row] {
        controllers.map { controller -> DevicesPage.Row in
            let kind = L10n.gameControllerKind
            let name = (hidesNames ? nil : controller.name) ?? kind
            // The category names a model ("DualSense"), not a person; it stays when names are hidden.
            let tag = controller.category == name ? nil : controller.category
            var values: [DSMetaItem] = []
            switch controller.batteryState {
            case .charging: values.append(.symbolReading("bolt.fill", L10n.controllerCharging))
            case .full: values.append(.reading(nil, L10n.controllerFull))
            case .discharging, nil: break
            }
            let gauges = controller.batteryPercent.map { [DSGaugeReading(key: nil, percent: Double(min(100, max(0, $0))))] } ?? []
            var copy = copyText(name: name, tag: tag, values: values)
            if let percent = controller.batteryPercent { copy += " \(percent)%" }
            return DevicesPage.Row(id: controller.id, name: name, tag: tag, values: values, gauges: gauges, copyText: copy)
        }
    }

    // MARK: Layout

    /// The row with `wraps` set when its name and readings do not fit on one line (of the
    /// column, or of a list block `width` wide).
    static func laidOut(_ row: DevicesPage.Row) -> DevicesPage.Row { laidOut(row, width: DSGrid.column) }

    static func laidOut(_ row: DevicesPage.Row, width: CGFloat) -> DevicesPage.Row {
        var row = row
        row.wraps = !fits(row, width: width)
        return row
    }

    /// Whether name, tag and readings fit on one line of the 388 pt column.
    static func fits(_ row: DevicesPage.Row, width: CGFloat = DSGrid.column) -> Bool {
        nameWidth(row) + DevicesLayout.nameGap + readingsWidth(row) <= width
    }

    static func nameWidth(_ row: DevicesPage.Row) -> CGFloat {
        var width = CGFloat(row.depth) * DevicesLayout.indent + DSTextRole.name.style.width(of: row.name)
        if let tag = row.tag { width += DSTextRole.nameSmall.style.width(of: DevicesLayout.tagSeparator + tag) }
        return width
    }

    static func readingsWidth(_ row: DevicesPage.Row) -> CGFloat {
        let values = metaWidth(row.values)
        guard !row.gauges.isEmpty else { return values }
        let gauges = row.gauges.map { DSMiniGauge.width(hasKey: $0.key != nil) }.reduce(0, +)
            + DSAccessoryRow.gaugeSpacing * CGFloat(row.gauges.count - 1)
        return values > 0 ? values + DevicesLayout.valuesGap + gauges : gauges
    }

    /// The width of a meta line as `DSMetaLine` sets it: SF Mono, " · " between items, a
    /// leading symbol where there is one. A point to spare for rounding.
    static func metaWidth(_ items: [DSMetaItem]) -> CGFloat {
        guard !items.isEmpty else { return 0 }
        var text = ""
        var symbols: CGFloat = 0
        for (index, item) in items.enumerated() {
            if index > 0 { text += DSStrings.separator }
            if item.symbol != nil { symbols += DSMetaSymbol.size + DSMetaLine.symbolGap + 1 }
            if let key = item.key { text += key + (item.values.isEmpty ? "" : " ") }
            text += item.values.map { $0.text }.joined(separator: "  ")
        }
        return DSTextRole.meta.style.width(of: text) + symbols + 1
    }

    private static func copyText(name: String, tag: String?, values: [DSMetaItem]) -> String {
        let readings = values.map { $0.spoken }.filter { !$0.isEmpty }
        return ([name] + [tag].compactMap { $0 } + readings).joined(separator: " ")
    }
}

/// How the peripheral readings are written: SF Mono numbers with their units.
enum PeripheralFormat {
    /// "1.5 Mb/s", "480 Mb/s", "5 Gb/s", "40 Gb/s".
    static func linkSpeed(_ bitsPerSecond: Int64) -> String? {
        guard bitsPerSecond > 0 else { return nil }
        let bits = Double(bitsPerSecond)
        if bits >= 1_000_000_000 { return trimmed(bits / 1_000_000_000) + " Gb/s" }
        return trimmed(bits / 1_000_000) + " Mb/s"
    }

    /// "bus 100 / 900 mA" with both; "bus 100 mA" with the draw only; "max 3,000 mA" with the
    /// port's limit only. Thousands are grouped, as every other count of the panel.
    static func busCurrent(drawn: Int?, available: Int?) -> DSMetaItem? {
        let group = { (value: Int) -> String in MonitorFormat.grouped(value) }
        switch (drawn, available) {
        case let (drawn?, available?): return .reading(L10n.busCurrentKey, "\(group(drawn)) / \(group(available)) mA")
        case let (drawn?, nil): return .reading(L10n.busCurrentKey, "\(group(drawn)) mA")
        case let (nil, available?): return .reading(L10n.busLimitKey, "\(group(available)) mA")
        case (nil, nil): return nil
        }
    }

    /// "1512×982 pt".
    static func size(_ width: Int, _ height: Int, unit: String) -> String {
        "\(width)×\(height) \(unit)"
    }

    /// "120 Hz", "59.94 Hz".
    static func refresh(_ hertz: Double) -> String? {
        guard hertz.isFinite, hertz > 0 else { return nil }
        return decimals(hertz, places: 2) + " Hz"
    }

    /// "48 kHz", "44.1 kHz".
    static func sampleRate(_ hertz: Double) -> String? {
        guard hertz.isFinite, hertz > 0 else { return nil }
        return decimals(hertz / 1_000, places: 2) + " kHz"
    }

    /// One decimal at most, none when it is zero: 1.5, 480, 10.
    static func trimmed(_ value: Double) -> String {
        decimals(value, places: 1)
    }

    /// Up to `places` decimals, trailing zeros removed.
    static func decimals(_ value: Double, places: Int) -> String {
        var text = String(format: "%.\(places)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text
    }
}
