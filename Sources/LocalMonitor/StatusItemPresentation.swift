import Foundation
import BatteryCore
import SystemCore

/// Everything the menu bar item shows, decided without AppKit so tests can assert it.
struct StatusItemContent: Equatable {
    /// SF Symbol candidates in fallback order (resolved by `StatusItemImageCache.firstAvailable`).
    let symbols: [String]
    /// Text after the glyph, with its leading space; empty for a glyph alone.
    let title: String
    let toolTip: String
    let accessibilityValue: String
    /// Battery mode only: compose a separate bolt next to the battery glyph.
    let showsChargingIndicator: Bool
}

/// How the button arranges glyph and title once the glyph has (or has not) resolved.
enum StatusItemImageLayout: Equatable {
    case imageOnly, imageLeading, titleOnly
}

struct StatusItemLayout: Equatable {
    let title: String
    let image: StatusItemImageLayout
}

/// Which parts of the button have to be touched to go from one content to the next. Setting a
/// property that did not change is not free in AppKit (it invalidates the button and, for the
/// title or image, re-lays-out the status item), so `AppDelegate` applies exactly this set.
struct StatusItemChanges: OptionSet, Equatable {
    let rawValue: Int

    /// Glyph candidates or the charging bolt changed.
    static let image = StatusItemChanges(rawValue: 1 << 0)
    static let title = StatusItemChanges(rawValue: 1 << 1)
    static let toolTip = StatusItemChanges(rawValue: 1 << 2)
    static let accessibilityValue = StatusItemChanges(rawValue: 1 << 3)

    static let all: StatusItemChanges = [.image, .title, .toolTip, .accessibilityValue]
}

/// Pure status item rules for every `MenuBarMetric`. Battery rules live in `BatteryPresentation`.
enum StatusItemPresentation {
    static let cpuSymbols = ["cpu", "gauge", "chart.bar"]
    static let memorySymbols = ["memorychip", "square.stack.3d.up", "chart.bar"]
    /// U+2007 FIGURE SPACE: exactly one digit wide in a font with tabular (monospaced) digits,
    /// which the status item button uses.
    static let figureSpace = "\u{2007}"
    /// Title before the first valid CPU delta (or when memory could not be read): a figure space
    /// and U+2012 FIGURE DASH (a dash as wide as a digit) before the percent sign, so it takes
    /// exactly the room of a two-digit value and the item does not change width when the first
    /// number arrives.
    static let placeholderTitle = " \u{2007}\u{2012}%"

    /// Whole-number percent, clamped to 0...100; nil for a missing or non-finite value.
    static func wholePercentValue(_ value: Double?) -> Int? {
        guard let value, value.isFinite else { return nil }
        return Int(min(max(value, 0), 100).rounded())
    }

    /// `wholePercentValue` as text ("23%"), for tooltips and accessibility.
    static func wholePercent(_ value: Double?) -> String? {
        wholePercentValue(value).map { MonitorFormat.integerPercent($0) }
    }

    /// The number as it appears in the menu bar title: one-digit values are padded with a
    /// figure space to the width of two digits, so the title (and every status item to its
    /// left) does not shift each time the value crosses 9/10. "100%" is one digit wider.
    static func paddedPercent(_ value: Int) -> String {
        (0...9).contains(value) ? figureSpace + MonitorFormat.integerPercent(value) : MonitorFormat.integerPercent(value)
    }

    /// The whole percent the menu bar shows for a metric from a load sample; nil when the metric
    /// shows no load number (battery, icon only) or the value is not available yet. Title,
    /// tooltip and accessibility value of the CPU and memory modes depend on the sample only
    /// through this number, so `LoadSampler` uses it to skip samples that would change nothing.
    static func displayedPercent(metric: MenuBarMetric, load: SystemLoadSample?) -> Int? {
        switch metric {
        case .cpu: return wholePercentValue(load?.cpuUsagePercent)
        case .memory: return wholePercentValue(load?.memoryUsedPercent)
        case .battery, .iconOnly: return nil
        }
    }

    static func content(metric: MenuBarMetric, battery: BatterySnapshot, load: SystemLoadSample?) -> StatusItemContent {
        switch metric {
        case .battery:
            // A Mac without a battery gets the neutral gauge from the battery rules.
            return StatusItemContent(
                symbols: BatteryPresentation.statusItemSymbols(battery),
                title: BatteryPresentation.statusItemTitle(battery),
                toolTip: BatteryPresentation.statusItemToolTip(battery),
                accessibilityValue: BatteryPresentation.statusItemAccessibilityValue(battery),
                showsChargingIndicator: battery.availability != .absent && battery.isCharging == true)
        case .cpu:
            let value = displayedPercent(metric: .cpu, load: load)
            let percentage = value.map { MonitorFormat.integerPercent($0) }
            return StatusItemContent(
                symbols: cpuSymbols,
                title: value.map { " " + paddedPercent($0) } ?? placeholderTitle,
                toolTip: L10n.statusItemCPUToolTip(percentage: percentage),
                accessibilityValue: L10n.statusItemCPUAccessibilityValue(percentage: percentage),
                showsChargingIndicator: false)
        case .memory:
            let value = displayedPercent(metric: .memory, load: load)
            let percentage = value.map { MonitorFormat.integerPercent($0) }
            return StatusItemContent(
                symbols: memorySymbols,
                title: value.map { " " + paddedPercent($0) } ?? placeholderTitle,
                toolTip: L10n.statusItemMemoryToolTip(percentage: percentage),
                accessibilityValue: L10n.statusItemMemoryAccessibilityValue(percentage: percentage),
                showsChargingIndicator: false)
        case .iconOnly:
            return StatusItemContent(
                symbols: BatteryPresentation.noBatterySymbols,
                title: "",
                toolTip: L10n.appName,
                accessibilityValue: L10n.appName,
                showsChargingIndicator: false)
        }
    }

    /// A glyph alone when there is no title; if no glyph resolves, the title alone, and the app
    /// name when that would be empty, so the item never disappears.
    static func layout(title: String, hasGlyph: Bool) -> StatusItemLayout {
        guard hasGlyph else { return StatusItemLayout(title: title.isEmpty ? L10n.appName : title, image: .titleOnly) }
        return StatusItemLayout(title: title, image: title.isEmpty ? .imageOnly : .imageLeading)
    }

    /// What differs between the content already on the button and the next one; everything
    /// when nothing has been applied yet. An empty result means the update can be skipped.
    static func changes(from previous: StatusItemContent?, to next: StatusItemContent) -> StatusItemChanges {
        guard let previous else { return .all }
        var changes: StatusItemChanges = []
        if previous.symbols != next.symbols || previous.showsChargingIndicator != next.showsChargingIndicator {
            changes.insert(.image)
        }
        if previous.title != next.title { changes.insert(.title) }
        if previous.toolTip != next.toolTip { changes.insert(.toolTip) }
        if previous.accessibilityValue != next.accessibilityValue { changes.insert(.accessibilityValue) }
        return changes
    }
}
