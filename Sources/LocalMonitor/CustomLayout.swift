import Foundation
import CoreGraphics

// Developer mode's custom layout: tabs of blocks on a grid of 97 pt columns and 60 pt rows.
// Pure values: the store (`CustomLayoutStore`) keeps one, the panel draws it, the checks drive
// it directly. Persisted as versioned JSON; anything a reader does not know is dropped.

/// The measures of the block grid.
enum CustomGrid {
    /// A column is the tile pitch: four make the 388 pt content column of the popover.
    static let pitch: CGFloat = DSGrid.tilePitch
    /// A row holds a section's 10 pt padding above, a section header (16 + 6) over one 20 pt
    /// instrument line (the GPU's dot matrix, a tile's label over its value, a 40 pt readout
    /// without a header) and 8 pt below: the smallest block that reads like the panel's
    /// sections and tiles. Taller blocks are whole multiples, so blocks of different heights
    /// still line up. Under a rule the block starts below it, as a section does, and keeps 7.
    static let rowHeight: CGFloat = 60
    static let topPadding: CGFloat = 10
    static let bottomPadding: CGFloat = 8
    /// Space between a block's content and the rule beside it: the twin cells' 12 pt gap.
    static let gap: CGFloat = 6
    /// What a section moves down in edit mode: its keys (6 pt in, 16 high) then sit above its
    /// header, 2 pt clear of it.
    static let sectionKeyRoom: CGFloat = 14
    /// Columns in a window `width` wide: what fits inside the panel's 16 pt insets, 4 to 12.
    static func columns(width: CGFloat) -> Int {
        guard width.isFinite else { return 4 }
        return (4...12).last { panelWidth(columns: $0) <= width } ?? 4
    }

    /// The panel's width for `columns` columns (420 for the popover's four).
    static func panelWidth(columns: Int) -> CGFloat { x(columns, of: columns) + DSGrid.inset }

    /// Where column `column` of a grid `columns` wide starts (`columns`: where the grid ends).
    /// Columns are 97 pt apart in groups of four, each the popover's 388 pt column; between
    /// two groups lies the twin cells' 12 pt gutter, its rule in the middle, so sections sit
    /// side by side in a wide window, each on a group, as they are drawn in the popover.
    static func x(_ column: Int, of columns: Int) -> CGFloat {
        let gutters = CGFloat(max(0, column - 1) / 4) * DSGrid.gutter
        let half: CGFloat = column % 4 == 0 && column > 0 && column < columns ? DSGrid.gutter / 2 : 0
        return DSGrid.inset + CGFloat(column) * pitch + gutters + half
    }

    /// The least width a block `width` columns wide has for its content (between two blocks).
    static func room(width: Int) -> CGFloat { CGFloat(width) * pitch - 2 * gap }

    /// The height of a block `rows` rows high, inside its padding.
    static func contentHeight(rows: Int) -> CGFloat { CGFloat(rows) * rowHeight - topPadding - bottomPadding }
}

/// A block's size in grid cells. A section of a standard tab spans its whole row and is as
/// high as its content (`section`).
struct BlockSize: Hashable {
    var width: Int
    var height: Int

    static let section = BlockSize(width: 0, height: 0)
    var isSection: Bool { width == 0 }

    /// The one of `sizes` nearest to `width` × `height` cells; the earlier of two as near.
    static func nearest(_ sizes: [BlockSize], width: CGFloat, height: CGFloat) -> BlockSize? {
        func distance(_ size: BlockSize) -> CGFloat {
            let dx = CGFloat(size.width) - width
            let dy = CGFloat(size.height) - height
            return dx * dx + dy * dy
        }
        return sizes.min { distance($0) < distance($1) }
    }

    /// The one of `sizes` nearest to this size; itself when it is one of them.
    func nearest(in sizes: [BlockSize]) -> BlockSize {
        sizes.contains(self) ? self : Self.nearest(sizes, width: CGFloat(width), height: CGFloat(height)) ?? self
    }
}

/// Where the library lists a block.
enum BlockCategory: Hashable {
    case system, memory, network, power, devices
    /// The sections of a standard tab.
    case tab(MonitorPage)

    static var all: [BlockCategory] { [.system, .memory, .network, .power, .devices] + MonitorPage.allCases.map { .tab($0) } }
}

/// Every block a layout can hold. Raw values are the JSON names: never rename one.
enum BlockKind: String, CaseIterable {
    // The sections of the standard tabs, in their order there.
    case systemCPU = "system.cpu", systemMemory = "system.memory", systemNetwork = "system.network"
    case systemGPUDisk = "system.gpuDisk", systemMachine = "system.machine"
    case memoryUsed = "memory.used", memoryApps = "memory.apps", memoryTable = "memory.table"
    case powerBattery = "power.battery", powerFlow = "power.flow", powerHistory = "power.history"
    case powerHealth = "power.health", powerElectrical = "power.electrical", powerNotes = "power.notes"
    case devicesPhone = "devices.phone", devicesBluetooth = "devices.bluetooth", devicesUSB = "devices.usb"
    case devicesDisplays = "devices.displays", devicesAudio = "devices.audio"
    case devicesControllers = "devices.controllers", devicesNote = "devices.note"
    // Compact blocks: the instruments of those sections on the grid, at smaller sizes too.
    case cpu, cores, heat, gpu, machine, topCPU, topMemory
    case memory, composition, treemap, processes
    case network, disk
    case battery, flow, powerChart, health, electrical
    case accessories, devices
    // The activity readings (`ActivitySampler`), each in the form of the instruments above.
    case gpuApps, thermalPressure, sleepWake, inputIdle
    case processCounts
    case purgeable
    case capture

    /// The sections of a standard tab, in its order: the Default layout's tab for that page.
    static func sections(of page: MonitorPage) -> [BlockKind] {
        allCases.filter { $0.category == .tab(page) }
    }

    var isSection: Bool { sizes == [.section] }

    var category: BlockCategory {
        switch self {
        case .systemCPU, .systemMemory, .systemNetwork, .systemGPUDisk, .systemMachine: return .tab(.system)
        case .memoryUsed, .memoryApps, .memoryTable: return .tab(.memory)
        case .powerBattery, .powerFlow, .powerHistory, .powerHealth, .powerElectrical, .powerNotes: return .tab(.power)
        case .devicesPhone, .devicesBluetooth, .devicesUSB, .devicesDisplays, .devicesAudio, .devicesControllers, .devicesNote:
            return .tab(.devices)
        case .cpu, .cores, .heat, .gpu, .machine, .topCPU, .topMemory, .gpuApps, .thermalPressure, .sleepWake, .inputIdle:
            return .system
        case .memory, .composition, .treemap, .processes, .processCounts: return .memory
        case .network, .disk, .purgeable: return .network
        case .battery, .flow, .powerChart, .health, .electrical: return .power
        case .accessories, .devices, .capture: return .devices
        }
    }

    /// The sizes the block can take, the first its default. The smaller ones are the same
    /// instrument reduced (a shorter gauge, a narrower chart); each is drawn to fit the least
    /// room a block of that width has (`CustomGrid.room`), in both languages.
    var sizes: [BlockSize] {
        func sizes(_ list: [(Int, Int)]) -> [BlockSize] { list.map { BlockSize(width: $0.0, height: $0.1) } }
        switch self {
        case .cpu, .memory: return sizes([(4, 2), (2, 2), (8, 2)])
        case .cores, .devices: return sizes([(4, 2), (4, 3)])
        case .heat: return sizes([(4, 2), (4, 1), (4, 3)])
        case .gpu: return sizes([(2, 1), (2, 2)])
        case .machine: return sizes([(4, 1), (2, 1), (1, 1)])
        case .topCPU, .topMemory: return sizes([(4, 1)])
        case .flow: return sizes([(4, 2)])
        case .composition: return sizes([(4, 1), (4, 2), (2, 1)])
        case .treemap: return sizes([(4, 3), (4, 4)])
        case .processes: return sizes([(4, 3), (4, 2), (4, 4)])
        case .network, .powerChart: return sizes([(4, 2), (8, 2)])
        case .disk: return sizes([(2, 2), (2, 1), (4, 2)])
        case .battery: return sizes([(4, 1), (4, 2), (2, 2)])
        case .health: return sizes([(4, 2), (4, 1), (2, 1)])
        case .electrical: return sizes([(4, 1), (2, 1)])
        case .accessories: return sizes([(4, 2), (4, 1)])
        case .gpuApps: return sizes([(4, 1)])
        case .thermalPressure: return sizes([(2, 1)])
        case .sleepWake: return sizes([(4, 1), (2, 1), (4, 2)])
        case .inputIdle: return sizes([(1, 1)])
        case .processCounts: return sizes([(2, 1), (4, 1)])
        case .purgeable: return sizes([(2, 2), (4, 2)])
        case .capture: return sizes([(4, 1), (2, 2)])
        default: return [.section]
        }
    }

    /// Whether the block draws a chart with a 2m / 10m / 1h / 24h range at `size`: the
    /// System and Memory charts, wide enough for the range toggle beside their name.
    func hasRange(_ size: BlockSize) -> Bool {
        switch self {
        case .cpu, .memory, .network: return size.width >= 4
        default: return false
        }
    }

    /// What the block needs read while it is visible. A block that reads processes, the
    /// Wi-Fi link or the temperatures also asks for the system reads they ride on; purgeable
    /// space is read only for the block that shows it.
    var demand: SamplingDemand {
        switch self {
        case .systemCPU, .systemMemory, .topCPU, .topMemory: return SamplingDemand(system: true, processes: .tops)
        case .systemNetwork: return SamplingDemand(system: true, link: true)
        case .systemMachine, .machine: return SamplingDemand(system: true, sensors: true)
        // The note under the process list counts processes and threads.
        case .memoryApps, .memoryTable: return SamplingDemand(system: true, processes: .list, activity: true)
        case .treemap, .processes: return SamplingDemand(system: true, processes: .list)
        case .systemGPUDisk, .memoryUsed, .cpu, .cores, .heat, .gpu, .memory, .composition, .network, .disk:
            return SamplingDemand(system: true)
        case .powerBattery, .powerFlow, .powerHistory, .powerHealth, .powerElectrical, .powerNotes, .battery,
             .flow, .powerChart, .health, .electrical:
            return SamplingDemand(power: true)
        case .devicesPhone: return SamplingDemand(devices: true)
        case .devicesBluetooth: return SamplingDemand(accessories: true, peripherals: true)
        case .devicesUSB, .devicesDisplays, .devicesAudio, .devicesControllers: return SamplingDemand(peripherals: true)
        case .devicesNote: return .none
        case .accessories: return SamplingDemand(accessories: true)
        case .devices: return SamplingDemand(devices: true, peripherals: true)
        case .gpuApps: return SamplingDemand(gpuApps: true)
        // The sleep and wake band is the recorder's history: no read of its own.
        case .thermalPressure, .sleepWake, .inputIdle, .processCounts: return SamplingDemand(activity: true)
        case .purgeable: return SamplingDemand(system: true, purgeable: true)
        case .capture: return SamplingDemand(capture: true)
        }
    }

    var name: String { L10n.blockName(self) }
}

extension SamplingDemand {
    /// The reads a demand stands for, as the footer of a custom layout names them.
    enum Source: CaseIterable {
        case system, processes, link, sensors, power, devices, accessories, peripherals
        case activity, gpuApps, capture, purgeable
    }

    var sources: [Source] {
        Source.allCases.filter { source in
            switch source {
            case .system: return system
            case .processes: return processes != nil
            case .link: return link
            case .sensors: return sensors
            case .power: return power
            case .devices: return devices
            case .accessories: return accessories
            case .peripherals: return peripherals
            case .activity: return activity
            case .gpuApps: return gpuApps
            case .capture: return capture
            case .purgeable: return purgeable
            }
        }
    }
}

/// One block on a tab.
struct LayoutItem: Identifiable {
    /// For the views and the edits only: never stored, new on every load.
    var id = UUID()
    var kind: BlockKind
    var size: BlockSize
    /// The chart range of a block with a chart (`BlockKind.hasRange`).
    var range: ChartRange = .twoMinutes

    init(_ kind: BlockKind, size: BlockSize? = nil, range: ChartRange = .twoMinutes) {
        self.kind = kind
        self.size = size ?? kind.sizes[0]
        self.range = range
    }
}

extension LayoutItem: Equatable {
    /// Two items are the same block when they show the same thing; the identity is the views'.
    static func == (lhs: LayoutItem, rhs: LayoutItem) -> Bool {
        lhs.kind == rhs.kind && lhs.size == rhs.size && lhs.range == rhs.range
    }
}

/// A tab of blocks.
struct LayoutTab: Identifiable {
    var id = UUID()
    /// The name the user gave it; empty for a standard tab's own name in the app's language.
    var name = ""
    /// The standard tab it was made from (the Default layout's), for its name.
    var page: MonitorPage?
    var items: [LayoutItem] = []

    var title: String { name.isEmpty ? (page?.label ?? L10n.newTab) : name }

    /// A standard tab's live value ("Power 82%"), with the room the standard strip keeps for it,
    /// while this tab is made from that tab and keeps its name: the Default layout's strip reads
    /// as the standard one. A renamed or new tab shows none.
    func stripValue(_ values: PanelTabValues) -> (value: String?, field: Int?) {
        guard name.isEmpty, let page else { return (nil, nil) }
        return (values.value(for: page), PanelChromeModel.valueField(page))
    }

    var demand: SamplingDemand { SamplingDemand.union(items.map { $0.kind.demand }) }
}

extension LayoutTab: Equatable {
    static func == (lhs: LayoutTab, rhs: LayoutTab) -> Bool {
        lhs.name == rhs.name && lhs.page == rhs.page && lhs.items == rhs.items
    }
}

/// The whole layout: at least one tab.
struct CustomLayout: Equatable {
    static let version = 1
    static let maxTabs = 8
    static let maxItems = 40
    static let maxNameLength = 24

    var tabs: [LayoutTab]

    /// The Default layout: the four standard tabs, each made of its sections in their order, so
    /// turning developer mode on changes nothing on screen until the layout is edited.
    static var standard: CustomLayout {
        CustomLayout(tabs: MonitorPage.allCases.map { page in
            LayoutTab(page: page, items: BlockKind.sections(of: page).map { LayoutItem($0) })
        })
    }

    // MARK: JSON

    private struct File: Codable {
        var version: Int
        var tabs: [Tab]
    }

    private struct Tab: Codable {
        var name: String?
        var page: String?
        var items: [Item]
    }

    private struct Item: Codable {
        var kind: String
        var w: Int?
        var h: Int?
        var range: String?
    }

    /// The layout as JSON: what is stored and what Copy Layout puts on the pasteboard.
    var json: Data {
        let tabs = self.tabs.map { tab in
            Tab(name: tab.name.isEmpty ? nil : tab.name, page: tab.page?.rawValue, items: tab.items.map { item in
                Item(kind: item.kind.rawValue, w: item.size.isSection ? nil : item.size.width,
                     h: item.size.isSection ? nil : item.size.height,
                     range: item.kind.hasRange(item.size) ? item.range.argument : nil)
            })
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return (try? encoder.encode(File(version: Self.version, tabs: tabs))) ?? Data()
    }

    /// A layout read from JSON, validated: blocks of an unknown kind are dropped, a size its
    /// kind does not take becomes the nearest one it does (a size a later version dropped
    /// keeps the block), names are trimmed, and there are at most `maxTabs` tabs of at most
    /// `maxItems` blocks. Nil for anything that is not a layout of this version with a tab.
    static func decode(_ data: Data) -> CustomLayout? {
        guard let file = try? JSONDecoder().decode(File.self, from: data), file.version == version else { return nil }
        let tabs = file.tabs.prefix(maxTabs).map { tab -> LayoutTab in
            let items = tab.items.compactMap { item -> LayoutItem? in
                guard let kind = BlockKind(rawValue: item.kind) else { return nil }
                let size = item.w == nil && item.h == nil ? kind.sizes[0] : BlockSize(width: item.w ?? 0, height: item.h ?? 0)
                return LayoutItem(kind, size: size.nearest(in: kind.sizes),
                                  range: item.range.flatMap { ChartRange(argument: $0) } ?? .twoMinutes)
            }
            let name = String((tab.name ?? "").trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxNameLength))
            return LayoutTab(name: name, page: tab.page.flatMap { MonitorPage(rawValue: $0) }, items: Array(items.prefix(maxItems)))
        }
        return tabs.isEmpty ? nil : CustomLayout(tabs: Array(tabs))
    }
}

extension ChartRange {
    /// "2m", "10m", "1h", "24h": the inverse of `init(argument:)`.
    var argument: String {
        switch self {
        case .twoMinutes: return "2m"
        case .tenMinutes: return "10m"
        case .oneHour: return "1h"
        case .oneDay: return "24h"
        }
    }
}

// MARK: - Packing

/// Where a block sits: its first column and row, and the columns and rows it spans.
struct GridPlacement: Equatable {
    var column: Int
    var row: Int
    var width: Int
    var height: Int
    /// A section: the whole row, as high as its content.
    var isSection = false
}

/// Dense packing over a fixed number of columns: each block in turn takes the first free
/// place, top to bottom and left to right, where it fits, so a small block fills a hole that
/// an earlier wide block left. A block wider than the grid is narrowed to it. Sections fill
/// rows of their own: a group of four columns each from two groups on (side by side, in
/// order), else the whole row. A run of sections, or of compact blocks, starts below
/// everything before it, so nothing is placed above a block that comes before it in another
/// run.
enum GridPacker {
    static func pack(_ sizes: [BlockSize], columns: Int) -> [GridPlacement] {
        pack(sizes, columns: columns, hidden: []).compactMap { $0 }
    }

    /// The same with the blocks at `hidden` left out (nil): they take no place, so the next
    /// section takes theirs, but they still end their run, so the compact blocks after one
    /// keep the columns they have when it shows.
    static func pack(_ sizes: [BlockSize], columns: Int, hidden: Set<Int>) -> [GridPlacement?] {
        let columns = max(1, columns)
        let sectionWidth = columns >= 8 ? 4 : columns
        var taken: [[Bool]] = []
        var top = 0
        var sectionRun: Bool?
        func fits(row: Int, column: Int, width: Int, height: Int) -> Bool {
            for r in row..<(row + height) where r < taken.count {
                for c in column..<(column + width) where taken[r][c] { return false }
            }
            return true
        }
        return sizes.enumerated().map { index, size -> GridPlacement? in
            if sectionRun != size.isSection {
                sectionRun = size.isSection
                top = taken.count
            }
            guard !hidden.contains(index) else { return nil }
            let width = size.isSection ? sectionWidth : min(max(1, size.width), columns)
            let height = size.isSection ? 1 : max(1, size.height)
            var row = top
            while true {
                for column in 0...(columns - width) where fits(row: row, column: column, width: width, height: height) {
                    while taken.count < row + height { taken.append([Bool](repeating: false, count: columns)) }
                    for r in row..<(row + height) {
                        for c in column..<(column + width) { taken[r][c] = true }
                    }
                    return GridPlacement(column: column, row: row, width: width, height: height, isSection: size.isSection)
                }
                row += 1
            }
        }
    }
}
