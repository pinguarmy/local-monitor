import Foundation
import CoreFoundation

// Pure decoding of what the peripheral readers collect, so every rule is tested with made-up
// values and no hardware. The readers (PeripheralReaders.swift) only copy allowlisted values
// out of the system and hand them over here.

/// Numbers out of registry and framework values: NSNumber only, never a Boolean, finite,
/// whole where a whole number is expected.
enum PeripheralNumber {
    static func integer(_ value: Any?, range: ClosedRange<Int64>) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double.rounded() == double,
              double >= Double(range.lowerBound), double <= Double(range.upperBound) else { return nil }
        return number.int64Value
    }

    static func int(_ value: Any?, range: ClosedRange<Int>) -> Int? {
        integer(value, range: Int64(range.lowerBound)...Int64(range.upperBound)).map { Int($0) }
    }

    /// A registry Boolean: a CFBoolean, or 0 / 1, or the strings "Yes" / "No".
    static func boolean(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
            if number == 0 { return false }
            if number == 1 { return true }
            return nil
        }
        switch (value as? String)?.lowercased() {
        case "yes", "true": return true
        case "no", "false": return false
        default: return nil
        }
    }
}

// MARK: - USB

/// Decodes IOUSBHostDevice registry values (key names from IOUSBHostFamilyDefinitions.h and
/// USBSpec.h in the macOS SDK).
enum USBDeviceDecoder {
    /// Every registry property the reader copies from a device, each asked for by name.
    /// "USB Serial Number", "kUSBSerialNumberString", "UsbDeviceSignature", "kUSBContainerID",
    /// "sessionID", "idVendor" and "idProduct" are never asked for.
    static let registryKeys = [
        "kUSBProductString", "USB Product Name", "kUSBVendorString", "USB Vendor Name", "bDeviceClass",
        "UsbLinkSpeed", "USBSpeed", "Device Speed", "UsbPowerSinkAllocation", "Built-In", "locationID"
    ]
    /// Read from the device's parent in the service plane (its port): the port's current limit.
    static let portCurrentLimitKey = "kUSBWakePortCurrentLimit"
    /// Read from the device's children (its interfaces).
    static let interfaceClassKey = "bInterfaceClass"
    static let interfaceProtocolKey = "bInterfaceProtocol"
    /// Fields the reader adds to an entry besides the registry keys.
    static let portLimitField = "portCurrentLimit"
    static let interfacesField = "interfaces"

    /// The most devices one reading lists.
    static let maximumDevices = 64

    /// One entry per device, as the reader collected it, in any order. Built-in devices are
    /// left out; the rest are put in tree order (a hub before the devices behind it).
    static func decode(_ entries: [[String: Any]]) -> [USBDeviceInfo] {
        struct Pending {
            let order: Int
            let location: UInt32?
            let entry: [String: Any]
        }
        var pending: [Pending] = []
        for (index, entry) in entries.prefix(maximumDevices).enumerated() {
            if PeripheralNumber.boolean(entry["Built-In"]) == true { continue }
            let location = PeripheralNumber.integer(entry["locationID"], range: 1...0xFFFF_FFFF).map { UInt32($0) }
            pending.append(Pending(order: index, location: location, entry: entry))
        }
        // Numeric order of location IDs is tree order: a hub's ID is its children's with their
        // last nibble cleared. Devices without one keep their order after the others.
        pending.sort { first, second in
            switch (first.location, second.location) {
            case let (a?, b?): return a != b ? a < b : first.order < second.order
            case (.some, nil): return true
            case (nil, .some): return false
            case (nil, nil): return first.order < second.order
            }
        }
        let shown = Set(pending.compactMap { $0.location })
        return pending.indices.map { index -> USBDeviceInfo in
            let item = pending[index]
            let entry = item.entry
            let name = PeripheralName.clean(entry["kUSBProductString"]) ?? PeripheralName.clean(entry["USB Product Name"])
            let vendor = PeripheralName.clean(entry["kUSBVendorString"]) ?? PeripheralName.clean(entry["USB Vendor Name"])
            let interfaces = (entry[interfacesField] as? [[Int]]) ?? []
            let deviceClass = PeripheralNumber.int(entry["bDeviceClass"], range: 0...255)
            let depth = item.location.map { location in ancestors(of: location).filter { shown.contains($0) }.count } ?? 0
            return USBDeviceInfo(
                id: "usb-\(index + 1)", name: name, vendor: vendor,
                kind: kind(deviceClass: deviceClass, interfaces: interfaces), depth: depth,
                linkSpeedBitsPerSecond: linkSpeed(entry),
                powerDrawMilliamps: PeripheralNumber.int(entry["UsbPowerSinkAllocation"], range: 0...5_000),
                powerAvailableMilliamps: PeripheralNumber.int(entry[portLimitField], range: 1...5_000))
        }
    }

    /// The location IDs of the hubs above a device: its own ID with its last non-zero nibble
    /// cleared, again and again. The top byte is the bus and never cleared.
    static func ancestors(of location: UInt32) -> [UInt32] {
        var result: [UInt32] = []
        var current = location
        while true {
            var cleared = false
            for shift in stride(from: 0, to: 24, by: 4) where (current >> UInt32(shift)) & 0xF != 0 {
                current &= ~(UInt32(0xF) << UInt32(shift))
                cleared = true
                break
            }
            // The device on the root port itself has one nibble; clearing it leaves the bus.
            guard cleared, current & 0x00FF_FFFF != 0 else { break }
            result.append(current)
        }
        return result
    }

    /// Bits per second. The negotiated link speed when published, else the connection speed
    /// code: IOUSBHostFamily's "USBSpeed" (1 full, 2 low, 3 high, 4 super, 5 super plus,
    /// 6 super plus 2x2) or the older "Device Speed" (0 low, 1 full, 2 high, 3 super, 4 super
    /// plus, 5 super plus 2x2).
    static func linkSpeed(_ entry: [String: Any]) -> Int64? {
        if let bits = PeripheralNumber.integer(entry["UsbLinkSpeed"], range: 1_000_000...200_000_000_000) { return bits }
        if let code = PeripheralNumber.int(entry["USBSpeed"], range: 0...16) {
            switch code {
            case 1: return 12_000_000
            case 2: return 1_500_000
            case 3: return 480_000_000
            case 4: return 5_000_000_000
            case 5: return 10_000_000_000
            case 6: return 20_000_000_000
            default: break
            }
        }
        if let code = PeripheralNumber.int(entry["Device Speed"], range: 0...16) {
            switch code {
            case 0: return 1_500_000
            case 1: return 12_000_000
            case 2: return 480_000_000
            case 3: return 5_000_000_000
            case 4: return 10_000_000_000
            case 5: return 20_000_000_000
            default: break
            }
        }
        return nil
    }

    /// The kind from the USB class codes: the device class, else its interfaces' classes
    /// (each a pair of class and protocol). The most specific class wins.
    static func kind(deviceClass: Int?, interfaces: [[Int]]) -> USBDeviceKind {
        if deviceClass == 9 { return .hub }
        var classes: [(code: Int, proto: Int)] = interfaces.compactMap { pair -> (code: Int, proto: Int)? in
            guard let code = pair.first else { return nil }
            return (code, pair.count > 1 ? pair[1] : 0)
        }
        if let deviceClass, deviceClass != 0, deviceClass != 0xEF, deviceClass != 0xFF { classes.append((deviceClass, 0)) }
        func has(_ code: Int) -> Bool { classes.contains { $0.code == code } }
        if has(9) { return .hub }
        if has(8) { return .storage }
        if has(14) { return .camera }
        if has(1) { return .audio }
        if has(7) { return .printer }
        if classes.contains(where: { $0.code == 3 && $0.proto == 1 }) { return .keyboard }
        if classes.contains(where: { $0.code == 3 && $0.proto == 2 }) { return .mouse }
        if has(3) { return .inputDevice }
        if has(2) || has(10) { return .network }
        if has(0xE0) { return .wireless }
        return .other
    }
}

// MARK: - Displays

/// What the display reader collects for one online display.
struct RawDisplay: Equatable {
    var name: String?
    var isBuiltIn: Bool
    var isMain: Bool
    var isMirror: Bool
    var pointWidth: Int
    var pointHeight: Int
    var pixelWidth: Int
    var pixelHeight: Int
    /// The current mode's refresh rate; 0 when the mode does not say.
    var modeRefreshHertz: Double
    /// The screen's highest refresh rate; 0 when unknown.
    var maximumFramesPerSecond: Int
}

enum DisplayDecoder {
    static let dimensionRange = 1...32_768
    static let refreshRange = 1.0...1_000.0

    /// Online displays with a usable mode: built-in first, then the main display, then the
    /// system's order.
    static func decode(_ raws: [RawDisplay]) -> [DisplayInfo] {
        let valid = raws.prefix(16).enumerated().filter { pair -> Bool in
            let raw = pair.element
            return [raw.pointWidth, raw.pointHeight, raw.pixelWidth, raw.pixelHeight].allSatisfy { dimensionRange.contains($0) }
        }
        let sorted = valid.sorted { first, second in
            let a = first.element, b = second.element
            if a.isBuiltIn != b.isBuiltIn { return a.isBuiltIn }
            if a.isMain != b.isMain { return a.isMain }
            return first.offset < second.offset
        }
        return sorted.indices.map { index -> DisplayInfo in
            let raw = sorted[index].element
            return DisplayInfo(id: "display-\(index + 1)", name: PeripheralName.clean(raw.name), isBuiltIn: raw.isBuiltIn,
                               isMain: raw.isMain, isMirror: raw.isMirror, pointWidth: raw.pointWidth,
                               pointHeight: raw.pointHeight, pixelWidth: raw.pixelWidth, pixelHeight: raw.pixelHeight,
                               refreshHertz: refresh(mode: raw.modeRefreshHertz, maximum: raw.maximumFramesPerSecond))
        }
    }

    /// The mode's rate, rounded to hundredths (59.94 stays 59.94); else the screen's highest.
    static func refresh(mode: Double, maximum: Int) -> Double? {
        if mode.isFinite, refreshRange.contains(mode) { return (mode * 100).rounded() / 100 }
        if refreshRange.contains(Double(maximum)) { return Double(maximum) }
        return nil
    }
}

// MARK: - Audio

/// What the audio reader collects for one device.
struct RawAudioDevice: Equatable {
    var name: String?
    var transport: UInt32
    var inputChannels: Int
    var outputChannels: Int
    var sampleRate: Double
    var isHidden: Bool
    var isAlive: Bool
    var isDefaultInput: Bool
    var isDefaultOutput: Bool
    /// kAudioDevicePropertyDeviceIsRunningSomewhere.
    var isRunning = false
}

enum AudioDeviceDecoder {
    static let sampleRateRange = 1_000.0...1_000_000.0

    /// A four-character code as CoreAudio defines its constants ("bltn").
    static func fourCC(_ text: String) -> UInt32 {
        text.utf8.prefix(4).reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    /// The transport from kAudioDevicePropertyTransportType.
    static func transport(_ code: UInt32) -> AudioTransport {
        switch code {
        case fourCC("bltn"): return .builtIn
        case fourCC("usb "): return .usb
        case fourCC("blue"): return .bluetooth
        case fourCC("blea"): return .bluetoothLE
        case fourCC("hdmi"): return .hdmi
        case fourCC("dprt"): return .displayPort
        case fourCC("airp"): return .airPlay
        case fourCC("thun"): return .thunderbolt
        case fourCC("pci "): return .pci
        case fourCC("1394"): return .fireWire
        case fourCC("eavb"): return .avb
        case fourCC("virt"): return .virtual
        case fourCC("grup"), fourCC("auto"): return .aggregate
        case fourCC("ccwd"), fourCC("ccwl"): return .continuity
        default: return .unknown
        }
    }

    /// Visible, live devices with at least one channel: the default output first, then the
    /// default input, then the system's order.
    static func decode(_ raws: [RawAudioDevice]) -> [AudioDeviceInfo] {
        let usable = raws.prefix(64).enumerated().filter { pair -> Bool in
            let raw = pair.element
            return !raw.isHidden && raw.isAlive && (raw.inputChannels > 0 || raw.outputChannels > 0)
        }
        func rank(_ raw: RawAudioDevice) -> Int { raw.isDefaultOutput ? 0 : (raw.isDefaultInput ? 1 : 2) }
        let sorted = usable.sorted { first, second in
            let a = rank(first.element), b = rank(second.element)
            return a != b ? a < b : first.offset < second.offset
        }
        return sorted.indices.map { index -> AudioDeviceInfo in
            let raw = sorted[index].element
            let rate = raw.sampleRate.isFinite && sampleRateRange.contains(raw.sampleRate) ? raw.sampleRate : nil
            return AudioDeviceInfo(id: "audio-\(index + 1)", name: PeripheralName.clean(raw.name),
                                   transport: transport(raw.transport),
                                   inputChannels: min(max(0, raw.inputChannels), 1_024),
                                   outputChannels: min(max(0, raw.outputChannels), 1_024),
                                   sampleRateHertz: rate, isDefaultOutput: raw.isDefaultOutput && raw.outputChannels > 0,
                                   isDefaultInput: raw.isDefaultInput && raw.inputChannels > 0, isRunning: raw.isRunning)
        }
    }
}

// MARK: - Game controllers

/// What the controller reader collects for one controller.
struct RawController: Equatable {
    var name: String?
    var category: String?
    /// 0...1; nil without a battery.
    var batteryLevel: Double?
    /// GCDeviceBattery.State: -1 unknown, 0 discharging, 1 charging, 2 full.
    var batteryState: Int?
}

enum ControllerDecoder {
    static func decode(_ raws: [RawController]) -> [ControllerInfo] {
        let kept = Array(raws.prefix(16))
        return kept.indices.map { index -> ControllerInfo in
            let raw = kept[index]
            let state: ControllerBatteryState?
            switch raw.batteryState {
            case 0: state = .discharging
            case 1: state = .charging
            case 2: state = .full
            default: state = nil
            }
            var percent: Int?
            if let level = raw.batteryLevel, level.isFinite, level >= 0, level <= 1 {
                // A controller that reports no state and an empty battery is one without a gauge.
                if !(level == 0 && state == nil) { percent = Int((level * 100).rounded()) }
            }
            let name = PeripheralName.clean(raw.name)
            let category = PeripheralName.clean(raw.category)
            return ControllerInfo(id: "controller-\(index + 1)", name: name, category: category,
                                  batteryPercent: percent, batteryState: percent == nil ? nil : state)
        }
    }
}

// MARK: - Bluetooth

/// What the Bluetooth reader collects for one paired device.
struct RawBluetoothDevice: Equatable {
    var name: String?
    /// Major device class (0...31) and minor device class (0...63), already shifted, as
    /// IOBluetoothDevice reports them.
    var majorClass: UInt32
    var minorClass: UInt32
    var isConnected: Bool
}

enum BluetoothDeviceDecoder {
    /// Connected devices only, in the system's order.
    static func decode(_ raws: [RawBluetoothDevice]) -> [BluetoothDeviceInfo] {
        raws.prefix(64).filter { $0.isConnected }.enumerated().map { index, raw in
            BluetoothDeviceInfo(id: "bluetooth-\(index + 1)", name: PeripheralName.clean(raw.name),
                                kind: kind(major: raw.majorClass, minor: raw.minorClass))
        }
    }

    /// The kind from the Bluetooth class of device (Assigned Numbers, "Class of Device").
    static func kind(major: UInt32, minor: UInt32) -> BluetoothDeviceKind {
        switch major {
        case 0x01: return .computer
        case 0x02: return .phone
        case 0x04:
            switch minor {
            case 0x01, 0x02: return .headset
            case 0x05, 0x07, 0x0A: return .speaker
            case 0x06: return .headphones
            default: return .audio
            }
        case 0x05:
            // Peripheral: bits 4-5 say keyboard / pointing, bits 0-3 the device type.
            let low = minor & 0x0F
            if low == 0x01 || low == 0x02 { return .gameController }
            switch (minor >> 4) & 0x03 {
            case 0x01, 0x03: return .keyboard
            case 0x02: return .pointer
            default: return .other
            }
        case 0x06: return .imaging
        case 0x07: return .wearable
        case 0x08: return .toy
        case 0x09: return .health
        default: return .other
        }
    }
}
