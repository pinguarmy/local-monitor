import Foundation

// Strings of developer mode's composed menu bar. Same contract as the rest of `L10n`: both
// languages or it does not compile.
extension L10n {
    /// A metric of the composition, as the ⋯ menu lists it.
    static func menuBarFamily(_ family: MenuBarMetric.Family) -> String {
        switch family {
        case .cpu: return "CPU"
        case .memory: return tr(en: "Memory", zh: "内存")
        case .network: return tr(en: "Network", zh: "网络")
        case .battery: return tr(en: "Battery", zh: "电池")
        case .icon: return tr(en: "Icon", zh: "图标")
        }
    }

    /// The battery's part of a composition's spoken text: "Battery 80%, Charging".
    static func statusItemBatteryPart(_ percentage: String, status: String) -> String {
        tr(en: "Battery \(percentage), \(status)", zh: "电池 \(percentage)，\(status)")
    }

    /// A composition's tooltip: the app's name, then what each style shows, left to right.
    static func statusItemComposedToolTip(_ parts: [String]) -> String {
        ([appName] + parts).joined(separator: " · ")
    }

    /// A composition's accessibility value: what each style shows, left to right.
    static func statusItemComposedValue(_ parts: [String]) -> String {
        parts.isEmpty ? appName : parts.joined(separator: tr(en: "; ", zh: "；"))
    }
}
