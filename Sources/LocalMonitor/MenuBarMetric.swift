import Foundation
import Combine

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

    /// The cheapest reader that has what a style shows.
    enum Reader: Equatable {
        /// Nothing is sampled (battery uses power events, icon only shows a glyph).
        case none
        /// `SystemLoadReader`: total CPU and memory in one host call each (about 20 µs).
        case load
        /// `SystemReader`: per-core loads and network rates (about 1 ms per read).
        case system
    }

    var label: String { L10n.menuBarMetric(self) }

    /// Which background reader a style needs while the panel is closed. Core bars and network
    /// use the full `SystemReader`, the only public reader of per-core ticks and interface
    /// counters: each of its reads also covers the GPU registry entry, memory, the disk I/O
    /// drivers and, every 10 s, the volume list (about 1.1-1.4 ms a read on an M2, against
    /// 0.05 ms for the load reader of the CPU and memory styles). Nothing of that extra is
    /// shown or kept. A narrow per-core and per-interface reader belongs in SystemCore.
    var reader: Reader {
        switch self {
        case .cpu, .memory, .cpuGraph, .cpuMemory: return .load
        case .cores, .network: return .system
        case .battery, .iconOnly: return .none
        }
    }

    /// Everything but battery and icon only reads in the background while the panel is closed.
    var needsLoadSampling: Bool { reader != .none }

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
