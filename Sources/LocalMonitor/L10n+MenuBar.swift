import Foundation

// Strings of developer mode's composed menu bar. Same contract as the rest of `L10n`: both
// languages or it does not compile.
extension L10n {
    /// The ⋯ menu's submenu in developer mode, and its items.
    static var menuBar: String { tr(en: "Menu Bar", zh: "菜单栏") }
    static var menuBarMoveLeft: String { tr(en: "Move Left", zh: "向左移") }
    static var menuBarMoveRight: String { tr(en: "Move Right", zh: "向右移") }
    static var menuBarReset: String { tr(en: "Reset", zh: "重置") }
    /// The pin key of a block in edit mode.
    static var menuBarPin: String { tr(en: "Show in Menu Bar", zh: "在菜单栏中显示") }

    /// A metric of the composition, as the ⋯ menu lists it.
    static func menuBarFamily(_ family: MenuBarMetric.Family) -> String {
        switch family {
        case .cpu: return "CPU"
        case .memory: return tr(en: "Memory", zh: "内存")
        case .gpu: return "GPU"
        case .network: return tr(en: "Network", zh: "网络")
        case .battery: return tr(en: "Battery", zh: "电池")
        case .icon: return tr(en: "Icon", zh: "图标")
        }
    }

    static func statusItemGPUToolTip(percentage: String?) -> String {
        guard let percentage else { return tr(en: "\(appName) · GPU usage · measuring…", zh: "\(appName) · GPU 使用率 · 测量中…") }
        return tr(en: "\(appName) · GPU usage \(percentage)", zh: "\(appName) · GPU 使用率 \(percentage)")
    }

    static func statusItemGPUAccessibilityValue(percentage: String?) -> String {
        guard let percentage else { return tr(en: "GPU usage, measuring", zh: "GPU 使用率，测量中") }
        return tr(en: "GPU usage \(percentage)", zh: "GPU 使用率 \(percentage)")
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
