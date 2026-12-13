import Foundation
import Combine
import SystemCore

/// What the menu bar item shows. Raw values are stored in UserDefaults and double as
/// `--menu-bar-metric` arguments, so they must not be renamed; new styles get short ones.
/// The order is the order of the ellipsis menu, which does not offer the GPU number: that one
/// is drawn only in developer mode's composition.
enum MenuBarMetric: String, CaseIterable {
    case battery
    case cpu
    case cpuGraph
    case cores
    case memory
    case cpuMemory
    case network
    case iconOnly
    case gpu

    var label: String { L10n.menuBarMetric(self) }

    /// What the style needs read while nothing else reads (the recorder off and the panel
    /// closed): CPU and memory for the numbers and the two lines, the per-core ticks for the
    /// core bars (they also give the total), the interface counters for network, the
    /// accelerator's statistics for the GPU number; nothing for battery and icon only. Each is
    /// a few kernel or registry calls; the disk drivers and the volume list are left out, and
    /// the GPU too unless its number is shown.
    var parts: SystemReadParts {
        switch self {
        case .cpu, .memory, .cpuGraph, .cpuMemory: return [.cpu, .memory]
        case .cores: return .cpu
        case .network: return .network
        case .gpu: return .gpu
        case .battery, .iconOnly: return []
        }
    }

    /// Everything but battery and icon only shows a live reading.
    var needsLoadSampling: Bool { !parts.isEmpty }

    /// Styles drawn as one template image (`MenuBarGraphic`) instead of a glyph and a title.
    var isGraphic: Bool {
        switch self {
        case .cpuGraph, .cores, .cpuMemory, .network: return true
        case .battery, .cpu, .memory, .iconOnly, .gpu: return false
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

    /// What a style measures. Developer mode's menu bar shows each at most once, in one of its
    /// styles: a composition is a list of styles of different families.
    enum Family: CaseIterable {
        case cpu, memory, gpu, network, battery, icon

        /// The styles that draw it, the first the one it is added with.
        var styles: [MenuBarMetric] { MenuBarMetric.allCases.filter { $0.family == self } }
        var label: String { L10n.menuBarFamily(self) }
    }

    var family: Family {
        switch self {
        case .cpu, .cpuGraph, .cores: return .cpu
        case .memory, .cpuMemory: return .memory
        case .gpu: return .gpu
        case .network: return .network
        case .battery: return .battery
        case .iconOnly: return .icon
        }
    }

    /// Developer mode's menu bar from a list of styles: in their order, one per family (the
    /// first of a family wins); nil when none is left.
    static func composition(_ styles: [MenuBarMetric]) -> [MenuBarMetric]? {
        var families: [Family] = []
        let kept = styles.filter { style in
            defer { families.append(style.family) }
            return !families.contains(style.family)
        }
        return kept.isEmpty ? nil : kept
    }

    /// The same from raw values ("cpuGraph"); unknown names are dropped.
    static func composition(names: [String]) -> [MenuBarMetric]? {
        composition(names.compactMap { MenuBarMetric(rawValue: $0) })
    }

    /// What a composition needs read: every style's parts.
    static func parts(of styles: [MenuBarMetric]) -> SystemReadParts {
        styles.reduce(into: SystemReadParts()) { $0.formUnion($1.parts) }
    }
}

/// The user's menu bar choice. Only an explicit selection is written to UserDefaults
/// (key `MenuBarMetric`); a harness override is applied for this run and never persisted.
/// Developer mode's composition (several styles side by side) is stored apart, as a JSON
/// array of raw values (key `MenuBarItems`), and checked when read (`MenuBarMetric.composition`).
@MainActor
final class MenuBarSettings: ObservableObject {
    static let defaultsKey = "MenuBarMetric"
    static let itemsKey = "MenuBarItems"
    /// The app's settings, for the pin keys of edit mode (`BlockKind.menuBarStyle`); nil in
    /// previews and checks that do not set it.
    static weak var forPinKeys: MenuBarSettings?

    @Published private(set) var metric: MenuBarMetric
    /// Developer mode's styles, left to right; nil until the user composes one (or after
    /// Reset): developer mode then shows the single style (`items`).
    @Published private(set) var composed: [MenuBarMetric]?
    private let defaults: UserDefaults
    private let persists: Bool
    private let persistsItems: Bool

    /// `itemsOverride` (`--menu-bar-items`) is shown and edited for this run, never stored.
    init(defaults: UserDefaults = .standard, hasBattery: Bool, override: MenuBarMetric? = nil,
         itemsOverride: [MenuBarMetric]? = nil) {
        self.defaults = defaults
        persists = override == nil
        persistsItems = itemsOverride == nil
        metric = override ?? MenuBarMetric.resolve(stored: defaults.string(forKey: Self.defaultsKey), hasBattery: hasBattery)
        composed = itemsOverride ?? defaults.data(forKey: Self.itemsKey).flatMap(Self.decode)
    }

    func select(_ metric: MenuBarMetric) {
        guard metric != self.metric else { return }
        self.metric = metric
        if persists { defaults.set(metric.rawValue, forKey: Self.defaultsKey) }
    }

    /// What developer mode's menu bar shows, left to right.
    var items: [MenuBarMetric] { composed ?? [metric] }

    /// What the menu bar shows: the composition in developer mode, the single style otherwise.
    func shown(developerMode: Bool) -> [MenuBarMetric] { developerMode ? items : [metric] }

    /// Developer mode's composition, checked; nil (or nothing valid) goes back to the single style.
    func setItems(_ items: [MenuBarMetric]?) {
        let next = items.flatMap { MenuBarMetric.composition($0) }
        guard next != composed else { return }
        composed = next
        guard persistsItems else { return }
        if let next {
            defaults.set(Self.encode(next), forKey: Self.itemsKey)
        } else {
            defaults.removeObject(forKey: Self.itemsKey)
        }
    }

    /// Adds a style at the right end, or removes its metric when that is shown; the last one stays.
    func toggle(_ style: MenuBarMetric) {
        if items.contains(where: { $0.family == style.family }) {
            guard items.count > 1 else { return }
            setItems(items.filter { $0.family != style.family })
        } else {
            setItems(items + [style])
        }
    }

    /// A block's pin key: shows its style, in place of another style of its metric or at the
    /// right end; pressed again, takes it away.
    func pin(_ style: MenuBarMetric) {
        if items.contains(where: { $0.family == style.family && $0 != style }) { choose(style) } else { toggle(style) }
    }

    /// Draws a family already shown in another of its styles, in the same place.
    func choose(_ style: MenuBarMetric) {
        setItems(items.map { $0.family == style.family ? style : $0 })
    }

    /// Moves a family one place left (-1) or right (+1).
    func move(_ family: MenuBarMetric.Family, by offset: Int) {
        guard let index = items.firstIndex(where: { $0.family == family }), items.indices.contains(index + offset) else { return }
        var next = items
        next.swapAt(index, index + offset)
        setItems(next)
    }

    static func encode(_ items: [MenuBarMetric]) -> Data {
        (try? JSONEncoder().encode(items.map { $0.rawValue })) ?? Data()
    }

    /// Anything but a JSON array of strings is nothing stored; unknown names are dropped.
    static func decode(_ data: Data) -> [MenuBarMetric]? {
        (try? JSONDecoder().decode([String].self, from: data)).flatMap { MenuBarMetric.composition(names: $0) }
    }
}

extension BlockKind {
    /// The menu bar style a block's pin key shows (edit mode); nil for a block whose reading
    /// the menu bar has no style for.
    var menuBarStyle: MenuBarMetric? {
        switch self {
        case .cpu, .systemCPU: return .cpuGraph
        case .cores: return .cores
        case .memory, .systemMemory, .memoryUsed: return .memory
        case .gpu, .systemGPUDisk: return .gpu
        case .network, .systemNetwork: return .network
        case .battery, .powerBattery: return .battery
        default: return nil
        }
    }
}
