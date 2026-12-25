import Foundation

/// The strings the components draw themselves (legend labels, table columns, accessibility
/// sentences). Same contract as `L10n`: every entry goes through `tr(en:zh:)`, so a missing
/// translation is a compile error, and the language is the app's `L10n.language`.
/// Text that depends on the data (section labels, names, state words) is passed in by the page.
enum DSStrings {
    static func tr(en: String, zh: String) -> String {
        switch L10n.language {
        case .english: return en
        case .simplifiedChinese: return zh
        }
    }

    /// Separator between the items of a meta line.
    static let separator = " · "

    // MARK: Memory composition

    static var kindApp: String { tr(en: "App", zh: "应用") }
    /// The one abbreviation of the English UI: five legend items must fit 388 pt.
    static var kindCompressed: String { tr(en: "Compr.", zh: "已压缩") }
    static var kindWired: String { tr(en: "Wired", zh: "联动") }
    static var kindCached: String { tr(en: "Cached", zh: "缓存") }
    static var kindFree: String { tr(en: "Free", zh: "空闲") }
    static var kindReserved: String { tr(en: "Reserved", zh: "保留") }
    static var kindCompressedSpoken: String { tr(en: "Compressed", zh: "已压缩") }
    static var compositionLabel: String { tr(en: "Memory by kind", zh: "内存构成") }
    static func gigabytesSpoken(_ value: String) -> String { tr(en: "\(value) gigabytes", zh: "\(value) GB") }

    // MARK: Attribution and treemap

    static var attributionLabel: String { tr(en: "Memory by app", zh: "各应用内存占用") }
    /// The catch-all after the listed apps, in the table, the map and what VoiceOver reads for
    /// the attribution bar. "Others": on a real Mac it always holds helpers and tools as well.
    static var otherApps: String { tr(en: "Others", zh: "其他进程") }
    static var treemapOther: String { tr(en: "Other", zh: "其他") }
    static func share(_ name: String, percent: String) -> String {
        tr(en: "\(name) \(percent) percent", zh: "\(name) \(percent)%")
    }
    static func sized(_ name: String, size: String, percent: String) -> String {
        tr(en: "\(name) \(size), \(percent) percent", zh: "\(name) \(size)，占 \(percent)%")
    }
    static var listSeparator: String { tr(en: ", ", zh: "，") }

    // MARK: Cores

    static var coresLabel: String { tr(en: "CPU cores", zh: "CPU 核心") }
    static var superCores: String { tr(en: "Super cores", zh: "超级核心") }
    static var performanceCores: String { tr(en: "Performance cores", zh: "性能核心") }
    static var efficiencyCores: String { tr(en: "Efficiency cores", zh: "能效核心") }
    static var cores: String { tr(en: "Cores", zh: "核心") }
    /// The kind behind a core label's letter ("S1", "P1", "E1", "C1").
    static func coreKind(_ letter: String) -> String {
        switch letter {
        case "S": return superCores
        case "P": return performanceCores
        case "E": return efficiencyCores
        default: return cores
        }
    }
    static func coreGroup(_ name: String, values: String) -> String {
        tr(en: "\(name): \(values) percent.", zh: "\(name)：\(values)%。")
    }
    static func average(_ value: String) -> String { tr(en: "average \(value)", zh: "平均 \(value)") }

    // MARK: Gauges

    static func percentSpoken(_ value: String) -> String { tr(en: "\(value) percent", zh: "\(value)%") }
    /// Short in both languages: at a threshold of 80 % it has 71 pt to the right of its tick.
    static func serviceBelow(_ threshold: String) -> String {
        tr(en: "service < \(threshold)", zh: "< \(threshold) 建议维修")
    }
    static func serviceBelowSpoken(_ threshold: String) -> String {
        tr(en: "service is recommended below \(threshold) percent", zh: "低于 \(threshold)% 建议维修")
    }
    static var capacityRatio: String { tr(en: "Capacity ratio", zh: "容量比") }
    static var charge: String { tr(en: "Charge", zh: "电量") }
    static var diskUsed: String { tr(en: "Disk space used", zh: "磁盘已用空间") }
    static var low: String { tr(en: "low", zh: "电量低") }
    static var veryLow: String { tr(en: "very low", zh: "电量极低") }
    static func level(_ level: Int, of steps: Int) -> String {
        tr(en: "level \(level) of \(steps)", zh: "第 \(level) 级，共 \(steps) 级")
    }
    static func keyed(_ key: String, value: String) -> String { tr(en: "\(key) \(value)", zh: "\(key) \(value)") }
    static var partLeft: String { tr(en: "Left", zh: "左耳") }
    static var partRight: String { tr(en: "Right", zh: "右耳") }
    static var partCase: String { tr(en: "Case", zh: "充电盒") }

    // MARK: Chrome

    static var top: String { tr(en: "Top", zh: "最高") }
    /// The key of a "Top" line of `count` items: "前三" says how many when it is three.
    static func top(count: Int) -> String { count == 3 ? tr(en: "Top", zh: "前三") : top }
    static var viewList: String { tr(en: "list", zh: "列表") }
    /// The treemap view: "树图" is the usual Chinese name of a treemap.
    static var viewMap: String { tr(en: "map", zh: "树图") }
    static var selected: String { tr(en: "selected", zh: "已选中") }
    static var pinned: String { tr(en: "pinned", zh: "已固定") }

    // MARK: Process table

    static var columnRank: String { "#" }
    /// The name column lists apps and the executables that are not part of an app (helpers,
    /// daemons, command-line tools), so it is headed "Name", not "App".
    static var columnApp: String { tr(en: "Name", zh: "名称") }
    static var columnProcesses: String { tr(en: "Proc", zh: "进程") }
    static var columnCPU: String { "CPU %" }
    static var columnMemory: String { tr(en: "Memory", zh: "内存") }
    static var sortedDescending: String { tr(en: "sorted, largest first", zh: "已排序，从大到小") }
    static var sortedAscending: String { tr(en: "sorted, smallest first", zh: "已排序，从小到大") }
    static var notSorted: String { tr(en: "not sorted", zh: "未排序") }
    static func more(_ count: Int) -> String { tr(en: "\(count) more", zh: "还有 \(count) 个") }
    /// How long a state band's state held: "16 of 24 hours".
    static func hoursOf(_ hours: Int, _ total: Int) -> String { tr(en: "\(hours) of \(total) hours", zh: "\(total) 小时中的 \(hours) 小时") }
    static func grouped(_ name: String, count: Int) -> String { name + groupCount(count) }
    /// The count after a process group's name: " × 12".
    static func groupCount(_ count: Int) -> String { " × \(count)" }
    static func processesSpoken(_ count: Int) -> String {
        tr(en: count == 1 ? "1 process" : "\(count) processes", zh: "\(count) 个进程")
    }
    static func cpuSpoken(_ value: String) -> String { tr(en: "\(value) percent of a core", zh: "单核 \(value)%") }
    static var expanded: String { tr(en: "expanded", zh: "已展开") }
    static var collapsed: String { tr(en: "collapsed", zh: "已折叠") }
    /// The accessibility action of a row that can be expanded: named by what it does.
    static var expandAction: String { tr(en: "Expand", zh: "展开") }
    static var collapseAction: String { tr(en: "Collapse", zh: "收起") }
    static func disclosureAction(isExpanded: Bool) -> String { isExpanded ? collapseAction : expandAction }
    static var footprintNote: String {
        tr(en: "Footprint includes compressed and swapped memory, so apps can add up to more than RAM in use.",
           zh: "占用量包含已压缩和已换出的内存，因此各应用之和可能超过已用内存。")
    }
    static func unreadableNote(_ count: Int) -> String {
        tr(en: count == 1
            ? "1 system process belongs to another account and cannot be read."
            : "\(count) system processes belong to other accounts and cannot be read.",
           zh: "有 \(count) 个系统进程属于其他账户，无法读取。")
    }
}

/// A number and its unit as separate strings: they are drawn in different inks and sizes.
struct DSQuantity: Equatable {
    let number: String
    let unit: String

    /// "1.02 GB"
    var spaced: String { unit.isEmpty ? number : "\(number) \(unit)" }
    /// "1.02G": the first letter of the unit, for the "Top" lines.
    var compact: String { number + String(unit.prefix(1)) }
}

/// Number formatting of the components. Digits and units read the same in both languages.
/// A value that is not a finite, non-negative number has no text: the caller then draws
/// nothing instead of a zero.
enum DSFormat {
    private static let byteUnits = ["B", "KB", "MB", "GB", "TB", "PB"]

    /// Binary units like the rest of the app (8 GB of RAM is 8 × 1024³ bytes).
    /// Megabytes and below are whole numbers; from gigabytes up three significant digits.
    /// The unit steps up at 1000, not 1024, so the number never needs a fourth digit.
    static func memory(_ bytes: Double) -> DSQuantity? {
        guard bytes.isFinite, bytes >= 0 else { return nil }
        var value = bytes
        var index = 0
        while index < byteUnits.count - 1, value >= 999.5 {
            value /= 1024
            index += 1
        }
        let number: String
        if index < 3 {
            number = String(format: "%.0f", value)
        } else if value < 9.995 {
            number = String(format: "%.2f", value)
        } else if value < 99.95 {
            number = String(format: "%.1f", value)
        } else {
            number = String(format: "%.0f", value)
        }
        return DSQuantity(number: number, unit: byteUnits[index])
    }

    /// Gigabytes without the unit, for a line whose header states "GB" once.
    static func gigabytes(_ bytes: Double) -> String? {
        guard bytes.isFinite, bytes >= 0 else { return nil }
        let value = bytes / 1_073_741_824
        return String(format: value < 99.995 ? "%.2f" : "%.1f", value)
    }

    /// "62%": a whole percentage of anything. A value that rounds to zero prints "0%", never
    /// "-0%" (a CPU sample of -0.0 or -0.4 must not read "minus zero").
    static func percent(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        return String(format: "%.0f%%", value.rounded() == 0 ? 0 : value)
    }

    /// "38.6": one decimal, the unit is in the column header.
    static func oneDecimal(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        return String(format: "%.1f", value)
    }

    /// "01": ranks are two digits wide so the column never shifts between 9 and 10.
    static func rank(_ position: Int) -> String {
        String(format: "%02d", max(0, position))
    }
}
