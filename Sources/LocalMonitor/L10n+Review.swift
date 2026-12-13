import Foundation

// Strings of the second design review's fixes. Same contract as the rest of `L10n`: both
// languages or it does not compile.
extension L10n {
    // MARK: Memory

    /// Before the installed RAM the kernel never manages: "reserved 0.56".
    static var reservedKey: String { tr(en: "reserved", zh: "保留") }

    // MARK: CPU

    /// After the CPU "Top" line: its values are of one core (Activity Monitor's convention),
    /// while the big CPU number is of all cores.
    static var perCore: String { tr(en: "per core", zh: "单核") }
    /// The per-core toggle names its two views; the heat strip's legend says its window.
    static var coresBars: String { tr(en: "bars", zh: "柱状") }
    static var coresHeat: String { tr(en: "heat", zh: "热图") }

    // MARK: Copy

    /// The tooltip of every value a click copies.
    static var clickToCopy: String { tr(en: "Click to copy", zh: "点按拷贝") }

    // MARK: History

    /// The History note while the recording does not cover the chart's range yet. Shorter than
    /// "recorded in background · since 00:58", which does not fit beside the range toggle.
    static func historyRecordedSince(_ time: String) -> String {
        tr(en: "recorded since \(time)", zh: "自 \(time) 起记录")
    }
}
