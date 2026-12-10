import Foundation

public enum DeviceReadStatus: String, Codable, Sendable {
    case available, noDevice, requiresUnlockAndTrust, unavailable, timedOut
}

/// Machine-readable reason a read was unavailable. A stable contract for UI localization:
/// raw values are part of the JSON output and must not be renamed.
/// Nil for available / noDevice / requiresUnlockAndTrust results and for plain timeouts.
public enum DeviceReadIssue: String, Codable, Sendable {
    case frameworkUnavailable        // MobileDevice framework or required symbols missing
    case subscriptionFailed          // could not subscribe to device notifications
    case notificationCleanupFailed   // could not unsubscribe; the reader is quarantined until app restart
    case readInProgress              // a previous read has not finished yet
    case deviceUnreadable            // a device was found but could not be read (not a lock/trust problem)
}

public enum DeviceKind: String, Codable, Sendable {
    case iPhone, iPad
}

public enum DeviceChargingState: String, Codable, Sendable {
    case charging, full, notCharging
}

/// How the Mac reaches a device: a USB cable, or the network (Wi-Fi sync). Read from
/// AMDeviceGetInterfaceType: 1 is USB, 2 the network; anything else is not known.
public enum DeviceTransport: String, Codable, Sendable {
    case usb, wifi

    public init?(interfaceType: Int32?) {
        switch interfaceType {
        case 1: self = .usb
        case 2: self = .wifi
        default: return nil
        }
    }
}

/// The name the user gave the device (lockdown `DeviceName`) is collected and shown, and
/// `hidingName()` removes it. No persistent identifier (UDID, serial number, ECID, pairing
/// record, phone number) is ever requested.
public struct ConnectedDeviceSnapshot: Codable, Sendable, Equatable, Identifiable {
    /// Not a UDID and never derived from the device. From `DeviceReader` it is an ordinal within
    /// one sample and not stable between samples. From `DeviceMonitor` it counts the attach
    /// events since the monitor was started ("device-3" is the third attach it saw), so it
    /// stays the same for as long as the device stays attached and the monitor keeps running.
    public let id: String
    public let productType: String?
    public let productVersion: String?
    public let kind: DeviceKind
    public let batteryPercentage: Int?
    public let chargingState: DeviceChargingState?
    public let externalPowerConnected: Bool?
    /// Battery pack temperature from the diagnostics_relay BatteryData query (source unit is
    /// centi-degrees Celsius, converted and range-checked by DeviceDecoder). Nil when the
    /// diagnostics query was not attempted, failed, or returned no valid value.
    public let temperatureCelsius: Double?
    public let cycleCount: Int?
    public let designCapacityMAh: Int?
    public let fullChargeCapacityMAh: Int?
    /// "available" / "partial" / "failed" when the diagnostics query was attempted; nil when not attempted.
    public let batteryDetailsStatus: String?
    /// Short human-readable source path, e.g. "diagnostics_relay IORegistry AppleSmartBattery". Nil when not attempted.
    public let batteryDetailsSource: String?
    public let message: String?
    /// Battery terminal voltage in millivolts, from `BatteryData.Voltage` of the same diagnostics
    /// reply. Nil when absent or outside `DeviceDecoder.batteryVoltageMillivoltRange`.
    /// Key name taken from the macOS AppleSmartBatteryPack entry; unverified on a real iPhone.
    public let batteryVoltageMillivolts: Int?
    /// Battery current in milliamps, signed: positive flows into the battery (charging),
    /// negative out of it (discharging). From `BatteryData.InstantAmperage`, falling back to
    /// `BatteryData.Amperage`. Nil when absent or implausible. Unverified on a real iPhone.
    public let batteryCurrentMilliamps: Int?
    /// Power the connected adapter advertises, in watts. It is the adapter's rating, not what the
    /// device draws. Only present when the reply carries an adapter-details dictionary; see
    /// `DiagnosticsBatteryReader.adapterKeys` for why that is unlikely with the fixed request.
    public let adapterWatts: Int?
    /// Voltage the adapter advertises, in millivolts. Same caveats as `adapterWatts`.
    public let adapterVoltageMillivolts: Int?
    /// Current the adapter advertises, in milliamps. Same caveats as `adapterWatts`.
    public let adapterCurrentMilliamps: Int?
    /// When these values were last read successfully from the device. Set by `DeviceMonitor`;
    /// nil from the one-shot `DeviceReader`, whose `DeviceSnapshot.capturedAt` says the same.
    /// On a stale card this is older than `capturedAt`.
    public let lastReadAt: Date?
    /// Non-nil marks the card as stale: the device is still attached, the latest read of it
    /// failed for this reason (`timedOut`, `requiresUnlockAndTrust` or `unavailable`), and every
    /// value on the card is the previous successful reading from `lastReadAt`. Only
    /// `DeviceMonitor` produces stale cards; a detached device is removed instead.
    public let staleReason: DeviceReadStatus?
    /// The device's name as its owner set it ("Work iPhone"), cleaned by `PeripheralName`.
    /// Nil when the device did not say, and after `hidingName()`.
    public let name: String?
    /// USB or Wi-Fi; nil when the transport query is not available.
    public let transport: DeviceTransport?

    /// True when the card repeats an earlier reading because the latest read failed.
    public var isStale: Bool { staleReason != nil }

    /// Battery-side power in watts: voltage times current, with the sign of the current
    /// (positive while charging, negative while discharging). Not adapter or whole-device power,
    /// and the two readings are not sampled atomically. Nil unless both are present.
    public var batteryPowerWatts: Double? {
        guard let batteryVoltageMillivolts, let batteryCurrentMilliamps else { return nil }
        return Double(batteryVoltageMillivolts) * Double(batteryCurrentMilliamps) / 1_000_000
    }

    public init(id: String, productType: String? = nil, productVersion: String? = nil,
                kind: DeviceKind, batteryPercentage: Int? = nil,
                chargingState: DeviceChargingState? = nil, externalPowerConnected: Bool? = nil,
                temperatureCelsius: Double? = nil, cycleCount: Int? = nil,
                designCapacityMAh: Int? = nil, fullChargeCapacityMAh: Int? = nil,
                batteryDetailsStatus: String? = nil, batteryDetailsSource: String? = nil, message: String? = nil,
                batteryVoltageMillivolts: Int? = nil, batteryCurrentMilliamps: Int? = nil,
                adapterWatts: Int? = nil, adapterVoltageMillivolts: Int? = nil,
                adapterCurrentMilliamps: Int? = nil, lastReadAt: Date? = nil,
                staleReason: DeviceReadStatus? = nil, name: String? = nil, transport: DeviceTransport? = nil) {
        self.id = id
        self.productType = productType
        self.productVersion = productVersion
        self.kind = kind
        self.batteryPercentage = batteryPercentage
        self.chargingState = chargingState
        self.externalPowerConnected = externalPowerConnected
        self.temperatureCelsius = temperatureCelsius
        self.cycleCount = cycleCount
        self.designCapacityMAh = designCapacityMAh
        self.fullChargeCapacityMAh = fullChargeCapacityMAh
        self.batteryDetailsStatus = batteryDetailsStatus
        self.batteryDetailsSource = batteryDetailsSource
        self.message = message
        self.batteryVoltageMillivolts = batteryVoltageMillivolts
        self.batteryCurrentMilliamps = batteryCurrentMilliamps
        self.adapterWatts = adapterWatts
        self.adapterVoltageMillivolts = adapterVoltageMillivolts
        self.adapterCurrentMilliamps = adapterCurrentMilliamps
        self.lastReadAt = lastReadAt
        self.staleReason = staleReason
        self.name = name
        self.transport = transport
    }

    /// The same reading, marked as stale for `reason`. `lastReadAt` is kept, which is the point.
    func markedStale(reason: DeviceReadStatus) -> ConnectedDeviceSnapshot {
        ConnectedDeviceSnapshot(
            id: id, productType: productType, productVersion: productVersion, kind: kind,
            batteryPercentage: batteryPercentage, chargingState: chargingState,
            externalPowerConnected: externalPowerConnected, temperatureCelsius: temperatureCelsius,
            cycleCount: cycleCount, designCapacityMAh: designCapacityMAh,
            fullChargeCapacityMAh: fullChargeCapacityMAh, batteryDetailsStatus: batteryDetailsStatus,
            batteryDetailsSource: batteryDetailsSource, message: message,
            batteryVoltageMillivolts: batteryVoltageMillivolts,
            batteryCurrentMilliamps: batteryCurrentMilliamps, adapterWatts: adapterWatts,
            adapterVoltageMillivolts: adapterVoltageMillivolts,
            adapterCurrentMilliamps: adapterCurrentMilliamps, lastReadAt: lastReadAt,
            staleReason: reason, name: name, transport: transport)
    }

    /// The same card without the device's name.
    public func hidingName() -> ConnectedDeviceSnapshot {
        ConnectedDeviceSnapshot(
            id: id, productType: productType, productVersion: productVersion, kind: kind,
            batteryPercentage: batteryPercentage, chargingState: chargingState,
            externalPowerConnected: externalPowerConnected, temperatureCelsius: temperatureCelsius,
            cycleCount: cycleCount, designCapacityMAh: designCapacityMAh,
            fullChargeCapacityMAh: fullChargeCapacityMAh, batteryDetailsStatus: batteryDetailsStatus,
            batteryDetailsSource: batteryDetailsSource, message: message,
            batteryVoltageMillivolts: batteryVoltageMillivolts,
            batteryCurrentMilliamps: batteryCurrentMilliamps, adapterWatts: adapterWatts,
            adapterVoltageMillivolts: adapterVoltageMillivolts,
            adapterCurrentMilliamps: adapterCurrentMilliamps, lastReadAt: lastReadAt,
            staleReason: staleReason, name: nil, transport: transport)
    }

    /// Whether `other` is the same device seen through another handle (a phone that is on
    /// USB and Wi-Fi at once is announced twice). Decided without any identifier: the same
    /// name, model code and OS version; without names on both, model code and OS version only.
    func isSameDevice(as other: ConnectedDeviceSnapshot) -> Bool {
        guard kind == other.kind, productType != nil, productType == other.productType,
              productVersion == other.productVersion else { return false }
        return name == other.name
    }
}

public struct DeviceSnapshot: Codable, Sendable, Equatable {
    public let capturedAt: Date
    public let status: DeviceReadStatus
    public let devices: [ConnectedDeviceSnapshot]
    /// True only after dlopen succeeds, even if required symbols are unavailable.
    public let frameworkLoaded: Bool
    /// Short English explanation for logs and the CLI. Not localized; UIs should use `status` and `issue`.
    public let message: String
    /// Why the read was unavailable, when there is a specific machine-readable reason.
    /// Optional for JSON backward compatibility: a missing key decodes as nil and nil is not encoded.
    public let issue: DeviceReadIssue?

    public init(capturedAt: Date = Date(), status: DeviceReadStatus,
                devices: [ConnectedDeviceSnapshot] = [], frameworkLoaded: Bool = false, message: String,
                issue: DeviceReadIssue? = nil) {
        self.capturedAt = capturedAt
        self.status = status
        self.devices = devices
        self.frameworkLoaded = frameworkLoaded
        self.message = message
        self.issue = issue
    }

    /// True when at least one card repeats an earlier reading (see `ConnectedDeviceSnapshot.staleReason`).
    public var hasStaleDevices: Bool { devices.contains { $0.isStale } }

    /// The same reading with every device's name removed.
    public func hidingNames() -> DeviceSnapshot {
        DeviceSnapshot(capturedAt: capturedAt, status: status, devices: devices.map { $0.hidingName() },
                       frameworkLoaded: frameworkLoaded, message: message, issue: issue)
    }
}
