import Foundation
import DeviceCore

// The Devices tab's peripherals for `--preview-fixture`: every section filled, with neutral
// names only. Each value is built on its own line: some compilers' type checkers give up on
// long nested literals.
extension PreviewFixtures {
    /// USB, displays, audio, a controller and the Bluetooth list, as the sampler publishes them.
    static var peripherals: PeripheralReadings {
        let snapshot: PeripheralSnapshot = PeripheralSnapshot(usb: usbDevices, displays: displays, audio: audioDevices,
                                                              controllers: controllers)
        return PeripheralReadings(snapshot: snapshot, bluetooth: .listed(bluetoothDevices))
    }

    /// A 5 Gb/s hub with a drive and a keyboard behind it.
    static var usbDevices: [USBDeviceInfo] {
        let hub: USBDeviceInfo = USBDeviceInfo(id: "usb-1", name: "USB3 Hub", vendor: "Generic", kind: .hub, depth: 0,
                                               linkSpeedBitsPerSecond: 5_000_000_000, powerAvailableMilliamps: 3_000)
        let drive: USBDeviceInfo = USBDeviceInfo(id: "usb-2", name: "Portable SSD", vendor: "Generic", kind: .storage,
                                                 depth: 1, linkSpeedBitsPerSecond: 10_000_000_000,
                                                 powerDrawMilliamps: 896, powerAvailableMilliamps: 900)
        let keyboard: USBDeviceInfo = USBDeviceInfo(id: "usb-3", name: "Wired Keyboard", kind: .keyboard, depth: 1,
                                                    linkSpeedBitsPerSecond: 12_000_000, powerDrawMilliamps: 100,
                                                    powerAvailableMilliamps: 500)
        return [hub, drive, keyboard]
    }

    /// The built-in display and a 5K external one. macOS names its built-in devices in the
    /// system's language; the fixture does the same in the app's.
    static var displays: [DisplayInfo] {
        let builtInName: String = L10n.tr(en: "Built-in Retina Display", zh: "内建视网膜显示器")
        let builtIn: DisplayInfo = DisplayInfo(id: "display-1", name: builtInName, isBuiltIn: true, isMain: true,
                                               pointWidth: 1470, pointHeight: 956, pixelWidth: 2940, pixelHeight: 1912,
                                               refreshHertz: 60)
        let external: DisplayInfo = DisplayInfo(id: "display-2", name: "27-inch Display", isBuiltIn: false,
                                                pointWidth: 2560, pointHeight: 1440, pixelWidth: 5120, pixelHeight: 2880,
                                                refreshHertz: 60)
        return [builtIn, external]
    }

    /// The built-in speakers and microphone (the defaults), the display's speakers and earbuds.
    static var audioDevices: [AudioDeviceInfo] {
        let speakerName: String = L10n.tr(en: "MacBook Air Speakers", zh: "MacBook Air扬声器")
        let microphoneName: String = L10n.tr(en: "MacBook Air Microphone", zh: "MacBook Air麦克风")
        let speakers: AudioDeviceInfo = AudioDeviceInfo(id: "audio-1", name: speakerName, transport: .builtIn,
                                                        outputChannels: 2, sampleRateHertz: 48_000, isDefaultOutput: true)
        let microphone: AudioDeviceInfo = AudioDeviceInfo(id: "audio-2", name: microphoneName, transport: .builtIn,
                                                          inputChannels: 1, sampleRateHertz: 48_000, isDefaultInput: true)
        let display: AudioDeviceInfo = AudioDeviceInfo(id: "audio-3", name: "27-inch Display Audio", transport: .usb,
                                                       outputChannels: 2, sampleRateHertz: 48_000)
        // On a call: running, so "in use".
        let earbuds: AudioDeviceInfo = AudioDeviceInfo(id: "audio-4", name: "Travel Earbuds", transport: .bluetooth,
                                                       inputChannels: 1, outputChannels: 2, sampleRateHertz: 24_000,
                                                       isRunning: true)
        return [speakers, microphone, display, earbuds]
    }

    /// A controller charging at 72 %.
    static var controllers: [ControllerInfo] {
        [ControllerInfo(id: "controller-1", name: "Wireless Controller", category: "DualSense", batteryPercent: 72,
                        batteryState: .charging)]
    }

    /// Connected Bluetooth devices: two of them are accessories with batteries (same names).
    static var bluetoothDevices: [BluetoothDeviceInfo] {
        let keyboard: BluetoothDeviceInfo = BluetoothDeviceInfo(id: "bluetooth-1", name: "Desk Keyboard", kind: .keyboard)
        let trackpad: BluetoothDeviceInfo = BluetoothDeviceInfo(id: "bluetooth-2", name: "Trackpad", kind: .pointer)
        let earbuds: BluetoothDeviceInfo = BluetoothDeviceInfo(id: "bluetooth-3", name: "Travel Earbuds", kind: .headphones)
        let speaker: BluetoothDeviceInfo = BluetoothDeviceInfo(id: "bluetooth-4", name: "Kitchen Speaker", kind: .speaker)
        return [keyboard, trackpad, earbuds, speaker]
    }
}
