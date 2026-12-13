import Foundation

// Strings of the background recorder and the chart ranges. Same contract as the rest of
// `L10n`: both languages or it does not compile.
extension L10n {
    /// The ⋯ menu's toggle.
    static var recordInBackground: String { tr(en: "Record in Background", zh: "后台记录") }

    /// The range row above the charts of the System and Memory tabs.
    static var historySection: String { tr(en: "History", zh: "历史") }
    /// Next to the range: where the history comes from.
    static var historyRecorded: String { tr(en: "recorded in background", zh: "后台记录中") }
    static var historyPanelOnly: String { tr(en: "while the panel is open", zh: "仅在面板打开时") }

    /// The range segments: four of them fit one header row in both languages. The Chinese
    /// ones keep the space between number and unit that the axis and the cores toggle have.
    static func chartRangeLabel(_ range: ChartRange) -> String {
        switch range {
        case .twoMinutes: return tr(en: "2m", zh: "2 分钟")
        case .tenMinutes: return tr(en: "10m", zh: "10 分钟")
        case .oneHour: return tr(en: "1h", zh: "1 小时")
        case .oneDay: return tr(en: "24h", zh: "24 小时")
        }
    }

    /// What VoiceOver says for a range segment.
    static func chartRangeSpoken(_ range: ChartRange) -> String {
        switch range {
        case .twoMinutes: return tr(en: "2 minutes", zh: "2 分钟")
        case .tenMinutes: return tr(en: "10 minutes", zh: "10 分钟")
        case .oneHour: return tr(en: "1 hour", zh: "1 小时")
        case .oneDay: return tr(en: "24 hours", zh: "24 小时")
        }
    }

    static var lastHour: String { tr(en: "last hour", zh: "最近 1 小时") }
    static func lastHours(_ hours: Int) -> String { tr(en: "last \(hours) hours", zh: "最近 \(hours) 小时") }
}
