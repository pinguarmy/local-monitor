import Foundation
import DeviceCore

/// What the Devices tab shows: USB device blocks or a status with steps, then Bluetooth
/// accessory rows when the accessory reader returned any.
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
        /// "Charging · External power", in words (SF Pro).
        var state: String?
        /// "6.0 W" while charging, a number set in SF Mono after the words.
        var watts: String?
        var isCharging: Bool
        var tiles: [DSTile]
        /// "last read 14:32:08" on a card that could not be refreshed; the card is dimmed.
        var staleNote: String?
    }

    struct Accessory: Equatable, Identifiable {
        let id: String
        var name: String
        var gauges: [DSGaugeReading]
    }

    /// Nothing read yet: "Reading…" while the first read runs.
    var isReading: Bool
    var meta: [DSMetaItem]
    var status: Status?
    var devices: [Device]
    var issue: String?
    var accessories: [Accessory]

    static let empty = DevicesPage(isReading: false, meta: [], devices: [], accessories: [])
}

enum DevicesPageModel {
    static func make(snapshot: DeviceSnapshot?, showsProgress: Bool, accessories: [AccessoryReading]?) -> DevicesPage {
        var page = DevicesPage.empty
        page.accessories = (accessories ?? []).compactMap(accessory)
        guard let snapshot else {
            page.isReading = showsProgress
            return page
        }
        page.status = status(snapshot)
        page.devices = page.status == nil ? snapshot.devices.map(device) : []
        page.issue = page.status == nil ? snapshot.issue.map { L10n.deviceIssue($0) } : nil
        var meta: [DSMetaItem] = []
        if !page.devices.isEmpty { meta.append(.reading(nil, L10n.connectedCount(page.devices.count))) }
        meta.append(.note(L10n.updated(MonitorFormat.clock(snapshot.capturedAt))))
        page.meta = meta
        return page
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

    /// Marketing name when the product type is known ("iPhone 15 Pro"), else the kind.
    static func title(_ device: ConnectedDeviceSnapshot) -> (title: String, productType: String?) {
        let productType = device.productType.flatMap { $0.isEmpty ? nil : $0 }
        if let productType, let name = DeviceNames.marketingName(productType: productType) {
            return (name, productType)
        }
        return (L10n.deviceKind(device.kind), productType)
    }

    static func device(_ device: ConnectedDeviceSnapshot) -> DevicesPage.Device {
        let named = title(device)
        let version = device.productVersion.flatMap { $0.isEmpty ? nil : L10n.osVersionValue(kind: device.kind, version: $0) }
        let detail = [named.productType, version].compactMap { $0 }.joined(separator: " · ")
        let percent = device.batteryPercentage.map { min(100, max(0, $0)) }
        let tone = percent.map { DSTone.charge(percent: Double($0)) } ?? .normal
        var state: [String] = []
        if let charging = device.chargingState { state.append(L10n.chargingState(charging)) }
        if device.externalPowerConnected == true { state.append(L10n.externalPowerShort) }
        var watts: String?
        if device.chargingState == .charging, let power = device.batteryPowerWatts, power > 0.05,
           let text = DSFormat.watts(power) {
            watts = text + " W"
        }
        // The word matches the tone: "very low" in the critical red, "low" in the warning one.
        if tone == .critical { state.append(DSStrings.veryLow) } else if tone != .normal { state.append(DSStrings.low) }
        var tiles: [DSTile] = []
        if let value = device.temperatureCelsius.flatMap(MonitorFormat.oneDecimal) {
            tiles.append(DSTile(label: L10n.temperatureTile, value: .number(value, unit: "°C")))
        }
        if let cycles = device.cycleCount {
            tiles.append(DSTile(label: L10n.cyclesTile, value: .number(MonitorFormat.grouped(cycles))))
        }
        if let full = device.fullChargeCapacityMAh {
            tiles.append(DSTile(label: L10n.fullChargeTile, value: .number(MonitorFormat.grouped(full), unit: "mAh")))
        }
        if let full = device.fullChargeCapacityMAh, let design = device.designCapacityMAh, design > 0,
           let ratio = MonitorFormat.oneDecimal(Double(full) / Double(design) * 100) {
            tiles.append(DSTile(label: L10n.ofDesignTile, value: .number(ratio, unit: "%")))
        }
        let stale = device.isStale ? (device.lastReadAt.map { L10n.lastRead(MonitorFormat.clock($0)) } ?? L10n.notRefreshed) : nil
        return DevicesPage.Device(id: device.id, title: named.title, detail: detail.isEmpty ? nil : detail, percent: percent,
                                  tone: tone, state: state.isEmpty ? nil : state.joined(separator: " · "), watts: watts,
                                  isCharging: device.chargingState == .charging, tiles: tiles, staleNote: stale)
    }

    /// An accessory row names the KIND only, never a name the user gave the device.
    static func accessory(_ reading: AccessoryReading) -> DevicesPage.Accessory? {
        let gauges = reading.parts.compactMap { part -> DSGaugeReading? in
            guard part.percent.isFinite else { return nil }
            return DSGaugeReading(key: part.key.flatMap(partKey), percent: min(100, max(0, part.percent)))
        }
        guard !gauges.isEmpty else { return nil }
        return DevicesPage.Accessory(id: reading.id, name: L10n.accessoryKind(reading.kind), gauges: gauges)
    }

    static func partKey(_ key: String) -> String? {
        switch key.lowercased() {
        case "left", "l": return "L"
        case "right", "r": return "R"
        case "case", "c": return "C"
        default: return nil
        }
    }
}
