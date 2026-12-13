import Foundation
import SystemCore
import DeviceCore

/// The two UI languages. English is the default; anything starting with "zh" selects Simplified Chinese.
enum AppLanguage: String, CaseIterable {
    case english = "en"
    case simplifiedChinese = "zh-Hans"

    /// Maps a localization or language code ("en", "en-GB", "zh-Hans", "zh_CN", ...) to a UI language.
    static func matching(_ code: String) -> AppLanguage {
        code.lowercased().hasPrefix("zh") ? .simplifiedChinese : .english
    }

    /// Pure resolution rule: an explicit `--language <code>` argument wins,
    /// otherwise the first preferred localization decides.
    static func resolve(arguments: [String], preferredLocalizations: [String]) -> AppLanguage {
        if let index = arguments.firstIndex(of: "--language"), arguments.indices.contains(index + 1) {
            return matching(arguments[index + 1])
        }
        guard let first = preferredLocalizations.first else { return .english }
        return matching(first)
    }

    /// Resolved once at first use of `L10n.language`.
    /// A bundle without declared localizations (bare test binary, `swift run`) has no meaningful
    /// `preferredLocalizations`, so the user's language preferences are matched against the
    /// supported list directly in that case.
    static func launchDefault() -> AppLanguage {
        let bundle = Bundle.main
        let declared = bundle.localizations.contains { $0.lowercased().hasPrefix("zh") }
        let preferred = declared
            ? bundle.preferredLocalizations
            : Bundle.preferredLocalizations(from: AppLanguage.allCases.map { $0.rawValue })
        return resolve(arguments: CommandLine.arguments, preferredLocalizations: preferred)
    }
}

/// Typed UI string catalog. Every entry goes through `tr(en:zh:)`, so a missing translation
/// is a compile error. Views, AppDelegate and the display rules never inline user-facing text.
enum L10n {
    /// Overridable by tests and by the `--language` launch argument (read in `launchDefault()`).
    static var language: AppLanguage = AppLanguage.launchDefault()

    static func tr(en: String, zh: String) -> String {
        switch language {
        case .english: return en
        case .simplifiedChinese: return zh
        }
    }

    // MARK: App and panel chrome

    static var appName: String { tr(en: "Local Monitor", zh: "本机监控") }
    /// The product name in the panel header: "Local Monitor" in every language, as the
    /// mockups show it. The spoken sentences keep the localised `appName`.
    static let productName = "Local Monitor"
    static var panelBadge: String { tr(en: "local · read-only", zh: "本地 · 只读") }
    static var refresh: String { tr(en: "Refresh", zh: "刷新") }
    static var pin: String { tr(en: "Pin", zh: "固定") }
    static var quit: String { tr(en: "Quit", zh: "退出") }
    static var moreMenu: String { tr(en: "More", zh: "更多") }
    static var launchAtLogin: String { tr(en: "Launch at Login", zh: "登录时启动") }
    static func version(_ version: String) -> String {
        tr(en: "Version \(version)", zh: "版本 \(version)")
    }
    static func pageLabel(_ page: MonitorPage) -> String {
        switch page {
        case .system: return tr(en: "System", zh: "系统")
        case .memory: return tr(en: "Memory", zh: "内存")
        case .power: return tr(en: "Power", zh: "电源")
        case .devices: return tr(en: "Devices", zh: "设备")
        }
    }
    static func live(seconds: Int) -> String { tr(en: "live · \(seconds) s", zh: "实时 · \(seconds) 秒") }
    static var livePaused: String { tr(en: "paused", zh: "已暂停") }
    static var copy: String { tr(en: "Copy", zh: "拷贝") }
    static func copied(_ text: String) -> String { tr(en: "copied · \(text)", zh: "已拷贝 · \(text)") }
    static var copyMachineSummary: String { tr(en: "Click to copy a machine summary", zh: "点按拷贝本机概要") }
    static func coreCount(_ count: Int) -> String { tr(en: "\(count) cores", zh: "\(count) 核") }
    static func updated(_ time: String) -> String { tr(en: "updated \(time)", zh: "更新于 \(time)") }
    static var sentenceGap: String { tr(en: " ", zh: "") }

    // MARK: Status item

    static var chargingIndicator: String { tr(en: "Charging", zh: "正在充电") }
    static func statusItemToolTip(status: String, percentage: String?) -> String {
        guard let percentage else { return "\(appName) · \(status)" }
        return "\(appName) · \(status) · \(percentage)"
    }
    static func statusItemAccessibilityValue(status: String, percentage: String?) -> String {
        guard let percentage else { return status }
        return tr(en: "\(percentage), \(status)", zh: "\(percentage)，\(status)")
    }
    static func statusItemCPUToolTip(percentage: String?) -> String {
        guard let percentage else { return tr(en: "\(appName) · CPU usage · measuring…", zh: "\(appName) · CPU 使用率 · 测量中…") }
        return tr(en: "\(appName) · CPU usage \(percentage)", zh: "\(appName) · CPU 使用率 \(percentage)")
    }
    static func statusItemCPUAccessibilityValue(percentage: String?) -> String {
        guard let percentage else { return tr(en: "CPU usage, measuring", zh: "CPU 使用率，测量中") }
        return tr(en: "CPU usage \(percentage)", zh: "CPU 使用率 \(percentage)")
    }
    static func statusItemMemoryToolTip(percentage: String?) -> String {
        guard let percentage else { return tr(en: "\(appName) · Memory used · measuring…", zh: "\(appName) · 内存已用 · 测量中…") }
        return tr(en: "\(appName) · Memory used \(percentage)", zh: "\(appName) · 内存已用 \(percentage)")
    }
    static func statusItemMemoryAccessibilityValue(percentage: String?) -> String {
        guard let percentage else { return tr(en: "Memory used, measuring", zh: "内存已用，测量中") }
        return tr(en: "Memory used \(percentage)", zh: "内存已用 \(percentage)")
    }
    /// CPU and memory style: "CPU 23%, memory 71%"; a part not read yet says so.
    static func statusItemCPUMemory(cpu: String?, memory: String?) -> String {
        let measuring = tr(en: "measuring", zh: "测量中")
        return tr(en: "CPU \(cpu ?? measuring), memory \(memory ?? measuring)",
                  zh: "CPU \(cpu ?? measuring)，内存 \(memory ?? measuring)")
    }
    /// Network style: "Download 2.4 MB/s, upload 184 KB/s", in the order of the icon's rows.
    static func statusItemNetwork(upload: String?, download: String?) -> String {
        guard let upload, let download else { return tr(en: "Network rates, measuring", zh: "网络速率，测量中") }
        return tr(en: "Download \(download)B/s, upload \(upload)B/s", zh: "下载 \(download)B/s，上传 \(upload)B/s")
    }

    // MARK: Menu bar choice ("more" menu)

    static var menuBarShows: String { tr(en: "Menu Bar Shows", zh: "菜单栏显示") }
    static func menuBarMetric(_ metric: MenuBarMetric) -> String {
        switch metric {
        case .battery: return tr(en: "Battery", zh: "电池")
        case .cpu: return tr(en: "CPU Usage", zh: "CPU 使用率")
        case .cpuGraph: return tr(en: "CPU Graph", zh: "CPU 曲线")
        case .cores: return tr(en: "CPU Cores", zh: "CPU 各核心")
        case .memory: return tr(en: "Memory Usage", zh: "内存使用率")
        case .cpuMemory: return tr(en: "CPU and Memory", zh: "CPU 与内存")
        case .network: return tr(en: "Network Rates", zh: "网络速率")
        case .iconOnly: return tr(en: "Icon Only", zh: "仅图标")
        case .gpu: return tr(en: "GPU Usage", zh: "GPU 使用率")
        }
    }

    // MARK: System tab

    static var sampling: String { tr(en: "Sampling…", zh: "采样中…") }
    /// Before the first sample: the panel that shows this is open, so the first read is on its way.
    static var systemNotSampled: String { reading }
    static var cpuSection: String { "CPU" }
    static var memorySection: String { tr(en: "Memory", zh: "内存") }
    static var networkSection: String { tr(en: "Network", zh: "网络") }
    static var gpuSection: String { "GPU" }
    static var diskSection: String { tr(en: "Disk", zh: "磁盘") }
    static var cpuUsageChart: String { tr(en: "CPU usage", zh: "CPU 使用率") }
    static var showMemoryTab: String { tr(en: "Shows the Memory tab", zh: "打开内存页") }
    /// "load 1·5·15 m" for the windows that were read.
    static func loadKey(windows: [String]) -> String {
        let list = windows.joined(separator: "·")
        return tr(en: "load \(list) m", zh: "负载 \(list) 分钟")
    }
    static var pressureKey: String { tr(en: "pressure", zh: "压力") }
    static func memoryPressureLevel(_ pressure: MemoryPressure) -> String {
        switch pressure {
        case .normal: return tr(en: "normal", zh: "正常")
        case .warning: return tr(en: "elevated", zh: "紧张")
        case .critical: return tr(en: "critical", zh: "危急")
        case .unknown: return tr(en: "unknown", zh: "未知")
        }
    }
    static func interfaceKind(_ kind: NetworkInterfaceKind) -> String {
        switch kind {
        case .wifi: return "Wi-Fi"
        case .ethernet: return tr(en: "Ethernet", zh: "以太网")
        case .other: return tr(en: "Other", zh: "其他")
        }
    }
    /// Before the bytes an interface moved since the Mac started: "since boot ↓ 1.84 GB".
    static var totalKey: String { tr(en: "since boot", zh: "开机以来") }
    static var channelKey: String { tr(en: "ch", zh: "信道") }
    static func gpuCores(_ count: Int) -> String { tr(en: "\(count)-core GPU", zh: "\(count) 核 GPU") }
    static var rootVolume: String { tr(en: "Startup disk", zh: "启动磁盘") }
    static var readKey: String { tr(en: "read", zh: "读") }
    static var writeKey: String { tr(en: "write", zh: "写") }
    static var thermalTile: String { tr(en: "Thermal", zh: "热状态") }
    static var socTemperatureTile: String { tr(en: "SoC", zh: "芯片") }
    static var ssdTemperatureTile: String { "SSD" }
    static var socAndSSDTile: String { tr(en: "SoC · SSD", zh: "芯片 · SSD") }
    /// Low Power Mode, as macOS names it in Chinese; the English tile has room for two words only.
    static var lowPowerTile: String { tr(en: "Low Power", zh: "低电量模式") }
    static var uptimeTile: String { tr(en: "Uptime", zh: "运行时间") }
    /// The units of an uptime reading: "5d 02h 47m", "5天02时47分". A Chinese unit is as wide as
    /// two digits, so the Chinese reading has no spaces, and from ten days on no minutes:
    /// otherwise it would not fit the last of four tiles (84 pt).
    static var uptimeDays: String { tr(en: "d ", zh: "天") }
    static var uptimeHours: String { tr(en: "h ", zh: "时") }
    static var uptimeMinutes: String { tr(en: "m", zh: "分") }
    static func uptimeShowsMinutes(days: Int) -> Bool { language == .english || days < 10 }
    static func thermalLevel(_ state: ThermalState) -> String {
        switch state {
        case .nominal: return tr(en: "Nominal", zh: "正常")
        case .fair: return tr(en: "Fair", zh: "偏高")
        case .serious: return tr(en: "Serious", zh: "严重")
        case .critical: return tr(en: "Critical", zh: "危急")
        case .unknown: return tr(en: "Unknown", zh: "未知")
        }
    }
    static func onOff(_ on: Bool) -> String {
        on ? tr(en: "On", zh: "已开启") : tr(en: "Off", zh: "已关闭")
    }

    // MARK: Memory tab

    static var memoryUsedSection: String { tr(en: "Memory used", zh: "内存已用") }
    static var memoryUsedLabel: String { tr(en: "Memory used", zh: "内存已用") }
    static var memoryUsedChart: String { tr(en: "Memory used", zh: "内存已用") }
    static func ofTotal(_ total: String, percent: String) -> String {
        tr(en: "of \(total) · \(percent)", zh: "共 \(total) · \(percent)")
    }
    static var swapKey: String { tr(en: "swap", zh: "交换") }
    /// The key of a group of activity rates ("swap in 0.4/s out 1.2/s"). In Chinese the rates'
    /// own keys already say it ("换入 0.4/s 换出 1.2/s"), so the group has none.
    static func activityGroupKey(_ key: String) -> String? { language == .english ? key : nil }
    static var compressKey: String { tr(en: "compress", zh: "压缩") }
    /// The rate of compressions after the ratio: "compression 2.1× · 40 pages/s".
    static func pagesPerSecond(_ count: String) -> String { tr(en: "\(count) pages/s", zh: "\(count) 页/秒") }
    static func gpuMemoryInUse(_ amount: String) -> String { tr(en: "\(amount) in use", zh: "已用 \(amount)") }
    static var compressionKey: String { tr(en: "compression", zh: "压缩比") }
    static var pagesKey: String { tr(en: "pages", zh: "分页") }
    static var swapInKey: String { tr(en: "in", zh: "换入") }
    static var swapOutKey: String { tr(en: "out", zh: "换出") }
    static var pageInKey: String { tr(en: "in", zh: "页入") }
    static var pageOutKey: String { tr(en: "out", zh: "页出") }
    static var byKindSection: String { tr(en: "By kind", zh: "按类型") }
    static var byKindNote: String { tr(en: "GB · what the kernel says", zh: "GB · 内核统计") }
    static var byAppSection: String { tr(en: "By app", zh: "按应用") }
    /// The bucket row of apps and processes together (helpers, daemons, command-line tools), in
    /// the table and the map; `DSStrings.otherApps` says the same. Short in English: the row
    /// adds "· 370 more" and the name column is about 190 pt next to the number columns.
    static var otherProcesses: String { tr(en: "Others", zh: "其他进程") }
    static var footprintKey: String { tr(en: "footprint", zh: "占用合计") }
    static var copyName: String { tr(en: "Copy Name", zh: "拷贝名称") }
    static var copyPIDs: String { tr(en: "Copy PIDs", zh: "拷贝进程号") }
    static var openActivityMonitor: String { tr(en: "Open Activity Monitor", zh: "打开活动监视器") }

    // MARK: Power tab

    static var batterySection: String { tr(en: "Battery", zh: "电池") }
    static var powerFlowSection: String { tr(en: "Power flow", zh: "电源流向") }
    static var batteryPowerSection: String { tr(en: "Battery power", zh: "电池功率") }
    static var healthSection: String { tr(en: "Health", zh: "健康") }
    static var electricalSection: String { tr(en: "Electrical", zh: "电气参数") }
    /// "48 min to full", "48 分钟后充满"; the time comes from `MonitorFormat.duration(minutes:)`.
    static func toFull(_ time: String) -> String { tr(en: "\(time) to full", zh: "\(time)后充满") }
    /// "12 h 34 min left", "还剩 12 小时 34 分钟".
    static func timeLeft(_ time: String) -> String { tr(en: "\(time) left", zh: "还剩 \(time)") }
    static func windowMinutes(_ minutes: Int) -> String { tr(en: "\(minutes) min", zh: "\(minutes) 分钟") }
    static func windowHours(_ hours: Int) -> String { tr(en: "\(hours) h", zh: "\(hours) 小时") }
    static func timeAgo(_ window: String) -> String { "\(DSStrings.minus)\(window)" }
    static func lastMinutes(_ minutes: Int) -> String { tr(en: "last \(minutes) minutes", zh: "最近 \(minutes) 分钟") }
    static func lastWindow(_ window: String) -> String { tr(en: "last \(window)", zh: "最近 \(window)") }
    static var nowKey: String { tr(en: "now", zh: "当前") }
    static var capacityRatioKey: String { tr(en: "capacity ratio", zh: "容量比") }
    /// System Settings' Maximum Capacity.
    static var maxCapacityKey: String { tr(en: "max capacity", zh: "最大容量") }
    static var conditionKey: String { tr(en: "condition", zh: "状态") }
    static var cyclesTile: String { tr(en: "Cycles", zh: "循环次数") }
    static var fullChargeTile: String { tr(en: "Full charge", zh: "满充容量") }
    static var designTile: String { tr(en: "Design", zh: "设计容量") }
    static var temperatureTile: String { tr(en: "Temperature", zh: "温度") }
    static var voltageTile: String { tr(en: "Voltage", zh: "电压") }
    static var currentTile: String { tr(en: "Current", zh: "电流") }
    static var powerTile: String { tr(en: "Power", zh: "功率") }

    static var batteryReadFailed: String { tr(en: "Couldn't read battery data", zh: "电池数据读取失败") }
    static var batteryAbsent: String { tr(en: "No internal battery", zh: "未检测到内置电池") }
    /// One charging vocabulary for the Mac, iPhone and iPad, and controllers: Charging,
    /// Not charging, Charged (`chargingState`, `controllerCharging`, `controllerFull`).
    static var batteryCharging: String { tr(en: "Charging", zh: "正在充电") }
    static var batteryCharged: String { tr(en: "Charged", zh: "已充满") }
    static var batteryPluggedInNotCharging: String { tr(en: "Plugged in · not charging", zh: "已接电 · 未充电") }
    static var batteryPluggedInDischarging: String { tr(en: "Plugged in · discharging", zh: "已接电 · 正在放电") }
    static var batteryPluggedInUnknown: String { tr(en: "Plugged in", zh: "已接电") }
    static var batteryOnBattery: String { tr(en: "On battery", zh: "使用电池") }
    static var batteryPowerUnknown: String { tr(en: "Power source unknown", zh: "电源状态未知") }
    /// Statement titles are sentences, like every other statement of the panel. The title of
    /// a Mac without a battery says it all; it has no second line.
    static var batteryAbsentTitle: String { batteryAbsent }
    static var batteryUnknownTitle: String { batteryReadFailed }
    static var batteryUnknownMessage: String { tr(en: "Press ⌘R to try again.", zh: "请按 ⌘R 重试。") }
    static var batteryPartialReadWarning: String {
        tr(en: "Some battery data couldn't be read. Try ⌘R. Missing values are hidden, never shown as zero.",
           zh: "部分电池数据读取失败，请按 ⌘R 重试。缺失值会被隐藏，不会当作零。")
    }
    static func batteryConditionValue(_ raw: String) -> String {
        switch raw {
        case "Good": return tr(en: "Good", zh: "良好")
        case "Fair": return tr(en: "Fair", zh: "一般")
        case "Poor": return tr(en: "Poor", zh: "较差")
        case "Check Battery": return tr(en: "Check Battery", zh: "检查电池")
        case "Permanent Failure": return tr(en: "Permanent Failure", zh: "永久故障")
        default: return raw
        }
    }
    /// The tooltip of the Power tile: what the battery's power is.
    static var batteryPowerHelp: String {
        tr(en: "Measured at the battery, not whole-system draw · click to copy",
           zh: "在电池端测得，不是整机功耗 · 点按拷贝")
    }
    /// The tooltip of the capacity ratio tile, beside the max capacity macOS shows.
    static var capacityRatioHelp: String {
        tr(en: "Full charge over design, an estimate; max capacity is the figure macOS shows · click to copy",
           zh: "满充容量与设计容量之比，是估算值；最大容量与 macOS 显示的一致 · 点按拷贝")
    }
    /// The tooltip of the health gauge when the capacity ratio leads (no max capacity).
    static var capacityRatioEstimateHelp: String {
        tr(en: "Full charge over design: an estimate, not Apple’s health rating",
           zh: "满充容量与设计容量之比：估算值，不是 Apple 的健康评级")
    }

    // MARK: Devices tab

    static var usbDevicesSection: String { tr(en: "USB devices", zh: "USB 设备") }
    static var bluetoothSection: String { tr(en: "Bluetooth", zh: "蓝牙") }
    static var reading: String { tr(en: "Reading…", zh: "读取中…") }
    /// Before the first read: the tab that shows this is open, so the read is on its way.
    static var devicesNotRead: String { reading }
    static var deviceNote: String {
        tr(en: "Read-only. iPhone and iPad values come from the device’s own gauge over USB or Wi-Fi, through a pairing you already made; the rest comes from macOS. Missing readings are hidden, not estimated.",
           zh: "只读。iPhone 与 iPad 的数值来自设备自身的电量计，经 USB 或 Wi-Fi、通过你已建立的配对读取；其余来自 macOS。缺失的读数会被隐藏，不做估算。")
    }
    static func connectedCount(_ count: Int) -> String { tr(en: "\(count) connected", zh: "已连接 \(count) 台") }
    static func accessoryCount(_ count: Int) -> String {
        tr(en: count == 1 ? "1 accessory" : "\(count) accessories", zh: "\(count) 个配件")
    }
    static var noDeviceConnected: String { tr(en: "No device connected", zh: "未连接设备") }
    static var unlockAndTrustRequired: String { tr(en: "Unlock and trust required", zh: "需要解锁并信任") }
    static var interfaceUnavailable: String { tr(en: "System interface unavailable", zh: "系统接口不可用") }
    static var readTimedOut: String { tr(en: "Timed out", zh: "读取超时") }
    static var availableButEmptyDetail: String {
        tr(en: "The interface is available, but no device was detected.", zh: "接口可用，但当前没有检测到设备。")
    }
    static var noDeviceDetail: String {
        tr(en: "Connect an iPhone or iPad with a data cable, or keep a trusted one on the same Wi-Fi network.",
           zh: "请用数据线连接 iPhone 或 iPad，或让已信任的设备与这台 Mac 处于同一 Wi-Fi 网络。")
    }
    static var unavailableDetail: String {
        tr(en: "This Mac doesn't provide the interface for reading connected devices.",
           zh: "当前系统没有提供读取外接设备的接口，无法列出设备。")
    }
    static var timedOutDetail: String {
        tr(en: "The device didn't respond in time. Unlock it, keep it connected, then press ⌘R.",
           zh: "设备没有在限定时间内响应。请确认设备已解锁并保持连接，然后按 ⌘R 重试。")
    }
    static func deviceIssue(_ issue: DeviceReadIssue) -> String {
        switch issue {
        case .frameworkUnavailable:
            return tr(en: "The system framework for connected devices isn't available on this Mac.",
                      zh: "这台 Mac 上没有可用的设备系统框架，无法读取外接设备。")
        case .subscriptionFailed:
            return tr(en: "Couldn't start watching for connected devices. Press ⌘R to try again.",
                      zh: "无法开始监听设备连接，请按 ⌘R 重试。")
        case .notificationCleanupFailed:
            return tr(en: "A previous device watcher didn't shut down cleanly. Restart Local Monitor to read devices again.",
                      zh: "上次的设备监听没有正常结束。请重新启动本机监控后再读取。")
        case .readInProgress:
            return tr(en: "The previous read is still finishing. Try again in a few seconds.",
                      zh: "上一次读取仍在进行，请稍等几秒再试。")
        case .deviceUnreadable:
            return tr(en: "A connected device couldn't be read. Unlock it, check the cable, then press ⌘R.",
                      zh: "已连接的设备无法读取。请解锁设备并检查数据线，然后按 ⌘R。")
        }
    }
    static var stepConnectCable: String {
        tr(en: "Connect the iPhone or iPad with a USB data cable, or keep it on the same Wi-Fi network with “Show this iPhone when on Wi-Fi” on in Finder.",
           zh: "用 USB 数据线连接 iPhone / iPad，或在“访达”中开启通过 Wi-Fi 显示该设备，并保持在同一 Wi-Fi 网络。")
    }
    static var stepUnlockAndTrustYourself: String {
        tr(en: "Unlock the device and confirm “Trust This Computer” on it yourself.",
           zh: "解锁设备，并在设备上自行确认“信任此电脑”。")
    }
    static var stepKeepConnectedAndUnlock: String {
        tr(en: "Keep the iPhone or iPad connected and unlock it.", zh: "保持连接，并解锁 iPhone / iPad。")
    }
    static var stepConfirmTrust: String {
        tr(en: "Confirm “Trust This Computer” on the device. You confirm it yourself; this app never pairs for you.",
           zh: "在设备上确认“信任此电脑”（由你手动确认，本应用不会替你配对）。")
    }
    static var stepClickRefresh: String { tr(en: "Press ⌘R to read again.", zh: "按 ⌘R 重新读取。") }
    static func deviceKind(_ kind: DeviceKind) -> String {
        switch kind {
        case .iPhone: return "iPhone"
        case .iPad: return "iPad"
        }
    }
    static func osVersionValue(kind: DeviceKind, version: String) -> String {
        switch kind {
        case .iPhone: return "iOS \(version)"
        case .iPad: return "iPadOS \(version)"
        }
    }
    static func chargingState(_ state: DeviceChargingState) -> String {
        switch state {
        case .charging: return tr(en: "Charging", zh: "正在充电")
        case .full: return tr(en: "Charged", zh: "已充满")
        case .notCharging: return tr(en: "Not charging", zh: "未充电")
        }
    }
    static var externalPowerShort: String { tr(en: "external power", zh: "外接电源") }
    /// Full charge over design capacity, named as on the Mac ("capacity ratio"). It is the first
    /// tile of a device card: wider than the 84 pt of the others in English.
    static var capacityRatioTile: String { tr(en: "Capacity ratio", zh: "容量比") }
    static func lastRead(_ time: String) -> String { tr(en: "last read \(time)", zh: "最后读取 \(time)") }
    static var notRefreshed: String { tr(en: "not refreshed", zh: "未能刷新") }
    /// An accessory's kind as the accessory reader reports it; never a user-given name.
    /// The row name of an accessory (`AccessoryKind` raw values): its kind, never a name the
    /// user gave it. Earbuds are "Headphones": the system's category says headset, not brand.
    static func accessoryKind(_ kind: String) -> String {
        switch kind.lowercased() {
        case "airpods": return tr(en: "AirPods", zh: "AirPods")
        case "headphones": return tr(en: "Headphones", zh: "耳机")
        case "chargingcase": return tr(en: "Charging case", zh: "充电盒")
        case "speaker": return tr(en: "Speaker", zh: "扬声器")
        case "keyboard": return tr(en: "Keyboard", zh: "键盘")
        case "mouse": return tr(en: "Mouse", zh: "鼠标")
        case "trackpad": return tr(en: "Trackpad", zh: "触控板")
        case "gamecontroller", "controller": return tr(en: "Game controller", zh: "游戏手柄")
        default: return tr(en: "Accessory", zh: "配件")
        }
    }
}
