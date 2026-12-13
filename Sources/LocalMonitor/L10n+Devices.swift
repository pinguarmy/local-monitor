import Foundation
import DeviceCore

// The Devices tab's strings for its sections beyond iPhone and iPad: Bluetooth, USB, displays,
// audio and controllers, the names switch, and the kinds that stand in for hidden names.
extension L10n {
    // MARK: Sections

    static var phoneSection: String { tr(en: "iPhone & iPad", zh: "iPhone 与 iPad") }
    static var displaysSection: String { tr(en: "Displays", zh: "显示器") }
    static var audioSection: String { tr(en: "Audio", zh: "音频") }
    static var controllersSection: String { tr(en: "Controllers", zh: "游戏手柄") }
    static func deviceCount(_ count: Int) -> String {
        tr(en: count == 1 ? "1 device" : "\(count) devices", zh: "\(count) 个设备")
    }
    static func displayCount(_ count: Int) -> String {
        tr(en: count == 1 ? "1 display" : "\(count) displays", zh: "\(count) 台显示器")
    }

    // MARK: Empty state and note

    static var noDevicesFound: String { tr(en: "No devices found", zh: "未找到设备") }
    static var noDevicesFoundDetail: String {
        tr(en: "iPhone and iPad (by cable or on the same Wi-Fi), Bluetooth accessories, USB devices, displays, audio devices and game controllers appear here.",
           zh: "iPhone 与 iPad（数据线或同一 Wi-Fi）、蓝牙配件、USB 设备、显示器、音频设备和游戏手柄会显示在这里。")
    }
    static var peripheralNote: String {
        tr(en: "Names can be hidden in the ⋯ menu; serial numbers and addresses are never read.",
           zh: "可在 ⋯ 菜单中隐藏名称；从不读取序列号和地址。")
    }

    // MARK: Names

    static var hideDeviceNames: String { tr(en: "Hide Device Names", zh: "隐藏设备名称") }

    // MARK: iPhone and iPad

    static func transportBadge(_ transport: DeviceTransport) -> String {
        switch transport {
        case .usb: return "USB"
        case .wifi: return "Wi-Fi"
        }
    }

    // MARK: Bluetooth

    static var showAllBluetooth: String { tr(en: "Show all Bluetooth devices", zh: "显示所有蓝牙设备") }
    static var bluetoothOffHint: String {
        tr(en: "Turn on “Show all Bluetooth devices” to list every connected one. macOS asks for Bluetooth access once.",
           zh: "打开“显示所有蓝牙设备”可列出全部已连接的设备。macOS 会请求一次蓝牙权限。")
    }
    static var bluetoothDenied: String {
        tr(en: "Bluetooth access is off for Local Monitor. Turn it on in System Settings › Privacy & Security › Bluetooth.",
           zh: "本机监控的蓝牙权限已关闭。请在“系统设置 › 隐私与安全性 › 蓝牙”中打开。")
    }
    static var bluetoothNotAsked: String {
        tr(en: "Bluetooth access hasn’t been allowed yet. Turn the switch off and on to ask.",
           zh: "尚未允许蓝牙权限。关闭再打开开关即可请求。")
    }
    static var bluetoothRequesting: String { tr(en: "Waiting for Bluetooth access…", zh: "正在等待蓝牙权限…") }
    static var bluetoothUnavailable: String {
        tr(en: "Bluetooth devices can’t be listed on this Mac.", zh: "这台 Mac 无法列出蓝牙设备。")
    }
    static var bluetoothNoneConnected: String { tr(en: "No Bluetooth device is connected.", zh: "没有已连接的蓝牙设备。") }

    static func bluetoothKind(_ kind: BluetoothDeviceKind) -> String {
        switch kind {
        case .computer: return tr(en: "Computer", zh: "电脑")
        case .phone: return tr(en: "Phone", zh: "手机")
        case .headphones: return tr(en: "Headphones", zh: "耳机")
        case .headset: return tr(en: "Headset", zh: "耳麦")
        case .speaker: return tr(en: "Speaker", zh: "扬声器")
        case .audio: return tr(en: "Audio device", zh: "音频设备")
        case .keyboard: return tr(en: "Keyboard", zh: "键盘")
        case .pointer: return tr(en: "Pointing device", zh: "指针设备")
        case .gameController: return tr(en: "Game controller", zh: "游戏手柄")
        case .imaging: return tr(en: "Imaging device", zh: "影像设备")
        case .wearable: return tr(en: "Wearable", zh: "可穿戴设备")
        case .toy: return tr(en: "Toy", zh: "玩具")
        case .health: return tr(en: "Health device", zh: "健康设备")
        case .other: return tr(en: "Bluetooth device", zh: "蓝牙设备")
        }
    }

    // MARK: USB

    static func usbKind(_ kind: USBDeviceKind) -> String {
        switch kind {
        case .hub: return tr(en: "USB hub", zh: "USB 集线器")
        case .storage: return tr(en: "Storage", zh: "存储设备")
        case .camera: return tr(en: "Camera", zh: "摄像头")
        case .audio: return tr(en: "Audio device", zh: "音频设备")
        case .printer: return tr(en: "Printer", zh: "打印机")
        case .keyboard: return tr(en: "Keyboard", zh: "键盘")
        case .mouse: return tr(en: "Mouse", zh: "鼠标")
        case .inputDevice: return tr(en: "Input device", zh: "输入设备")
        case .network: return tr(en: "Network adapter", zh: "网络适配器")
        case .wireless: return tr(en: "Wireless adapter", zh: "无线适配器")
        case .other: return tr(en: "USB device", zh: "USB 设备")
        }
    }
    /// The key before a device's bus current ("bus 100 / 900 mA", "用电 100 / 900 mA").
    static var busCurrentKey: String { tr(en: "bus", zh: "用电") }
    /// The key before a port's current limit when the draw is not published ("max 900 mA").
    static var busLimitKey: String { tr(en: "max", zh: "上限") }

    // MARK: Displays

    static var builtInDisplay: String { tr(en: "Built-in display", zh: "内建显示器") }
    static var externalDisplay: String { tr(en: "External display", zh: "外接显示器") }
    static var mainDisplayTag: String { tr(en: "main", zh: "主显示器") }
    static var mirrorDisplayTag: String { tr(en: "mirror", zh: "镜像") }

    // MARK: Audio

    static var audioOutputKind: String { tr(en: "Audio output", zh: "音频输出") }
    static var audioInputKind: String { tr(en: "Audio input", zh: "音频输入") }
    static var audioDeviceKind: String { tr(en: "Audio device", zh: "音频设备") }
    static var audioOutput: String { tr(en: "output", zh: "输出") }
    static var audioInput: String { tr(en: "input", zh: "输入") }
    static var audioDefaultKey: String { tr(en: "default", zh: "默认") }
    /// The transport of an audio device, after its name; nil when unknown.
    static func audioTransport(_ transport: AudioTransport) -> String? {
        switch transport {
        case .builtIn: return tr(en: "built-in", zh: "内建")
        case .usb: return "USB"
        case .bluetooth, .bluetoothLE: return tr(en: "Bluetooth", zh: "蓝牙")
        case .hdmi: return "HDMI"
        case .displayPort: return "DisplayPort"
        case .airPlay: return "AirPlay"
        case .thunderbolt: return tr(en: "Thunderbolt", zh: "雷雳")
        case .pci: return "PCI"
        case .fireWire: return "FireWire"
        case .avb: return "AVB"
        case .virtual: return tr(en: "virtual", zh: "虚拟")
        case .aggregate: return tr(en: "aggregate", zh: "聚合")
        case .continuity: return tr(en: "Continuity", zh: "连续互通")
        case .unknown: return nil
        }
    }

    // MARK: Controllers

    static var gameControllerKind: String { tr(en: "Game controller", zh: "游戏手柄") }
    /// The words of the Mac and of iPhone and iPad (`L10n.batteryCharging`, `chargingState`).
    static var controllerCharging: String { tr(en: "Charging", zh: "正在充电") }
    static var controllerFull: String { tr(en: "Charged", zh: "已充满") }
}
