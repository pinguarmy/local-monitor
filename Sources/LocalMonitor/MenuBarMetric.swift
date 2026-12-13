import Foundation
import Combine
import SystemCore

/// What the menu bar item shows. Raw values are stored in UserDefaults and double as
/// `--menu-bar-metric` arguments, so they must not be renamed; new styles get short ones.
/// The order is the order of the ellipsis menu.
enum MenuBarMetric: String, CaseIterable {
    case battery
    case cpu
    case cpuGraph
    case cores
    case memory
    case cpuMemory
    case network
    case iconOnly

    var label: String { L10n.menuBarMetric(self) }

    /// What the style needs read while nothing else reads (the recorder off and the panel
    /// closed): CPU and memory for the numbers and the two lines, the per-core ticks for the
    /// core bars (they also give the total), the interface counters for network; nothing for
    /// battery and icon only. Each is a few kernel calls; the GPU registry, the disk drivers
    /// and the volume list are left out.
    var parts: SystemReadParts {
        switch self {
        case .cpu, .memory, .cpuGraph, .cpuMemory: return [.cpu, .memory]
        case .cores: return .cpu
        case .network: return .network
        case .battery, .iconOnly: return []
        }
    }

    /// Everything but battery and icon only shows a live reading.
    var needsLoadSampling: Bool { !parts.isEmpty }

    /// Styles drawn as one template image (`MenuBarGraphic`) instead of a glyph and a title.
    var isGraphic: Bool {
        switch self {
        case .cpuGraph, .cores, .cpuMemory, .network: return true
        case .battery, .cpu, .memory, .iconOnly: return false
        }
    }

    /// Without a stored choice: battery on a Mac that has one, otherwise CPU. A battery read
    /// failure (`.unknown`) still counts as having a battery.
    static func defaultMetric(hasBattery: Bool) -> MenuBarMetric {
        hasBattery ? .battery : .cpu
    }

    /// A stored raw value wins when it is valid; anything else falls back to the default.
    static func resolve(stored: String?, hasBattery: Bool) -> MenuBarMetric {
        stored.flatMap { MenuBarMetric(rawValue: $0) } ?? defaultMetric(hasBattery: hasBattery)
    }
}

/// The user's menu bar choice. Only an explicit selection is written to UserDefaults
/// (key `MenuBarMetric`); a harness override is applied for this run and never persisted.
@MainActor
final class MenuBarSettings: ObservableObject {
    static let defaultsKey = "MenuBarMetric"

    @Published private(set) var metric: MenuBarMetric
    private let defaults: UserDefaults
    private let persists: Bool

    init(defaults: UserDefaults = .standard, hasBattery: Bool, override: MenuBarMetric? = nil) {
        self.defaults = defaults
        persists = override == nil
        metric = override ?? MenuBarMetric.resolve(stored: defaults.string(forKey: Self.defaultsKey), hasBattery: hasBattery)
    }

    func select(_ metric: MenuBarMetric) {
        guard metric != self.metric else { return }
        self.metric = metric
        if persists { defaults.set(metric.rawValue, forKey: Self.defaultsKey) }
    }
}
