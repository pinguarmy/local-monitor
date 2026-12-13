import Foundation
import BatteryCore

/// Pure display rules shared by the menu bar item and the Battery tab, independently testable.
enum BatteryPresentation {
    static func status(_ snapshot: BatterySnapshot) -> String {
        switch snapshot.availability {
        case .unknown: return L10n.batteryReadFailed
        case .absent: return L10n.batteryAbsent
        case .present: break
        }
        if snapshot.isCharging == true { return L10n.batteryCharging }
        if snapshot.isCharged == true { return L10n.batteryCharged }
        if snapshot.powerSource == "AC Power" {
            // The load is above what the adapter supplies: the battery still drains, which
            // "not charging" would hide.
            if snapshot.isCharging == false, isDraining(snapshot) { return L10n.batteryPluggedInDischarging }
            return snapshot.isCharging == false ? L10n.batteryPluggedInNotCharging : L10n.batteryPluggedInUnknown
        }
        if snapshot.powerSource == "Battery Power" { return L10n.batteryOnBattery }
        return L10n.batteryPowerUnknown
    }

    /// The battery measurably gives power (more than half a watt, or 50 mA without a power
    /// reading); a reading near zero is not called discharging.
    static func isDraining(_ snapshot: BatterySnapshot) -> Bool {
        if let watts = snapshot.powerWatts { return watts < -0.5 }
        if let milliamps = snapshot.amperageMA { return milliamps < -50 }
        return false
    }

    /// Percentage text for the menu bar title and the Battery tab header, nil when not read.
    static func percentage(_ snapshot: BatterySnapshot) -> String? {
        guard snapshot.isPresent, let percentage = snapshot.percentage else { return nil }
        return MonitorFormat.integerPercent(percentage)
    }

    static func symbol(_ snapshot: BatterySnapshot) -> String {
        guard snapshot.isPresent, let percentage = snapshot.percentage else { return "battery.0" }
        let level: Int
        switch percentage {
        case ..<13: level = 0
        case ..<38: level = 25
        case ..<63: level = 50
        case ..<88: level = 75
        default: level = 100
        }
        return "battery.\(level)"
    }

    /// Neutral glyphs for Macs without a battery, in fallback order. `NSImage(systemSymbolName:)`
    /// returns nil for names the running macOS does not know, so callers try each in turn.
    static let noBatterySymbols = ["gauge.medium", "gauge", "chart.bar", "display"]

    /// The glyph of a Mac on its adapter that is not charging (held at a limit, or charged): a
    /// plug, which says external power without the bolt of charging. SF Symbols has no battery
    /// with a plug; "powerplug" exists from macOS 12.
    static let pluggedInSymbol = "powerplug"

    /// Status item glyph candidates in fallback order. A read failure (`.unknown`) keeps a
    /// battery glyph so it stays distinguishable from a Mac that has no battery. Plugged in and
    /// not charging, the plug comes first, so it does not look like running on battery.
    static func statusItemSymbols(_ snapshot: BatterySnapshot) -> [String] {
        switch snapshot.availability {
        case .absent: return noBatterySymbols
        case .unknown: return [symbol(snapshot), "battery.0"]
        case .present:
            let plugged = snapshot.powerSource == "AC Power" && snapshot.isCharging != true
            return (plugged ? [pluggedInSymbol] : []) + [symbol(snapshot), "battery.0"]
        }
    }

    /// Menu bar title next to the glyph: nothing for a Mac without a battery. One-digit values
    /// are padded to two digits like the CPU and memory titles
    /// (`StatusItemPresentation.paddedPercent`), so the item keeps its width from 10 % down to
    /// 0 %. A read failure keeps its em dash: it is a state of its own, not a number on its way.
    static func statusItemTitle(_ snapshot: BatterySnapshot) -> String {
        switch snapshot.availability {
        case .absent: return ""
        case .present, .unknown:
            guard snapshot.isPresent, let value = snapshot.percentage else { return " —" }
            return " " + StatusItemPresentation.paddedPercent(min(100, max(0, value)))
        }
    }

    static func statusItemToolTip(_ snapshot: BatterySnapshot) -> String {
        switch snapshot.availability {
        case .absent: return L10n.appName
        case .present, .unknown:
            return L10n.statusItemToolTip(status: status(snapshot), percentage: percentage(snapshot))
        }
    }

    static func statusItemAccessibilityValue(_ snapshot: BatterySnapshot) -> String {
        switch snapshot.availability {
        case .absent: return L10n.appName
        case .present, .unknown:
            return L10n.statusItemAccessibilityValue(status: status(snapshot), percentage: percentage(snapshot))
        }
    }
}
