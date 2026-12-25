import AppKit
import BatteryCore
import SystemCore

/// The image of a graphic menu bar style, already quantised: two equal values draw the same
/// pixels, so the button is given a new image only when the value changes.
enum MenuBarGraphic: Equatable, Sendable {
    case sparkline(DSMenuBarSparkline)
    case cores(DSMenuBarCoreBars)
    case dual(DSMenuBarDualLine)
    case network(DSMenuBarNetwork)

    var image: NSImage {
        switch self {
        case .sparkline(let content): return content.image
        case .cores(let content): return content.image
        case .dual(let content): return content.image
        case .network(let content): return content.image
        }
    }

    /// The same drawing into a context whose origin is the image's top left (a composed image).
    func draw(in context: CGContext) {
        switch self {
        case .sparkline(let content): content.draw(in: context)
        case .cores(let content): content.draw(in: context)
        case .dual(let content): content.draw(in: context)
        case .network(let content): content.draw(in: context)
        }
    }

    /// Width in points; it depends on the machine and the language only.
    var width: CGFloat {
        switch self {
        case .sparkline: return DSMenuBarSparkline.size.width
        case .cores(let content): return content.size.width
        case .dual(let content): return content.size.width
        case .network: return DSMenuBarNetwork.size.width
        }
    }
}

/// What the menu bar shows for a style, reduced to what is drawn: whole percentages and the
/// quantised graphic. The recorder wakes the main thread only when this value changes.
struct MenuBarReading: Equatable, Sendable {
    var cpuPercent: Int?
    var memoryPercent: Int?
    var graphic: MenuBarGraphic?
    var gpuPercent: Int?
    /// Network style: the rates as printed, for the tooltip.
    var network: DSMenuBarNetwork? {
        if case .network(let content) = graphic { return content }
        return nil
    }
}

/// Turns reads into `MenuBarReading`s on the recorder's queue. Holds the sparkline's samples,
/// which are kept only while the sparkline style is selected.
struct MenuBarReadingBuilder {
    private(set) var cpuHistory: [Double?] = []

    mutating func reset() { cpuHistory = [] }

    /// The reading before the first read of a session: the right width, no values.
    static func placeholder(metric: MenuBarMetric, facts: MachineFacts = .current) -> MenuBarReading {
        switch metric {
        case .cpuGraph: return MenuBarReading(graphic: .sparkline(DSMenuBarSparkline(samples: [])))
        case .cores:
            return MenuBarReading(graphic: .cores(DSMenuBarCoreBars(
                superCores: Array(repeating: .nan, count: facts.superCores ?? 0),
                performance: Array(repeating: .nan, count: facts.performanceCores ?? 0),
                efficiency: Array(repeating: .nan, count: facts.efficiencyCores ?? 0),
                other: !facts.hasCoreKinds
                    ? Array(repeating: .nan, count: max(1, facts.logicalCores ?? 1)) : [])))
        case .cpuMemory: return MenuBarReading(graphic: .dual(DSMenuBarDualLine(cpuPercent: nil, memoryPercent: nil)))
        case .network:
            return MenuBarReading(graphic: .network(DSMenuBarNetwork(uploadBytesPerSecond: nil, downloadBytesPerSecond: nil)))
        case .battery, .cpu, .memory, .iconOnly, .gpu: return MenuBarReading()
        }
    }

    /// The reading `metric` draws from `values`.
    mutating func reading(metric: MenuBarMetric, _ values: MenuBarValues, facts: MachineFacts = .current) -> MenuBarReading {
        let cpu = StatusItemPresentation.wholePercentValue(values.cpu)
        let memory = StatusItemPresentation.wholePercentValue(values.memory)
        switch metric {
        case .cpu: return MenuBarReading(cpuPercent: cpu)
        case .memory: return MenuBarReading(memoryPercent: memory)
        case .cpuGraph:
            if let value = values.cpu, value.isFinite {
                cpuHistory.append(value)
                if cpuHistory.count > DSMenuBarSparkline.sampleCount { cpuHistory.removeFirst() }
            }
            return MenuBarReading(cpuPercent: cpu, graphic: .sparkline(DSMenuBarSparkline(samples: cpuHistory)))
        case .cpuMemory:
            let lines = DSMenuBarDualLine(cpuPercent: values.cpu, memoryPercent: values.memory)
            return MenuBarReading(cpuPercent: cpu, memoryPercent: memory, graphic: .dual(lines))
        case .cores:
            guard let cores = values.cores, !cores.isEmpty else { return Self.placeholder(metric: metric, facts: facts) }
            let load = { (kind: CPUCoreKind) in cores.filter { $0.kind == kind }.map { $0.usagePercent ?? .nan } }
            let bars = DSMenuBarCoreBars(superCores: load(.superCore), performance: load(.performance), efficiency: load(.efficiency),
                                         other: load(.unknown))
            return MenuBarReading(cpuPercent: cpu, graphic: .cores(bars))
        case .network:
            let rates = DSMenuBarNetwork(uploadBytesPerSecond: values.upload, downloadBytesPerSecond: values.download)
            return MenuBarReading(graphic: .network(rates))
        case .gpu: return MenuBarReading(gpuPercent: StatusItemPresentation.wholePercentValue(values.gpu))
        case .battery, .iconOnly: return MenuBarReading()
        }
    }
}

/// What a menu bar reading is built from: CPU (total and per core) and the network rates as
/// means over the samples since the previous reading, memory as of the latest (`MenuBarFeed`).
/// Nil where nothing was measured.
struct MenuBarValues: Equatable {
    var cpu: Double?
    /// Memory used, 0...100.
    var memory: Double?
    var cores: [CPUCoreStats]?
    var download: Double?
    var upload: Double?
    /// The accelerator's utilisation, 0...100, a mean like the CPU's.
    var gpu: Double?
}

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
    /// Graphic styles: the item's image (`symbols` is empty). Only the sparkline has a title
    /// after it (the percentage); the other graphic styles are the image alone.
    var graphic: MenuBarGraphic? = nil
    /// Developer mode's composition: one content per style, left to right, drawn side by side
    /// in one image (`DSMenuBarComposition`); the tooltip and the accessibility value say them all.
    var parts: [StatusItemContent] = []
    /// A part's room for its glyph when it is wider than the glyph shown (the battery keeps
    /// room for the charging bolt); nil: the glyph's own width.
    var glyphWidth: CGFloat? = nil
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

    /// Glyph candidates, the charging bolt or the graphic changed.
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
    /// A grid, as the panel draws the GPU's matrix (SF Symbols has no GPU), outlined like the
    /// CPU and memory glyphs and on whole pixels at 1x.
    static let gpuSymbols = ["squareshape.split.3x3", "circle.grid.3x3", "chart.bar"]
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

    static func content(metric: MenuBarMetric, battery: BatterySnapshot, reading: MenuBarReading?) -> StatusItemContent {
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
            return number(cpuSymbols, reading?.cpuPercent, toolTip: L10n.statusItemCPUToolTip(percentage:),
                          spoken: L10n.statusItemCPUAccessibilityValue(percentage:))
        case .memory:
            return number(memorySymbols, reading?.memoryPercent, toolTip: L10n.statusItemMemoryToolTip(percentage:),
                          spoken: L10n.statusItemMemoryAccessibilityValue(percentage:))
        case .gpu:
            return number(gpuSymbols, reading?.gpuPercent, toolTip: L10n.statusItemGPUToolTip(percentage:),
                          spoken: L10n.statusItemGPUAccessibilityValue(percentage:))
        case .cpuGraph, .cores:
            let percentage = reading?.cpuPercent.map { MonitorFormat.integerPercent($0) }
            // The sparkline rescales to 25 / 50 / 100 %, so its height alone does not say how
            // busy the Mac is: the percentage follows it as the ordinary title (FINAL-SPEC O5,
            // "23%" after the line). The core bars carry their own scale and have no title.
            let title = metric == .cpuGraph ? reading?.cpuPercent.map { " " + paddedPercent($0) } ?? placeholderTitle : ""
            return StatusItemContent(
                symbols: [], title: title,
                toolTip: L10n.statusItemCPUToolTip(percentage: percentage),
                accessibilityValue: L10n.statusItemCPUAccessibilityValue(percentage: percentage),
                showsChargingIndicator: false,
                graphic: reading?.graphic ?? MenuBarReadingBuilder.placeholder(metric: metric).graphic)
        case .cpuMemory:
            let cpu = reading?.cpuPercent.map { MonitorFormat.integerPercent($0) }
            let memory = reading?.memoryPercent.map { MonitorFormat.integerPercent($0) }
            let text = L10n.statusItemCPUMemory(cpu: cpu, memory: memory)
            return StatusItemContent(
                symbols: [], title: "", toolTip: text, accessibilityValue: text, showsChargingIndicator: false,
                graphic: reading?.graphic ?? MenuBarReadingBuilder.placeholder(metric: metric).graphic)
        case .network:
            let rates = reading?.network
            let text = L10n.statusItemNetwork(upload: rates?.upload?.text, download: rates?.download?.text)
            return StatusItemContent(
                symbols: [], title: "", toolTip: text, accessibilityValue: text, showsChargingIndicator: false,
                graphic: reading?.graphic ?? MenuBarReadingBuilder.placeholder(metric: metric).graphic)
        case .iconOnly:
            return StatusItemContent(
                symbols: BatteryPresentation.noBatterySymbols,
                title: "",
                toolTip: L10n.appName,
                accessibilityValue: L10n.appName,
                showsChargingIndicator: false)
        }
    }

    /// A glyph and a whole percentage (CPU, memory, GPU); the placeholder until it is measured.
    private static func number(_ symbols: [String], _ value: Int?, toolTip: (String?) -> String,
                               spoken: (String?) -> String) -> StatusItemContent {
        let percentage = value.map { MonitorFormat.integerPercent($0) }
        return StatusItemContent(symbols: symbols, title: value.map { " " + paddedPercent($0) } ?? placeholderTitle,
                                 toolTip: toolTip(percentage), accessibilityValue: spoken(percentage),
                                 showsChargingIndicator: false)
    }

    /// The battery glyph with the charging bolt beside it (`StatusItemImageCache`): the room a
    /// composed battery keeps for its glyph, so plugging in does not move what follows.
    static let chargingGlyphSize = CGSize(width: 32, height: 14)

    /// What the menu bar shows for `items`, left to right, with `readings` in the same order.
    /// One style is exactly that style's content; several are developer mode's composition:
    /// each style's content as a part of one image, and what each shows said in the same
    /// order in the tooltip and to VoiceOver (the icon, and a Mac without a battery, say nothing).
    static func content(items: [MenuBarMetric], battery: BatterySnapshot, readings: [MenuBarReading]?) -> StatusItemContent {
        guard items.count > 1 else { return content(metric: items.first ?? .iconOnly, battery: battery, reading: readings?.first) }
        return composed(items: items, battery: battery, readings: readings)
    }

    /// `items` as parts of one image, however many there are.
    static func composed(items: [MenuBarMetric], battery: BatterySnapshot, readings: [MenuBarReading]?) -> StatusItemContent {
        func reading(_ index: Int) -> MenuBarReading? {
            readings.flatMap { $0.indices.contains(index) ? $0[index] : nil }
        }
        let hasBattery = battery.availability != .absent
        var parts: [StatusItemContent] = []
        var spoken: [String] = []
        for (index, item) in items.enumerated() {
            var part = content(metric: item, battery: battery, reading: reading(index))
            if item == .battery && hasBattery {
                part.glyphWidth = chargingGlyphSize.width
                let status = BatteryPresentation.status(battery)
                spoken.append(BatteryPresentation.percentage(battery).map { L10n.statusItemBatteryPart($0, status: status) } ?? status)
            } else if item != .battery && item != .iconOnly {
                spoken.append(part.accessibilityValue)
            }
            parts.append(part)
        }
        return StatusItemContent(symbols: [], title: "", toolTip: L10n.statusItemComposedToolTip(spoken),
                                 accessibilityValue: L10n.statusItemComposedValue(spoken), showsChargingIndicator: false,
                                 parts: parts)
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
        if previous.symbols != next.symbols || previous.showsChargingIndicator != next.showsChargingIndicator
            || previous.graphic != next.graphic || previous.parts != next.parts {
            changes.insert(.image)
        }
        if previous.title != next.title { changes.insert(.title) }
        if previous.toolTip != next.toolTip { changes.insert(.toolTip) }
        if previous.accessibilityValue != next.accessibilityValue { changes.insert(.accessibilityValue) }
        return changes
    }
}
