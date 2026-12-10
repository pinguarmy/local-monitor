import Foundation
import CoreAudio
#if !DEVICE_STANDALONE
import XCTest
#endif
@testable import DeviceCore

/// The peripheral decoders with made-up values: USB registry entries, displays, audio devices,
/// controllers and Bluetooth classes. Names are allowed; identifiers never reach a result.
/// Every name below is invented.
final class PeripheralDecoderTests: XCTestCase {
    func testNamesAreCleanedAndBounded() {
        XCTAssertEqual(PeripheralName.clean("  Desk\n Keyboard\t"), "Desk Keyboard")
        XCTAssertEqual(PeripheralName.clean("A\u{0}B"), "A B")
        XCTAssertEqual(PeripheralName.clean("Jordan\u{2019}s Headphones"), "Jordan\u{2019}s Headphones")
        XCTAssertEqual(PeripheralName.clean("\u{1F3A7} Pods"), "\u{1F3A7} Pods")
        XCTAssertNil(PeripheralName.clean("   \n"))
        XCTAssertNil(PeripheralName.clean(42))
        XCTAssertNil(PeripheralName.clean(nil))
        XCTAssertEqual(PeripheralName.clean(String(repeating: "x", count: 100))?.count, PeripheralName.maximumLength)
        let spaced = PeripheralName.clean(String(repeating: "ab ", count: 40)) ?? ""
        XCTAssertEqual(spaced.count, PeripheralName.maximumLength)
        XCTAssertFalse(spaced.hasSuffix(" "))
    }

    func testUSBTreeOrderDepthAndBuiltInDevices() {
        let entries: [[String: Any]] = [
            ["kUSBProductString": "Wired Keyboard", "locationID": 0x0112_0000, "bDeviceClass": 0, "interfaces": [[3, 1]],
             "Device Speed": 1],
            ["kUSBProductString": "USB3 Hub", "kUSBVendorString": "Generic", "locationID": 0x0110_0000, "bDeviceClass": 9,
             "UsbLinkSpeed": 5_000_000_000, "portCurrentLimit": 3_000],
            ["USB Product Name": "Internal Camera", "locationID": 0x0120_0000, "Built-In": true],
            ["kUSBProductString": "Portable SSD", "locationID": 0x0111_0000, "interfaces": [[8, 80]], "USBSpeed": 5,
             "UsbPowerSinkAllocation": 896, "portCurrentLimit": 900],
            // Behind a built-in hub that is not listed: shown at the top level.
            ["kUSBProductString": "Behind Internal", "locationID": 0x0121_0000, "Device Speed": 2],
            ["kUSBProductString": "No Location"],
        ]
        let devices = USBDeviceDecoder.decode(entries)
        XCTAssertEqual(devices.map { $0.name }, ["USB3 Hub", "Portable SSD", "Wired Keyboard", "Behind Internal", "No Location"])
        XCTAssertEqual(devices.map { $0.depth }, [0, 1, 1, 0, 0])
        XCTAssertEqual(devices.map { $0.id }, ["usb-1", "usb-2", "usb-3", "usb-4", "usb-5"])
        XCTAssertEqual(devices.map { $0.kind }, [.hub, .storage, .keyboard, .other, .other])
        XCTAssertEqual(devices.map { $0.linkSpeedBitsPerSecond }, [5_000_000_000, 10_000_000_000, 12_000_000, 480_000_000, nil])
        XCTAssertEqual(devices.first?.vendor, "Generic")
        XCTAssertEqual(devices.first?.powerAvailableMilliamps, 3_000)
        XCTAssertNil(devices.first?.powerDrawMilliamps)
        XCTAssertEqual(devices[1].powerDrawMilliamps, 896)
        XCTAssertEqual(devices[1].powerAvailableMilliamps, 900)
        XCTAssertEqual(USBDeviceDecoder.ancestors(of: 0x0112_3000), [0x0112_0000, 0x0110_0000])
        XCTAssertEqual(USBDeviceDecoder.ancestors(of: 0x0110_0000), [])
        XCTAssertEqual(USBDeviceDecoder.ancestors(of: 0x1410_0000), [])
        XCTAssertTrue(USBDeviceDecoder.decode([]).isEmpty)
        // The older key names are read when the newer ones are missing.
        let legacy = USBDeviceDecoder.decode([["USB Vendor Name": "Maker", "USB Product Name": "Thing"]])
        XCTAssertEqual(legacy.first?.name, "Thing")
        XCTAssertEqual(legacy.first?.vendor, "Maker")
    }

    func testUSBSpeedPowerAndKind() {
        func speed(_ entry: [String: Any]) -> Int64? { USBDeviceDecoder.linkSpeed(entry) }
        XCTAssertEqual(speed(["UsbLinkSpeed": 480_000_000]), 480_000_000)
        XCTAssertEqual(speed(["UsbLinkSpeed": 40_000_000_000]), 40_000_000_000)
        // An implausible link speed falls back to the speed code.
        XCTAssertEqual(speed(["UsbLinkSpeed": 12, "USBSpeed": 3]), 480_000_000)
        XCTAssertEqual(speed(["USBSpeed": 1]), 12_000_000)
        XCTAssertEqual(speed(["USBSpeed": 2]), 1_500_000)
        XCTAssertEqual(speed(["USBSpeed": 4]), 5_000_000_000)
        XCTAssertEqual(speed(["USBSpeed": 6]), 20_000_000_000)
        XCTAssertEqual(speed(["Device Speed": 0]), 1_500_000)
        XCTAssertEqual(speed(["Device Speed": 3]), 5_000_000_000)
        XCTAssertEqual(speed(["Device Speed": 5]), 20_000_000_000)
        XCTAssertNil(speed(["USBSpeed": 7]))
        XCTAssertNil(speed(["USBSpeed": 0]))
        XCTAssertNil(speed(["UsbLinkSpeed": true]))
        XCTAssertNil(speed(["UsbLinkSpeed": "480 Mb/s"]))
        XCTAssertNil(speed([:]))
        let odd = USBDeviceDecoder.decode([["UsbPowerSinkAllocation": -5, "portCurrentLimit": 0]])
        XCTAssertNil(odd.first?.powerDrawMilliamps)
        XCTAssertNil(odd.first?.powerAvailableMilliamps)
        let zero = USBDeviceDecoder.decode([["UsbPowerSinkAllocation": 0, "portCurrentLimit": 500]])
        XCTAssertEqual(zero.first?.powerDrawMilliamps, 0)
        func kind(_ deviceClass: Int?, _ interfaces: [[Int]]) -> USBDeviceKind {
            USBDeviceDecoder.kind(deviceClass: deviceClass, interfaces: interfaces)
        }
        XCTAssertEqual(kind(9, []), .hub)
        XCTAssertEqual(kind(0, [[14, 0], [1, 0]]), .camera)
        XCTAssertEqual(kind(0, [[1, 0], [3, 0]]), .audio)
        XCTAssertEqual(kind(0, [[3, 1], [3, 2]]), .keyboard)
        XCTAssertEqual(kind(0, [[3, 2]]), .mouse)
        XCTAssertEqual(kind(0, [[3, 0]]), .inputDevice)
        XCTAssertEqual(kind(0, [[2, 0]]), .network)
        XCTAssertEqual(kind(0, [[10, 0]]), .network)
        XCTAssertEqual(kind(0, [[0xE0, 1]]), .wireless)
        XCTAssertEqual(kind(0, [[7, 2]]), .printer)
        XCTAssertEqual(kind(0xEF, [[8, 80]]), .storage)
        XCTAssertEqual(kind(8, []), .storage)
        XCTAssertEqual(kind(0xFF, []), .other)
        XCTAssertEqual(kind(nil, []), .other)
    }

    func testUSBReaderAllowlistNeverAsksForIdentifiers() throws {
        let asked = USBDeviceDecoder.registryKeys + [USBDeviceDecoder.portCurrentLimitKey, USBDeviceDecoder.interfaceClassKey,
                                                     USBDeviceDecoder.interfaceProtocolKey]
        for forbidden in ["USB Serial Number", "kUSBSerialNumberString", "UsbDeviceSignature", "kUSBContainerID",
                          "sessionID", "idVendor", "idProduct", "iSerialNumber", "USB Address", "kUSBAddress"] {
            XCTAssertFalse(asked.contains(forbidden))
        }
        // Whatever an entry holds besides the allowlist never reaches the result.
        let leaky: [String: Any] = [
            "kUSBProductString": "Drive", "USB Serial Number": "SERIAL-SENTINEL", "kUSBSerialNumberString": "SERIAL-SENTINEL",
            "UsbDeviceSignature": Data([1, 2, 3]), "kUSBContainerID": "CONTAINER-SENTINEL", "idVendor": 4_660,
            "locationID": 0x0110_0000
        ]
        let text = String(decoding: try JSONEncoder().encode(USBDeviceDecoder.decode([leaky])), as: UTF8.self)
        XCTAssertFalse(text.contains("SENTINEL"))
        XCTAssertFalse(text.contains("4660"))
        XCTAssertFalse(text.contains("17825792"))
        XCTAssertTrue(text.contains("Drive"))
    }

    func testDisplaysOrderSizesAndRefresh() {
        let external = RawDisplay(name: "27-inch Display", isBuiltIn: false, isMain: true, isMirror: false,
                                  pointWidth: 2560, pointHeight: 1440, pixelWidth: 5120, pixelHeight: 2880,
                                  modeRefreshHertz: 59.94, maximumFramesPerSecond: 60)
        let builtIn = RawDisplay(name: "Built-in Retina Display", isBuiltIn: true, isMain: false, isMirror: false,
                                 pointWidth: 1512, pointHeight: 982, pixelWidth: 3024, pixelHeight: 1964,
                                 modeRefreshHertz: 0, maximumFramesPerSecond: 120)
        let mirror = RawDisplay(name: nil, isBuiltIn: false, isMain: false, isMirror: true,
                                pointWidth: 1920, pointHeight: 1080, pixelWidth: 1920, pixelHeight: 1080,
                                modeRefreshHertz: 60, maximumFramesPerSecond: 0)
        let broken = RawDisplay(name: "Broken", isBuiltIn: false, isMain: false, isMirror: false,
                                pointWidth: 0, pointHeight: 1080, pixelWidth: 1920, pixelHeight: 1080,
                                modeRefreshHertz: 60, maximumFramesPerSecond: 60)
        let displays = DisplayDecoder.decode([mirror, external, broken, builtIn])
        XCTAssertEqual(displays.map { $0.name }, ["Built-in Retina Display", "27-inch Display", nil])
        XCTAssertEqual(displays.map { $0.id }, ["display-1", "display-2", "display-3"])
        XCTAssertEqual(displays.map { $0.refreshHertz }, [120, 59.94, 60])
        XCTAssertEqual(displays[1].pixelWidth, 5120)
        XCTAssertEqual(displays[0].pointWidth, 1512)
        XCTAssertTrue(displays[0].isBuiltIn && !displays[0].isMain && displays[1].isMain && displays[2].isMirror)
        XCTAssertNil(DisplayDecoder.refresh(mode: .nan, maximum: 0))
        XCTAssertNil(DisplayDecoder.refresh(mode: 0, maximum: 0))
        XCTAssertNil(DisplayDecoder.refresh(mode: 2_000, maximum: 0))
        XCTAssertEqual(DisplayDecoder.refresh(mode: 59.940_06, maximum: 0), 59.94)
        XCTAssertEqual(DisplayDecoder.refresh(mode: 0, maximum: 60), 60)
    }

    func testAudioTransportsChannelsAndDefaults() {
        let fourCC = AudioDeviceDecoder.fourCC
        XCTAssertEqual(fourCC("bltn"), UInt32(kAudioDeviceTransportTypeBuiltIn))
        XCTAssertEqual(fourCC("usb "), UInt32(kAudioDeviceTransportTypeUSB))
        XCTAssertEqual(fourCC("blue"), UInt32(kAudioDeviceTransportTypeBluetooth))
        XCTAssertEqual(fourCC("blea"), UInt32(kAudioDeviceTransportTypeBluetoothLE))
        XCTAssertEqual(fourCC("hdmi"), UInt32(kAudioDeviceTransportTypeHDMI))
        XCTAssertEqual(fourCC("dprt"), UInt32(kAudioDeviceTransportTypeDisplayPort))
        XCTAssertEqual(fourCC("airp"), UInt32(kAudioDeviceTransportTypeAirPlay))
        XCTAssertEqual(fourCC("virt"), UInt32(kAudioDeviceTransportTypeVirtual))
        XCTAssertEqual(fourCC("grup"), UInt32(kAudioDeviceTransportTypeAggregate))
        XCTAssertEqual(fourCC("thun"), UInt32(kAudioDeviceTransportTypeThunderbolt))
        XCTAssertEqual(fourCC("pci "), UInt32(kAudioDeviceTransportTypePCI))
        XCTAssertEqual(fourCC("1394"), UInt32(kAudioDeviceTransportTypeFireWire))
        XCTAssertEqual(fourCC("eavb"), UInt32(kAudioDeviceTransportTypeAVB))
        XCTAssertEqual(AudioDeviceDecoder.transport(UInt32(kAudioDeviceTransportTypeBluetooth)), .bluetooth)
        XCTAssertEqual(AudioDeviceDecoder.transport(fourCC("ccwl")), .continuity)
        XCTAssertEqual(AudioDeviceDecoder.transport(0), .unknown)
        XCTAssertEqual(AudioDeviceDecoder.transport(fourCC("zzzz")), .unknown)

        func device(_ name: String, _ transport: String, input: Int, output: Int, rate: Double = 48_000,
                    hidden: Bool = false, alive: Bool = true, defaultInput: Bool = false, defaultOutput: Bool = false) -> RawAudioDevice {
            RawAudioDevice(name: name, transport: fourCC(transport), inputChannels: input, outputChannels: output,
                           sampleRate: rate, isHidden: hidden, isAlive: alive, isDefaultInput: defaultInput,
                           isDefaultOutput: defaultOutput)
        }
        let devices = AudioDeviceDecoder.decode([
            device("Headset", "blue", input: 1, output: 2, rate: .nan),
            device("Hidden", "virt", input: 2, output: 2, hidden: true),
            device("Microphone", "bltn", input: 1, output: 0, rate: 44_100, defaultInput: true),
            device("Gone", "usb ", input: 0, output: 2, alive: false),
            device("Silent", "virt", input: 0, output: 0),
            device("Speakers", "bltn", input: 0, output: 2, defaultOutput: true),
        ])
        XCTAssertEqual(devices.map { $0.name }, ["Speakers", "Microphone", "Headset"])
        XCTAssertEqual(devices.map { $0.id }, ["audio-1", "audio-2", "audio-3"])
        XCTAssertEqual(devices.map { $0.transport }, [.builtIn, .builtIn, .bluetooth])
        XCTAssertEqual(devices.map { $0.sampleRateHertz }, [48_000, 44_100, nil])
        XCTAssertEqual(devices.map { $0.isDefaultOutput }, [true, false, false])
        XCTAssertEqual(devices.map { $0.isDefaultInput }, [false, true, false])
        XCTAssertTrue(devices[2].isInput && devices[2].isOutput && !devices[0].isInput && !devices[1].isOutput)
        // A default flag for a direction the device has no channels in is not kept.
        let odd = AudioDeviceDecoder.decode([device("Odd", "usb ", input: 0, output: 2, defaultInput: true)])
        XCTAssertEqual(odd.first?.isDefaultInput, false)
    }

    func testControllersBattery() {
        let controllers = ControllerDecoder.decode([
            RawController(name: "Wireless Controller", category: "DualSense", batteryLevel: 0.724, batteryState: 1),
            RawController(name: "Wired Pad", category: nil, batteryLevel: 0, batteryState: -1),
            RawController(name: nil, category: "Xbox One", batteryLevel: 1, batteryState: 2),
            RawController(name: "Broken", category: "  ", batteryLevel: 1.5, batteryState: 0),
            RawController(name: "Empty", category: nil, batteryLevel: 0, batteryState: 0),
        ])
        XCTAssertEqual(controllers.map { $0.batteryPercent }, [72, nil, 100, nil, 0])
        XCTAssertEqual(controllers.map { $0.batteryState }, [.charging, nil, .full, nil, .discharging])
        XCTAssertEqual(controllers.map { $0.name }, ["Wireless Controller", "Wired Pad", nil, "Broken", "Empty"])
        XCTAssertEqual(controllers.map { $0.category }, ["DualSense", nil, "Xbox One", nil, nil])
        XCTAssertEqual(controllers.map { $0.id }, ["controller-1", "controller-2", "controller-3", "controller-4", "controller-5"])
    }

    func testBluetoothClassOfDevice() {
        func kind(_ major: UInt32, _ minor: UInt32) -> BluetoothDeviceKind {
            BluetoothDeviceDecoder.kind(major: major, minor: minor)
        }
        XCTAssertEqual(kind(1, 3), .computer)
        XCTAssertEqual(kind(2, 3), .phone)
        XCTAssertEqual(kind(4, 1), .headset)
        XCTAssertEqual(kind(4, 2), .headset)
        XCTAssertEqual(kind(4, 6), .headphones)
        XCTAssertEqual(kind(4, 5), .speaker)
        XCTAssertEqual(kind(4, 7), .speaker)
        XCTAssertEqual(kind(4, 4), .audio)
        XCTAssertEqual(kind(5, 0x10), .keyboard)
        XCTAssertEqual(kind(5, 0x20), .pointer)
        XCTAssertEqual(kind(5, 0x30), .keyboard)
        XCTAssertEqual(kind(5, 0x02), .gameController)
        XCTAssertEqual(kind(5, 0x01), .gameController)
        XCTAssertEqual(kind(5, 0x00), .other)
        XCTAssertEqual(kind(6, 0), .imaging)
        XCTAssertEqual(kind(7, 0), .wearable)
        XCTAssertEqual(kind(8, 0), .toy)
        XCTAssertEqual(kind(9, 0), .health)
        XCTAssertEqual(kind(0, 0), .other)
        XCTAssertEqual(kind(31, 0), .other)
        let devices = BluetoothDeviceDecoder.decode([
            RawBluetoothDevice(name: "Desk Keyboard", majorClass: 5, minorClass: 0x10, isConnected: true),
            RawBluetoothDevice(name: "Away", majorClass: 4, minorClass: 6, isConnected: false),
            RawBluetoothDevice(name: "Trackpad", majorClass: 5, minorClass: 0x20, isConnected: true),
        ])
        XCTAssertEqual(devices, [BluetoothDeviceInfo(id: "bluetooth-1", name: "Desk Keyboard", kind: .keyboard),
                                 BluetoothDeviceInfo(id: "bluetooth-2", name: "Trackpad", kind: .pointer)])
    }

    /// Names are shown unless hidden; `hidingNames()` removes every one and keeps the rest.
    func testHidingNamesRemovesEveryName() throws {
        let usb = USBDeviceInfo(id: "usb-1", name: "Drive", vendor: "Maker", kind: .storage, linkSpeedBitsPerSecond: 480_000_000)
        let display = DisplayInfo(id: "display-1", name: "Studio Screen", isBuiltIn: false, pointWidth: 1, pointHeight: 1,
                                  pixelWidth: 2, pixelHeight: 2, refreshHertz: 60)
        let audio = AudioDeviceInfo(id: "audio-1", name: "Jordan\u{2019}s Headset", transport: .bluetooth, inputChannels: 1)
        let controller = ControllerInfo(id: "controller-1", name: "Pad", category: "DualSense", batteryPercent: 50)
        let snapshot = PeripheralSnapshot(capturedAt: Date(timeIntervalSince1970: 1_700_000_000), usb: [usb],
                                          displays: [display], audio: [audio], controllers: [controller])
        let shown = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        XCTAssertTrue(shown.contains("Studio Screen") && shown.contains("Drive") && shown.contains("Maker"))
        let hidden = snapshot.hidingNames()
        let text = String(decoding: try JSONEncoder().encode(hidden), as: UTF8.self)
        for name in ["Drive", "Maker", "Studio Screen", "Jordan", "\"Pad\""] {
            XCTAssertFalse(text.contains(name))
        }
        XCTAssertEqual(hidden.usb?.first?.kind, .storage)
        XCTAssertEqual(hidden.usb?.first?.linkSpeedBitsPerSecond, 480_000_000)
        XCTAssertEqual(hidden.displays?.first?.refreshHertz, 60)
        XCTAssertEqual(hidden.audio?.first?.transport, .bluetooth)
        XCTAssertEqual(hidden.controllers?.first?.category, "DualSense")
        XCTAssertEqual(hidden.controllers?.first?.batteryPercent, 50)
        let keyboard = BluetoothDeviceInfo(id: "bluetooth-1", name: "Desk Keyboard", kind: .keyboard)
        XCTAssertNil(keyboard.hidingNames().name)
        XCTAssertEqual(keyboard.hidingNames().kind, .keyboard)
        XCTAssertEqual(try JSONDecoder().decode(PeripheralSnapshot.self, from: JSONEncoder().encode(snapshot)), snapshot)
        // A list that was not read is not encoded; one that found nothing is.
        let partial = PeripheralSnapshot(capturedAt: Date(timeIntervalSince1970: 0), usb: [])
        let partialText = String(decoding: try JSONEncoder().encode(partial), as: UTF8.self)
        XCTAssertTrue(partialText.contains(#""usb":[]"#))
        XCTAssertFalse(partialText.contains("displays"))
    }
}
