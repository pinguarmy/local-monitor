import Foundation
import IOKit
import CoreGraphics
import AppKit
import CoreAudio
import GameController
import IOBluetooth
import CoreBluetooth

// The system calls behind the peripheral readings. Public interfaces only, no root, no SMC, no
// network. Each reader copies allowlisted values and hands them to the pure decoders in
// PeripheralDecoders.swift; nothing else leaves these functions.

// MARK: - USB

/// USB devices from the IORegistry (IOUSBHostDevice). Any thread; one registry walk, about a
/// millisecond with a handful of devices.
public enum USBDeviceReader {
    /// Nil when the registry could not be searched.
    public static func read() -> [USBDeviceInfo]? {
        collect().map(USBDeviceDecoder.decode)
    }

    /// Every allowlisted property of every device, asked for one key at a time: the whole
    /// property table (with the serial number in it) is never copied.
    static func collect() -> [[String: Any]]? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS
        else { return nil }
        defer { IOObjectRelease(iterator) }
        var entries: [[String: Any]] = []
        while entries.count < USBDeviceDecoder.maximumDevices {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            var entry: [String: Any] = [:]
            for key in USBDeviceDecoder.registryKeys {
                if let value = property(service, key) { entry[key] = value }
            }
            var parent: io_registry_entry_t = 0
            if IORegistryEntryGetParentEntry(service, kIOServicePlane, &parent) == KERN_SUCCESS {
                if let limit = property(parent, USBDeviceDecoder.portCurrentLimitKey) {
                    entry[USBDeviceDecoder.portLimitField] = limit
                }
                IOObjectRelease(parent)
            }
            entry[USBDeviceDecoder.interfacesField] = interfaces(of: service)
            IOObjectRelease(service)
            entries.append(entry)
        }
        return entries
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    /// Class and protocol of each interface below the device.
    private static func interfaces(of service: io_registry_entry_t) -> [[Int]] {
        var children: io_iterator_t = 0
        guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &children) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(children) }
        var result: [[Int]] = []
        var visited = 0
        while visited < 32 {
            let child = IOIteratorNext(children)
            guard child != 0 else { break }
            visited += 1
            let code = PeripheralNumber.int(property(child, USBDeviceDecoder.interfaceClassKey), range: 0...255)
            let proto = PeripheralNumber.int(property(child, USBDeviceDecoder.interfaceProtocolKey), range: 0...255)
            IOObjectRelease(child)
            if let code { result.append([code, proto ?? 0]) }
        }
        return result
    }
}

// MARK: - Displays

/// Online displays from CoreGraphics, named by AppKit.
public enum DisplayReader {
    /// Main thread (screen names come from `NSScreen`). Nil when the display list could not
    /// be read. Display IDs are used only to match a screen to its mode and are never kept.
    @MainActor public static func read() -> [DisplayInfo]? {
        collect().map(DisplayDecoder.decode)
    }

    @MainActor static func collect() -> [RawDisplay]? {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return nil }
        guard count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(min(count, 16)))
        var found: UInt32 = 0
        guard CGGetOnlineDisplayList(UInt32(ids.count), &ids, &found) == .success else { return nil }
        var screens: [CGDirectDisplayID: NSScreen] = [:]
        for screen in NSScreen.screens {
            if let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber {
                screens[number.uint32Value] = screen
            }
        }
        var result: [RawDisplay] = []
        for id in ids.prefix(Int(min(found, UInt32(ids.count)))) {
            guard let mode = CGDisplayCopyDisplayMode(id) else { continue }
            let screen = screens[id]
            result.append(RawDisplay(name: screen?.localizedName, isBuiltIn: CGDisplayIsBuiltin(id) != 0,
                                     isMain: CGDisplayIsMain(id) != 0,
                                     isMirror: CGDisplayMirrorsDisplay(id) != 0,
                                     pointWidth: mode.width, pointHeight: mode.height,
                                     pixelWidth: mode.pixelWidth, pixelHeight: mode.pixelHeight,
                                     modeRefreshHertz: mode.refreshRate,
                                     maximumFramesPerSecond: screen?.maximumFramesPerSecond ?? 0))
        }
        return result
    }
}

// MARK: - Audio

/// Audio devices from CoreAudio. Any thread. Device UIDs (which can contain a Bluetooth
/// address) are never asked for; listing devices starts no audio and needs no permission. Each
/// device is asked whether some process runs it, never which one: CoreAudio's process objects
/// would say, but reading them makes the audio daemon consult the microphone permission.
public enum AudioDeviceReader {
    /// Nil when the device list could not be read.
    public static func read() -> [AudioDeviceInfo]? {
        collect().map(AudioDeviceDecoder.decode)
    }

    /// `details` false reads only what says whether a device is in use (visibility, channels,
    /// running): no name, transport, rate or default.
    static func collect(details: Bool = true) -> [RawAudioDevice]? {
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard let ids = deviceIDs(system) else { return nil }
        let defaultOutput: AudioObjectID? = details ? scalar(system, kAudioHardwarePropertyDefaultOutputDevice) : nil
        let defaultInput: AudioObjectID? = details ? scalar(system, kAudioHardwarePropertyDefaultInputDevice) : nil
        return ids.prefix(64).map { id -> RawAudioDevice in
            let hidden: UInt32? = scalar(id, kAudioDevicePropertyIsHidden)
            let alive: UInt32? = scalar(id, kAudioDevicePropertyDeviceIsAlive)
            let running: UInt32? = scalar(id, kAudioDevicePropertyDeviceIsRunningSomewhere)
            let transport: UInt32? = details ? scalar(id, kAudioDevicePropertyTransportType) : nil
            let rate: Float64? = details ? scalar(id, kAudioDevicePropertyNominalSampleRate) : nil
            return RawAudioDevice(name: details ? string(id, kAudioObjectPropertyName) : nil, transport: transport ?? 0,
                                  inputChannels: channels(id, scope: kAudioObjectPropertyScopeInput),
                                  outputChannels: channels(id, scope: kAudioObjectPropertyScopeOutput),
                                  sampleRate: rate ?? 0, isHidden: hidden == 1, isAlive: alive != 0,
                                  isDefaultInput: id == defaultInput, isDefaultOutput: id == defaultOutput,
                                  isRunning: running == 1)
        }
    }

    static func propertyAddress(_ selector: AudioObjectPropertySelector,
                                scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private static func deviceIDs(_ system: AudioObjectID) -> [AudioObjectID]? {
        var address = propertyAddress(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else { return nil }
        let stride = MemoryLayout<AudioObjectID>.stride
        let count = min(Int(size) / stride, 256)
        guard count > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: count)
        size = UInt32(count * stride)
        guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &ids) == noErr else { return nil }
        return Array(ids.prefix(min(count, Int(size) / stride)))
    }

    private static func scalar<T>(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> T? {
        var address = propertyAddress(selector)
        guard AudioObjectHasProperty(object, &address) else { return nil }
        var size = UInt32(MemoryLayout<T>.size)
        let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { pointer.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer) == noErr,
              size == UInt32(MemoryLayout<T>.size) else { return nil }
        return pointer.pointee
    }

    private static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var address = propertyAddress(selector)
        guard AudioObjectHasProperty(object, &address) else { return nil }
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>?
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(object, &address, 0, nil, &size, pointer)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    /// Channels in the input or output streams (kAudioDevicePropertyStreamConfiguration).
    private static func channels(_ object: AudioObjectID, scope: AudioObjectPropertyScope) -> Int {
        var address = propertyAddress(kAudioDevicePropertyStreamConfiguration, scope: scope)
        var size: UInt32 = 0
        let headerSize = MemoryLayout<AudioBufferList>.size
        guard AudioObjectHasProperty(object, &address),
              AudioObjectGetPropertyDataSize(object, &address, 0, nil, &size) == noErr,
              Int(size) >= headerSize, size <= 65_536 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(object, &address, 0, nil, &size, raw) == noErr, Int(size) >= headerSize else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        // The list declares one buffer inline; any more follow it. Never read past the reply.
        let capacity = 1 + (Int(size) - headerSize) / MemoryLayout<AudioBuffer>.stride
        guard list.count <= capacity else { return 0 }
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

// MARK: - Game controllers

/// Game controllers from the GameController framework: name, category and battery.
public enum ControllerReader {
    /// Main thread, where the framework delivers its controllers.
    @MainActor public static func read() -> [ControllerInfo] {
        let raws = GCController.controllers().prefix(16).map { controller -> RawController in
            let battery = controller.battery
            return RawController(name: controller.vendorName, category: controller.productCategory,
                                 batteryLevel: battery.map { Double($0.batteryLevel) },
                                 batteryState: battery.map { $0.batteryState.rawValue })
        }
        return ControllerDecoder.decode(Array(raws))
    }
}

// MARK: - Bluetooth

/// Bluetooth access as macOS reports it, and the one way this module asks for it.
public enum BluetoothAccess {
    /// Never asks: reads the current answer.
    public static var status: BluetoothAuthorization {
        switch CBManager.authorization {
        case .allowedAlways: return .allowed
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .unsupported
        }
    }

    /// Asks macOS for Bluetooth access: macOS shows its prompt when the user has not decided
    /// yet. `completion` runs on the main thread with the answer. Call it only when the user
    /// asked for something that needs Bluetooth (the app's "Show all Bluetooth devices").
    /// The app's Info.plist must carry NSBluetoothAlwaysUsageDescription.
    @MainActor public static func request(_ completion: @escaping @MainActor (BluetoothAuthorization) -> Void) {
        let current = status
        guard current == .notDetermined else {
            completion(current)
            return
        }
        BluetoothAccessRequest.start(completion)
    }
}

/// Holds a central manager for as long as the prompt is open. The manager is never asked to
/// scan or connect; making one is what lets macOS ask the user.
private final class BluetoothAccessRequest: NSObject, CBCentralManagerDelegate {
    private static var current: BluetoothAccessRequest?
    private var manager: CBCentralManager?
    private var completions: [@MainActor (BluetoothAuthorization) -> Void] = []

    @MainActor static func start(_ completion: @escaping @MainActor (BluetoothAuthorization) -> Void) {
        if let current {
            current.completions.append(completion)
            return
        }
        let request = BluetoothAccessRequest()
        request.completions = [completion]
        current = request
        request.manager = CBCentralManager(delegate: request, queue: .main,
                                           options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    /// Delivered on the main queue (the manager was made with it).
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let answer = BluetoothAccess.status
        guard answer != .notDetermined else { return }
        let waiting = completions
        completions = []
        manager?.delegate = nil
        manager = nil
        BluetoothAccessRequest.current = nil
        MainActor.assumeIsolated {
            for completion in waiting { completion(answer) }
        }
    }
}

/// Connected Bluetooth devices from IOBluetooth: name and class of device only.
public enum BluetoothDeviceReader {
    /// Main thread. Nil unless Bluetooth access is already allowed: IOBluetooth is not touched
    /// before that, so this can never be what makes macOS ask. Addresses are never read.
    @MainActor public static func read() -> [BluetoothDeviceInfo]? {
        guard BluetoothAccess.status == .allowed else { return nil }
        guard let paired = IOBluetoothDevice.pairedDevices() else { return [] }
        let raws = paired.prefix(64).compactMap { $0 as? IOBluetoothDevice }.map { device -> RawBluetoothDevice in
            RawBluetoothDevice(name: device.name, majorClass: device.deviceClassMajor,
                               minorClass: device.deviceClassMinor, isConnected: device.isConnected())
        }
        return BluetoothDeviceDecoder.decode(raws)
    }
}

// MARK: - All of them

/// One reading of USB devices, displays, audio devices and game controllers (no Bluetooth:
/// that needs a permission only the app asks for). For the command-line tool.
public enum PeripheralReader {
    public static func read() async -> PeripheralSnapshot {
        let usb = USBDeviceReader.read()
        let audio = AudioDeviceReader.read()
        let displays = await MainActor.run { DisplayReader.read() }
        let controllers = await MainActor.run { ControllerReader.read() }
        return PeripheralSnapshot(usb: usb, displays: displays, audio: audio, controllers: controllers)
    }
}
