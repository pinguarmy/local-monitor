import Foundation

// What the Devices tab and `--peripherals` report about the Mac's other devices: USB devices
// from the IORegistry, displays, audio devices, game controllers and (in the app only, after
// the user allowed it) connected Bluetooth devices.
//
// PRIVACY. Names are shown: a product, display, audio device, controller or Bluetooth device
// name, which can contain the owner's first name ("…'s AirPods"). `hidingNames()` drops every
// name, and the app and the CLI apply it when names are to be hidden. Serial numbers, UDIDs,
// ECIDs, MAC and Bluetooth addresses, vendor and product numbers, container IDs, audio device
// UIDs and display IDs are never read, so they cannot be returned, copied or logged. Every
// `id` below is an ordinal within one reading ("usb-2"), never derived from the device.

/// Cleans a name before it is kept: strings only, control characters and line breaks become
/// spaces, runs of white space collapse, at most `maximumLength` characters. Nil when nothing
/// is left. A name is shown as text and never parsed for anything.
public enum PeripheralName {
    public static let maximumLength = 64

    public static func clean(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        var result = ""
        var pendingSpace = false
        var kept = 0
        for character in text.prefix(512) {
            let isControl = character.unicodeScalars.contains { $0.properties.generalCategory == .control }
            if character.isWhitespace || isControl {
                pendingSpace = !result.isEmpty
                continue
            }
            if pendingSpace {
                result.append(" ")
                kept += 1
                pendingSpace = false
            }
            guard kept < maximumLength else { break }
            result.append(character)
            kept += 1
        }
        let trimmed = result.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - USB

/// What a USB device is, from its device class and the classes of its interfaces.
public enum USBDeviceKind: String, Codable, Sendable, CaseIterable {
    case hub, storage, camera, audio, printer, keyboard, mouse, inputDevice, network, wireless, other
}

/// One USB device the IORegistry lists, outside the Mac's built-in ones.
public struct USBDeviceInfo: Codable, Sendable, Equatable, Identifiable {
    /// Position in the list of one reading ("usb-1"), in tree order.
    public let id: String
    /// The product string the device reports ("Portable SSD").
    public let name: String?
    /// The vendor string the device reports.
    public let vendor: String?
    public let kind: USBDeviceKind
    /// 0 for a device on one of the Mac's ports, 1 behind one listed hub, and so on.
    public let depth: Int
    /// The negotiated link speed in bits per second (480 000 000 for High Speed).
    public let linkSpeedBitsPerSecond: Int64?
    /// Current the system allocated to the device from the bus, in milliamps.
    public let powerDrawMilliamps: Int?
    /// The current limit of the port the device is on, in milliamps.
    public let powerAvailableMilliamps: Int?

    public init(id: String, name: String? = nil, vendor: String? = nil, kind: USBDeviceKind = .other, depth: Int = 0,
                linkSpeedBitsPerSecond: Int64? = nil, powerDrawMilliamps: Int? = nil, powerAvailableMilliamps: Int? = nil) {
        self.id = id
        self.name = name
        self.vendor = vendor
        self.kind = kind
        self.depth = depth
        self.linkSpeedBitsPerSecond = linkSpeedBitsPerSecond
        self.powerDrawMilliamps = powerDrawMilliamps
        self.powerAvailableMilliamps = powerAvailableMilliamps
    }

    /// The same device with its product and vendor names removed.
    public func hidingNames() -> USBDeviceInfo {
        USBDeviceInfo(id: id, kind: kind, depth: depth, linkSpeedBitsPerSecond: linkSpeedBitsPerSecond,
                      powerDrawMilliamps: powerDrawMilliamps, powerAvailableMilliamps: powerAvailableMilliamps)
    }
}

// MARK: - Displays

/// One display that is online: built in or connected.
public struct DisplayInfo: Codable, Sendable, Equatable, Identifiable {
    /// Position in the list of one reading ("display-1"); the built-in display comes first.
    public let id: String
    /// The name macOS shows for the display ("Built-in Retina Display").
    public let name: String?
    public let isBuiltIn: Bool
    public let isMain: Bool
    /// True when the display mirrors another one.
    public let isMirror: Bool
    /// The current mode in points (what apps lay out in) and in pixels.
    public let pointWidth: Int
    public let pointHeight: Int
    public let pixelWidth: Int
    public let pixelHeight: Int
    /// Refresh rate of the current mode, or the display's highest rate when the mode does
    /// not say (built-in panels with a variable rate). Nil when neither is known.
    public let refreshHertz: Double?

    public init(id: String, name: String? = nil, isBuiltIn: Bool, isMain: Bool = false, isMirror: Bool = false,
                pointWidth: Int, pointHeight: Int, pixelWidth: Int, pixelHeight: Int, refreshHertz: Double? = nil) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.isMain = isMain
        self.isMirror = isMirror
        self.pointWidth = pointWidth
        self.pointHeight = pointHeight
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.refreshHertz = refreshHertz
    }

    public func hidingNames() -> DisplayInfo {
        DisplayInfo(id: id, isBuiltIn: isBuiltIn, isMain: isMain, isMirror: isMirror, pointWidth: pointWidth,
                    pointHeight: pointHeight, pixelWidth: pixelWidth, pixelHeight: pixelHeight, refreshHertz: refreshHertz)
    }
}

// MARK: - Audio

/// How an audio device is connected, from its CoreAudio transport type.
public enum AudioTransport: String, Codable, Sendable, CaseIterable {
    case builtIn, usb, bluetooth, bluetoothLE, hdmi, displayPort, airPlay, thunderbolt, pci, fireWire, avb
    case virtual, aggregate, continuity, unknown
}

/// One audio device CoreAudio lists (hidden and dead devices are left out).
public struct AudioDeviceInfo: Codable, Sendable, Equatable, Identifiable {
    /// Position in the list of one reading ("audio-1"): the default output first, then the
    /// default input, then the rest in the system's order.
    public let id: String
    public let name: String?
    public let transport: AudioTransport
    public let inputChannels: Int
    public let outputChannels: Int
    /// Nominal sample rate in hertz.
    public let sampleRateHertz: Double?
    public let isDefaultOutput: Bool
    public let isDefaultInput: Bool
    /// Some process on the Mac runs the device: it is recording or playing (CoreAudio's
    /// "is running somewhere"; which process is not asked). Nil when not read.
    public let isRunning: Bool?

    public init(id: String, name: String? = nil, transport: AudioTransport = .unknown, inputChannels: Int = 0,
                outputChannels: Int = 0, sampleRateHertz: Double? = nil, isDefaultOutput: Bool = false,
                isDefaultInput: Bool = false, isRunning: Bool? = nil) {
        self.id = id
        self.name = name
        self.transport = transport
        self.inputChannels = inputChannels
        self.outputChannels = outputChannels
        self.sampleRateHertz = sampleRateHertz
        self.isDefaultOutput = isDefaultOutput
        self.isDefaultInput = isDefaultInput
        self.isRunning = isRunning
    }

    public var isInput: Bool { inputChannels > 0 }
    public var isOutput: Bool { outputChannels > 0 }

    public func hidingNames() -> AudioDeviceInfo {
        AudioDeviceInfo(id: id, transport: transport, inputChannels: inputChannels, outputChannels: outputChannels,
                        sampleRateHertz: sampleRateHertz, isDefaultOutput: isDefaultOutput, isDefaultInput: isDefaultInput,
                        isRunning: isRunning)
    }
}

// MARK: - Game controllers

public enum ControllerBatteryState: String, Codable, Sendable {
    case charging, discharging, full
}

/// One game controller the GameController framework lists.
public struct ControllerInfo: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    /// The vendor's name for the controller ("Wireless Controller").
    public let name: String?
    /// The product category the framework reports ("DualSense", "Xbox One"): a kind of
    /// controller, shared by every controller of that model.
    public let category: String?
    public let batteryPercent: Int?
    public let batteryState: ControllerBatteryState?

    public init(id: String, name: String? = nil, category: String? = nil, batteryPercent: Int? = nil,
                batteryState: ControllerBatteryState? = nil) {
        self.id = id
        self.name = name
        self.category = category
        self.batteryPercent = batteryPercent
        self.batteryState = batteryState
    }

    public func hidingNames() -> ControllerInfo {
        ControllerInfo(id: id, category: category, batteryPercent: batteryPercent, batteryState: batteryState)
    }
}

// MARK: - Bluetooth

/// What a Bluetooth device is, from its class of device.
public enum BluetoothDeviceKind: String, Codable, Sendable, CaseIterable {
    case computer, phone, headphones, headset, speaker, audio, keyboard, pointer, gameController
    case imaging, wearable, toy, health, other
}

/// One paired Bluetooth device that is connected. Only its name and class of device are read;
/// its address is never asked for.
public struct BluetoothDeviceInfo: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String?
    public let kind: BluetoothDeviceKind

    public init(id: String, name: String? = nil, kind: BluetoothDeviceKind = .other) {
        self.id = id
        self.name = name
        self.kind = kind
    }

    public func hidingNames() -> BluetoothDeviceInfo {
        BluetoothDeviceInfo(id: id, kind: kind)
    }
}

/// Whether this app may use Bluetooth, as macOS reports it without asking.
public enum BluetoothAuthorization: String, Codable, Sendable {
    case notDetermined, allowed, denied, restricted, unsupported
}

// MARK: - Snapshot

/// One reading of the peripherals. A nil list was not read (or the system interface was not
/// available); an empty list was read and found nothing.
public struct PeripheralSnapshot: Codable, Sendable, Equatable {
    public let capturedAt: Date
    public let usb: [USBDeviceInfo]?
    public let displays: [DisplayInfo]?
    public let audio: [AudioDeviceInfo]?
    public let controllers: [ControllerInfo]?

    public init(capturedAt: Date = Date(), usb: [USBDeviceInfo]? = nil, displays: [DisplayInfo]? = nil,
                audio: [AudioDeviceInfo]? = nil, controllers: [ControllerInfo]? = nil) {
        self.capturedAt = capturedAt
        self.usb = usb
        self.displays = displays
        self.audio = audio
        self.controllers = controllers
    }

    /// The same reading with every name removed.
    public func hidingNames() -> PeripheralSnapshot {
        PeripheralSnapshot(capturedAt: capturedAt, usb: usb?.map { $0.hidingNames() },
                           displays: displays?.map { $0.hidingNames() }, audio: audio?.map { $0.hidingNames() },
                           controllers: controllers?.map { $0.hidingNames() })
    }
}
