import Foundation

// Strings and number formats of the time-series instruments, the schematics and the menu bar
// images. Same contract as the rest of `DSStrings`: both languages or it does not compile.

extension DSStrings {
    // MARK: Time axis

    /// U+2212, not a hyphen: it is as wide as a digit in SF Mono, so signed fields line up.
    static let minus = "\u{2212}"

    static var axisTwoMinutesAgo: String { tr(en: "\(minus)2 min", zh: "\(minus)2 分钟") }
    static var axisOneMinuteAgo: String { tr(en: "\(minus)1 min", zh: "\(minus)1 分钟") }
    static var axisNow: String { tr(en: "now", zh: "现在") }
    static var lastTwoMinutes: String { tr(en: "last 2 minutes", zh: "最近 2 分钟") }

    /// How long ago a chart sample was taken, in words: "−42 s", "−4 min 10 s", "−3 h 5 min"
    /// ("−42 秒", "−4 分 10 秒", "−3 小时 5 分"); "now" for the newest moment.
    static func ago(seconds: Int) -> String {
        let seconds = max(0, seconds)
        let (hours, minutes, rest) = (seconds / 3600, seconds % 3600 / 60, seconds % 60)
        let span: String
        if hours > 0 {
            span = minutes == 0 ? tr(en: "\(hours) h", zh: "\(hours) 小时")
                : tr(en: "\(hours) h \(minutes) min", zh: "\(hours) 小时 \(minutes) 分")
        } else if minutes > 0 {
            span = rest == 0 ? tr(en: "\(minutes) min", zh: "\(minutes) 分")
                : tr(en: "\(minutes) min \(rest) s", zh: "\(minutes) 分 \(rest) 秒")
        } else if rest > 0 {
            span = tr(en: "\(rest) s", zh: "\(rest) 秒")
        } else {
            return axisNow
        }
        return minus + span
    }

    // MARK: Series sentences

    static var noReadingsYet: String { tr(en: "no readings yet", zh: "尚无读数") }
    static func spokenNow(_ value: String) -> String { tr(en: "now \(value)", zh: "当前 \(value)") }
    static func spokenMinimum(_ value: String) -> String { tr(en: "minimum \(value)", zh: "最低 \(value)") }
    static func spokenMaximum(_ value: String) -> String { tr(en: "maximum \(value)", zh: "最高 \(value)") }
    static func spokenPeak(_ value: String) -> String { tr(en: "peak \(value)", zh: "峰值 \(value)") }
    static func spokenWindow(_ window: String, _ parts: String) -> String {
        tr(en: "\(window): \(parts)", zh: "\(window)：\(parts)")
    }
    static func spokenScale(_ ceiling: String) -> String {
        tr(en: "scale 0 to \(ceiling)", zh: "刻度 0 至 \(ceiling)")
    }
    static var sentenceEnd: String { tr(en: ".", zh: "。") }
    static var sentenceGap: String { tr(en: " ", zh: "") }

    // MARK: Network

    static var download: String { tr(en: "Download", zh: "下载") }
    static var upload: String { tr(en: "Upload", zh: "上传") }
    static var networkRates: String { tr(en: "Network rates", zh: "网络速率") }
    static var networkHistory: String { tr(en: "Network throughput", zh: "网络吞吐") }

    // MARK: GPU and cores

    static var gpuUsage: String { tr(en: "GPU usage", zh: "GPU 使用率") }
    /// "CPU cores, last 10 minutes": the heat strip, named with the window it spans.
    static func coreHistory(_ window: String) -> String { tr(en: "CPU cores, \(window)", zh: "CPU 核心，\(window)") }
    static var heatLegend: String { tr(en: "Load scale, 0 to 100 percent in eight steps", zh: "负载刻度，0 至 100%，共八级") }

    // MARK: Battery power

    static var batteryPower: String { tr(en: "Battery power", zh: "电池功率") }
    static var charging: String { tr(en: "charging", zh: "充电") }
    static var discharging: String { tr(en: "discharging", zh: "放电") }
    static func spokenCharging(_ watts: String) -> String {
        tr(en: "charging at \(watts) watts", zh: "充电 \(watts) 瓦")
    }
    static func spokenDischarging(_ watts: String) -> String {
        tr(en: "discharging at \(watts) watts", zh: "放电 \(watts) 瓦")
    }
    static var spokenIdle: String { tr(en: "no flow", zh: "无充放电") }
    static func spokenRange(_ ceiling: String) -> String {
        tr(en: "scale plus or minus \(ceiling) watts", zh: "刻度 ±\(ceiling) 瓦")
    }

    // MARK: Power flow

    /// The same words as the section header above the schematic (`L10n.powerFlowSection`).
    static var powerFlow: String { tr(en: "Power flow", zh: "电源流向") }
    static var nodeAdapter: String { tr(en: "Adapter", zh: "适配器") }
    static var nodeSystem: String { tr(en: "System", zh: "系统") }
    static var nodeBattery: String { tr(en: "Battery", zh: "电池") }
    /// The adapter's rating, not what it delivers: "67 W max".
    static var adapterMaxSuffix: String { tr(en: " W max", zh: " W") }
    static var adapterMaxPrefix: String { tr(en: "", zh: "最高 ") }
    static func spokenAdapter(_ watts: String) -> String {
        tr(en: "Adapter rated \(watts) watts", zh: "适配器额定 \(watts) 瓦")
    }
    /// What the adapter delivers against its rating: "32.8" + " of 67 W".
    static func adapterInputOf(_ rating: String) -> String { tr(en: " of \(rating) W", zh: " / \(rating) W") }
    static func spokenAdapterInput(_ watts: String, rating: String) -> String {
        tr(en: "Adapter delivers \(watts) of its \(rating) watts", zh: "适配器输出 \(watts) 瓦，额定 \(rating) 瓦")
    }
    static func spokenSystem(_ watts: String) -> String {
        tr(en: "System draws \(watts) watts", zh: "系统耗电 \(watts) 瓦")
    }
    static func spokenBatteryCharging(_ watts: String) -> String {
        tr(en: "Battery charges at \(watts) watts", zh: "电池以 \(watts) 瓦充电")
    }
    static func spokenBatterySupplies(_ watts: String) -> String {
        tr(en: "Battery supplies \(watts) watts", zh: "电池供电 \(watts) 瓦")
    }
    static var spokenBatteryIdle: String { tr(en: "Battery neither charges nor discharges", zh: "电池未充放电") }
    static var spokenOnBattery: String { tr(en: "On battery", zh: "使用电池供电") }

    // MARK: Menu bar

    static var menuBarCPU: String { "CPU" }
    /// Chinese has no three-letter abbreviation that reads at 6.5 pt, so the label is the word.
    static var menuBarMemory: String { tr(en: "MEM", zh: "内存") }
    /// What an expanded app row adds after its name: "≈ 1.8 W energy" (the system's energy
    /// estimate for the app, not a measured draw); nil without a positive reading.
    static func approximatePower(_ watts: Double?) -> String? {
        guard let watts, watts.isFinite, watts > 0, let text = DSFormat.watts(watts) else { return nil }
        return tr(en: "≈ \(text) W energy", zh: "能耗约 \(text) W")
    }
}

extension DSFormat {
    private static let rateUnits = ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"]
    private static let compactUnits = ["B", "K", "M", "G", "T"]

    /// A transfer rate with three significant digits: "2.41" + "MB/s", "184" + "KB/s".
    /// Binary units like every other byte count in the app; the unit steps up at 999.5 so the
    /// number never needs a fourth digit.
    static func rate(_ bytesPerSecond: Double) -> DSQuantity? {
        guard bytesPerSecond.isFinite, bytesPerSecond >= 0 else { return nil }
        var value = bytesPerSecond
        var index = 0
        while index < rateUnits.count - 1, value >= 999.5 {
            value /= 1024
            index += 1
        }
        let number: String
        if index == 0 {
            number = String(format: "%.0f", value)
        } else if value < 9.995 {
            number = String(format: "%.2f", value)
        } else if value < 99.95 {
            number = String(format: "%.1f", value)
        } else {
            number = String(format: "%.0f", value)
        }
        return DSQuantity(number: number, unit: rateUnits[index])
    }

    /// A byte count as an axis label: "8G", "500K", "2.5M", "0". At most three significant
    /// digits, no trailing zeros, one unit letter: a gutter label has 20 pt.
    static func compactBytes(_ bytes: Double) -> String? {
        guard bytes.isFinite, bytes >= 0 else { return nil }
        if bytes == 0 { return "0" }
        var value = bytes
        var index = 0
        while index < compactUnits.count - 1, value >= 999.5 {
            value /= 1024
            index += 1
        }
        var number: String
        if value >= 99.95 {
            number = String(format: "%.0f", value)
        } else if value >= 9.995 {
            number = String(format: "%.1f", value)
        } else {
            number = String(format: "%.2f", value)
        }
        if number.contains(".") {
            while number.hasSuffix("0") { number.removeLast() }
            if number.hasSuffix(".") { number.removeLast() }
        }
        return number + compactUnits[index]
    }

    /// "14.2": watts with one decimal, no sign.
    static func watts(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        return String(format: "%.1f", abs(value))
    }

    /// "+18.6", "−12.4", "0.0": battery power, positive while charging. A value that rounds to
    /// zero carries no sign, so the field never shows "−0.0".
    static func signedWatts(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        if abs(value) < 0.05 { return "0.0" }
        return (value > 0 ? "+" : DSStrings.minus) + String(format: "%.1f", abs(value))
    }

    /// "67": a whole number of watts (an adapter rating); "67.5" keeps its decimal.
    static func wholeWatts(_ value: Double) -> String? {
        guard value.isFinite, value >= 0 else { return nil }
        let rounded = (value * 10).rounded() / 10
        return rounded == rounded.rounded() ? String(format: "%.0f", rounded) : String(format: "%.1f", rounded)
    }

    /// "+30", "−30", "0": a whole signed axis label; nil for a value that is not finite.
    /// The conversion happens on a clamped value: `Int(_:)` traps on NaN and on values beyond
    /// its range, and a page may pass anything.
    static func signedWholeText(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        let rounded = min(1e15, max(-1e15, value.rounded()))
        let whole = Int(rounded)
        if whole == 0 { return "0" }
        return (whole > 0 ? "+" : DSStrings.minus) + "\(abs(whole))"
    }

    /// The same as a plain string: "" for a value that is not finite.
    static func signedWhole(_ value: Double) -> String {
        signedWholeText(value) ?? ""
    }
}
