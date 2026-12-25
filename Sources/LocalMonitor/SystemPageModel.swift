import Foundation
import SystemCore

/// What the System tab shows, decided without SwiftUI so the checks can assert it. Every part
/// is optional or may be empty: a reading that was not obtained removes its element and the
/// layout closes up (FINAL-SPEC O7).
struct SystemPage: Equatable {
    struct CPU: Equatable {
        /// "23" next to "%"; nil before the first usable read.
        var value: String?
        var load: DSMetaItem?
        /// What the scope draws (`ChartTime.display`), and when each sample was taken.
        var samples: [Double?]
        var times: [Date]
        /// Samples across the scope, its time labels and the range they come from.
        var capacity: Int = SystemHistory.defaultCapacity
        var axis: DSTimeAxis = .twoMinutes
        var range: ChartRange = .twoMinutes
        /// The window the heat strip spans ("10 min"): 2 minutes at the 2-minute range, the
        /// fine tier's 10 minutes at the others. Its legend says it ("last 10 min"); VoiceOver
        /// reads `historySpoken` ("last 10 minutes").
        var historyLabel: String
        var historySpoken: String = DSStrings.lastTwoMinutes
        /// An M5 chip's fastest cores; empty on every other chip.
        var superCores: [Double] = []
        var performance: [Double]
        var efficiency: [Double]
        var other: [Double]
        var heatSuper: [[Double?]] = []
        var heatPerformance: [[Double?]]
        var heatEfficiency: [[Double?]]
        var heatOther: [[Double?]]
        var top: [DSTopItem]
        var hasCores: Bool { !(superCores + performance + efficiency + other).filter { $0.isFinite }.isEmpty }
        var hasHeat: Bool { !(heatSuper + heatPerformance + heatEfficiency + heatOther).isEmpty }
    }

    struct Memory: Equatable {
        var meta: [DSMetaItem]
        var composition: DSComposition?
        var top: [DSTopItem]
    }

    struct Network: Equatable {
        var meta: [DSMetaItem]
        var download: [Double?]
        var upload: [Double?]
        var times: [Date]
        var downloadNow: Double?
        var uploadNow: Double?
        var capacity: Int = SystemHistory.defaultCapacity
        var range: ChartRange = .twoMinutes
    }

    struct GPU: Equatable {
        var value: String?
        var samples: [Double?]
        var showsMatrix: Bool
        var caption: String?
        /// What the matrix spans, for VoiceOver.
        var spokenWindow: String = DSStrings.lastTwoMinutes
    }

    struct Volume: Equatable, Identifiable {
        let id: String
        var name: String
        var usedFraction: Double?
        var usage: String
    }

    struct Disk: Equatable {
        var value: String?
        var volumes: [Volume]
        var moreVolumes: Int
        var read: String?
        var write: String?
    }

    var cpu: CPU?
    var memory: Memory?
    var network: Network?
    var gpu: GPU?
    var disk: Disk?
    var tiles: [DSTile]

    static let empty = SystemPage(tiles: [])
}

/// The System tab's two "Top" lines, built from one process snapshot (`SystemPageState` keeps
/// them per snapshot, so a system sample does not sort a few hundred groups again).
struct SystemTops: Equatable {
    var cpu: [DSTopItem] = []
    var memory: [DSTopItem] = []

    static let empty = SystemTops()
}

enum SystemPageModel {
    static let maxVolumes = 3

    static func make(snapshot: SystemSnapshot?, carried: DeltaValues, history: SystemHistory,
                     processes: ProcessSnapshot?, extras: ExtraReadings) -> SystemPage {
        make(snapshot: snapshot, carried: carried, history: history, tops: tops(processes), extras: extras)
    }

    /// The same with the "Top" lines already built (`tops`). `history` is the window of
    /// `range`; `coreHistory` the heat strip's (`SystemStore.coreWindow`, `history` itself
    /// when nil). `only` builds one section and leaves the others out (a block of a custom
    /// layout).
    static func make(snapshot: SystemSnapshot?, carried: DeltaValues, history: SystemHistory,
                     tops: SystemTops, extras: ExtraReadings, range: ChartRange = .twoMinutes,
                     coreHistory: SystemHistory? = nil, only: SystemSection? = nil) -> SystemPage {
        guard let snapshot else { return .empty }
        let displayed = SnapshotContinuity.displayed(snapshot, carried: carried)
        func wants(_ section: SystemSection) -> Bool { only == nil || only == section }
        return SystemPage(cpu: wants(.cpu) ? cpu(snapshot.cpu, displayed: displayed, history: history, processes: nil,
                                                 top: tops.cpu, range: range, coreHistory: coreHistory) : nil,
                          memory: wants(.memory) ? memory(snapshot.memory, processes: nil, top: tops.memory) : nil,
                          network: wants(.network) ? network(snapshot.network, displayed: displayed, history: history,
                                                             wifi: extras.wifi, range: range) : nil,
                          gpu: wants(.gpuDisk) ? gpu(snapshot.gpu, history: history, range: range) : nil,
                          disk: wants(.gpuDisk) ? disk(snapshot, displayed: displayed) : nil,
                          tiles: wants(.machine) ? tiles(snapshot, temperatures: extras.temperatures) : [])
    }

    /// The "Top" lines of a process snapshot. `carriedCPU` stands in for the CPU of a group
    /// that has none yet (the first sweep of a session is a baseline, `ProcessStore.carriedCPU`).
    static func tops(_ processes: ProcessSnapshot?, carriedCPU: [String: Double] = [:]) -> SystemTops {
        guard let processes else { return .empty }
        return SystemTops(cpu: cpuTop(processes, carriedCPU: carriedCPU), memory: memoryTop(processes))
    }

    static func cpuTop(_ snapshot: ProcessSnapshot, carriedCPU: [String: Double] = [:]) -> [DSTopItem] {
        snapshot.groups.compactMap { group -> (String, Double)? in
            guard let cpu = group.cpuPercent ?? carriedCPU[group.id], cpu.isFinite, cpu > 0 else { return nil }
            return (MemoryPageModel.displayName(group.name, isApp: MemoryPageModel.isApp(group.id)), cpu)
        }
        .sorted { $0.1 > $1.1 }
        .prefix(3)
        .compactMap { DSTopItem.cpu(name: $0.0, percent: $0.1) }
    }

    static func memoryTop(_ snapshot: ProcessSnapshot) -> [DSTopItem] {
        snapshot.groups.sorted { $0.footprintBytes > $1.footprintBytes }.prefix(3)
            .compactMap { DSTopItem.memory(name: MemoryPageModel.displayName($0.name, isApp: MemoryPageModel.isApp($0.id)),
                                           bytes: Double($0.footprintBytes)) }
    }

    // MARK: CPU

    /// `interval` is the sampling interval the history is recorded at now. `top`, when given,
    /// replaces the "Top" line built from `processes`.
    ///
    /// A core's load is the snapshot's own or, on the first read of a session, the one carried
    /// from the screen before (`DeltaValues.coreUsage`), so the block does not vanish for a
    /// quarter of a second on every open. Loads are whole percentages, as they are drawn: the
    /// strip is Equatable, and a change below what it shows does not redraw it.
    ///
    /// The heat strip shows `coreHistory` (the per-core values are kept for 10 minutes at
    /// most), in its 60 columns: a longer window is averaged into them (`ChartWindow.bin`).
    static func cpu(_ cpu: CPUStats?, displayed: DeltaValues, history: SystemHistory,
                    processes: ProcessSnapshot?, top: [DSTopItem]? = nil, range: ChartRange = .twoMinutes,
                    coreHistory: SystemHistory? = nil) -> SystemPage.CPU? {
        guard let cpu else { return nil }
        let cores = (cpu.cores ?? []).sorted { $0.index < $1.index }
        func now(_ kind: CPUCoreKind) -> [Double] {
            cores.filter { $0.kind == kind }.map { core in
                guard let value = core.usagePercent ?? displayed.coreUsage[core.index], value.isFinite else { return .nan }
                return value.rounded()
            }
        }
        // Heat rows follow the history's own core order (sorted by index), split by kind.
        let coreWindow = coreHistory ?? history
        let heatColumns = SystemHistory.defaultCapacity
        func heat(_ kind: CPUCoreKind) -> [[Double?]] {
            cores.enumerated().filter { $0.element.kind == kind }.map {
                ChartWindow.bin(coreWindow.coreHistory($0.offset), columns: heatColumns)
            }
        }
        let loads = [cpu.loadAverage1, cpu.loadAverage5, cpu.loadAverage15].map { $0.flatMap(MonitorFormat.loadAverage) }
        var load: DSMetaItem?
        if loads.contains(where: { $0 != nil }) {
            // The key names the windows that were read, in order.
            let windows = zip(["1", "5", "15"], loads).filter { $0.1 != nil }.map { $0.0 }
            let values = loads.compactMap { $0 }.enumerated().map { DSMetaItem.Value(text: $0.element, strong: $0.offset == 0) }
            load = DSMetaItem(key: L10n.loadKey(windows: windows), values: values)
        }
        let top = top ?? processes.map { cpuTop($0) } ?? []
        let times = history.cpuUsagePercent.timestamps
        // The window by construction (`SystemStore.coreWindow`), not from the samples' times:
        // after a sleep those span hours that the strip does not show as such.
        let heatMinutes = range == .twoMinutes ? 2 : 10
        return SystemPage.CPU(value: displayed.cpuUsagePercent.flatMap(MonitorFormat.wholeNumber),
                              load: load, samples: ChartTime.display(history.cpuUsagePercent.values), times: times,
                              capacity: history.cpuUsagePercent.capacity, axis: range.axis, range: range,
                              historyLabel: L10n.windowMinutes(heatMinutes), historySpoken: L10n.lastMinutes(heatMinutes),
                              superCores: now(.superCore), performance: now(.performance), efficiency: now(.efficiency), other: now(.unknown),
                              heatSuper: heat(.superCore), heatPerformance: heat(.performance),
                              heatEfficiency: heat(.efficiency), heatOther: heat(.unknown),
                              top: top)
    }

    /// When a chart's first reading was taken, if that is more than a twentieth of the range
    /// after the window's start: the recording does not reach back over the range yet (just
    /// launched, or the recorder just turned on). Nil when the readings fill the window.
    static func since(times: [Date], values: [Double?], range: ChartRange) -> Date? {
        guard let newest = times.last, let index = values.firstIndex(where: { $0 != nil }), index < times.count else { return nil }
        let first = times[index]
        let start = newest.addingTimeInterval(-range.seconds)
        return first.timeIntervalSince(start) > range.seconds / 20 ? first : nil
    }

    // MARK: Memory

    static func pressureItem(_ pressure: MemoryPressure) -> DSMetaItem? {
        guard let level = pressureLevel(pressure) else { return nil }
        return .level(L10n.pressureKey, .pressure(level: level), word: L10n.memoryPressureLevel(pressure))
    }

    static func pressureLevel(_ pressure: MemoryPressure) -> Int? {
        switch pressure {
        case .normal: return 1
        case .warning: return 2
        case .critical: return 3
        case .unknown: return nil
        }
    }

    /// "5.71 / 8.00 GB" with the used part emphasised.
    static func usedOfTotal(_ memory: MemoryStats) -> DSMetaItem? {
        guard memory.totalBytes > 0, let used = DSFormat.gigabytes(Double(memory.usedBytes)),
              let total = DSFormat.gigabytes(Double(memory.totalBytes)) else { return nil }
        return DSMetaItem(values: [.init(text: used, strong: true), .init(text: "/ \(total) GB")])
    }

    /// The legend's resolution: values are printed in GB with two decimals (`DSFormat.gigabytes`).
    static let compositionStep: Double = 1_073_741_824 / 100

    /// The parts are rounded to what the legend prints (0.01 GB; the bar moves by under half a
    /// point per step), so the Equatable bar is redrawn only when something it shows changed,
    /// not for the few pages that move between two samples of an idle Mac.
    ///
    /// The bar's whole is the installed RAM, as in the header ("6.02 / 8.00 GB"): the five
    /// kernel parts add up to the RAM the kernel manages, and the rest is its own part,
    /// reserved by the firmware at boot (absent when the kernel does not say what it manages).
    static func composition(_ memory: MemoryStats) -> DSComposition? {
        guard let parts = memory.composition else { return nil }
        let installed = Double(memory.totalBytes)
        func shown(_ bytes: UInt64) -> Double { (Double(bytes) / compositionStep).rounded() * compositionStep }
        let reserved = parts.usableBytes.flatMap { $0 < memory.totalBytes ? shown(memory.totalBytes - $0) : nil }
        return DSComposition(app: shown(parts.appBytes), compressed: shown(parts.compressedBytes),
                             wired: shown(parts.wiredBytes), cached: shown(parts.cachedFilesBytes),
                             free: shown(parts.freeBytes), reserved: reserved.flatMap { $0 > 0 ? $0 : nil },
                             total: installed > 0 ? installed : nil)
    }

    /// "reserved 0.56": the part of the bar the legend has no room for, in the header's GB (By
    /// kind's header line; the System tab's has no room for it, and its bar says it on hover).
    static func reservedItem(_ composition: DSComposition?) -> DSMetaItem? {
        guard let bytes = composition?.reserved, let text = DSFormat.gigabytes(bytes) else { return nil }
        return .reading(L10n.reservedKey, text)
    }

    static func memory(_ memory: MemoryStats?, processes: ProcessSnapshot?, top: [DSTopItem]? = nil) -> SystemPage.Memory? {
        guard let memory else { return nil }
        let top = top ?? processes.map { memoryTop($0) } ?? []
        return SystemPage.Memory(meta: [pressureItem(memory.pressure), usedOfTotal(memory)].compactMap { $0 },
                                 composition: composition(memory), top: top)
    }

    // MARK: Network

    /// The interface the header names: the Wi-Fi or Ethernet interface carrying the most
    /// traffic now (its current rates), so Ethernet plugged in after a day on Wi-Fi is named
    /// as soon as it moves more. Without rates (the first read of a session) or when no
    /// interface moves, the one with the most bytes since boot.
    static func primaryInterface(_ network: NetworkStats) -> NetworkInterfaceStats? {
        let eligible = (network.interfaces ?? []).filter { $0.kind != .other }
        func rate(_ interface: NetworkInterfaceStats) -> Double {
            let total = (interface.downloadBytesPerSecond ?? 0) + (interface.uploadBytesPerSecond ?? 0)
            return total.isFinite ? total : 0
        }
        func bytes(_ interface: NetworkInterfaceStats) -> UInt64 { interface.receivedBytes &+ interface.sentBytes }
        return eligible.max { a, b in
            let (ra, rb) = (rate(a), rate(b))
            return ra != rb ? ra < rb : bytes(a) < bytes(b)
        }
    }

    static func network(_ network: NetworkStats?, displayed: DeltaValues, history: SystemHistory,
                        wifi: WiFiLinkReading?, range: ChartRange = .twoMinutes) -> SystemPage.Network? {
        guard let network else { return nil }
        var meta: [DSMetaItem] = []
        let interface = primaryInterface(network)
        if let interface {
            meta.append(.note(L10n.interfaceKind(interface.kind) + " · " + interface.name))
        }
        let link = interface?.kind == .wifi ? wifi.map(wifiItems) ?? [] : []
        meta += link
        // Totals since boot only when the Wi-Fi link does not already fill the line, and those of
        // the interface the line names, not of all of them.
        let received = interface?.receivedBytes ?? network.receivedBytes
        let sent = interface?.sentBytes ?? network.sentBytes
        if link.isEmpty, let down = DSFormat.memory(Double(received)), let up = DSFormat.memory(Double(sent)) {
            meta.append(DSMetaItem(key: L10n.totalKey, values: [.init(text: "↓ " + down.spaced), .init(text: "↑ " + up.spaced)]))
        }
        let shown = ChartTime.displayMirror(download: history.networkDownloadBytesPerSecond.values,
                                            upload: history.networkUploadBytesPerSecond.values)
        return SystemPage.Network(meta: meta, download: shown.download, upload: shown.upload,
                                  times: history.networkDownloadBytesPerSecond.timestamps,
                                  downloadNow: displayed.downloadBytesPerSecond,
                                  uploadNow: displayed.uploadBytesPerSecond,
                                  capacity: history.networkDownloadBytesPerSecond.capacity, range: range)
    }

    /// "−52 dBm · 866 Mbps · ch 149": each part only when it was read. Never a network name.
    static func wifiItems(_ wifi: WiFiLinkReading) -> [DSMetaItem] {
        var items: [DSMetaItem] = []
        if let rssi = wifi.rssiDBm { items.append(.reading(nil, MonitorFormat.signedInteger(rssi) + " dBm")) }
        if let rate = wifi.transmitRateMbps, rate.isFinite, rate > 0 {
            items.append(.reading(nil, MonitorFormat.grouped(Int(min(rate, 1e9).rounded())) + " Mbps"))
        }
        if let channel = wifi.channel { items.append(.reading(L10n.channelKey, "\(channel)")) }
        return items
    }

    // MARK: GPU and disk

    /// The dot matrix shows the newest samples at 2 minutes (as many as it has columns) and
    /// a longer range averaged into its columns.
    static func gpu(_ gpu: GPUStats?, history: SystemHistory, range: ChartRange = .twoMinutes) -> SystemPage.GPU? {
        guard let gpu else { return nil }
        let name = gpu.name.flatMap { $0.isEmpty ? nil : $0 }
        let cores = gpu.coreCount.map { L10n.gpuCores($0) }
        // "1.21 GB in use": the memory the GPU holds, absent when the driver does not say.
        let memory = gpu.memoryInUseBytes.flatMap { DSFormat.memory(Double($0)) }.map { L10n.gpuMemoryInUse($0.spaced) }
        // With the memory reading the name is left out: it repeats the header's chip, and all
        // three no longer fit the half-width column ("Apple M2 · 8-core GPU · 389 M…").
        let caption = (memory != nil && cores != nil ? [cores, memory] : [name, cores, memory])
            .compactMap { $0 }.joined(separator: " · ")
        let value = gpu.utilizationPercent.flatMap(gpuPercent)
        guard value != nil || !caption.isEmpty else { return nil }
        let values = history.gpuUtilizationPercent.values
        let samples = range == .twoMinutes ? values : ChartWindow.bin(values, columns: DSDotMatrixLayout.columns)
        return SystemPage.GPU(value: value, samples: samples,
                              showsMatrix: gpu.utilizationPercent != nil, caption: caption.isEmpty ? nil : caption,
                              spokenWindow: range.axis.spokenWindow)
    }

    /// "12%"; a load above 0 that would round to 0 reads "<1%", so the value never says 0
    /// while the dot matrix lights a dot for it.
    static func gpuPercent(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        if value > 0 && value < 0.5 { return "<1%" }
        return DSFormat.percent(value)
    }

    /// `displayed` supplies the read and write rates carried across a restart
    /// (`DeltaValues`) where the snapshot has none yet. A bar's used fraction is rounded to 1/400,
    /// under a cell of the widest fine bar, so the bar is not redrawn for every write.
    static func disk(_ snapshot: SystemSnapshot, displayed: DeltaValues = .none) -> SystemPage.Disk? {
        typealias Entry = (id: String, name: String, total: UInt64, available: UInt64, isRoot: Bool)
        var entries: [Entry] = (snapshot.volumes ?? []).filter { $0.totalBytes > 0 }
            .map { ($0.id, $0.name, $0.totalBytes, $0.availableBytes, $0.isRoot) }
        if entries.isEmpty, let disk = snapshot.disk, disk.totalBytes > 0 {
            // A reader without the volume list reports the root volume only.
            entries = [("/", L10n.rootVolume, disk.totalBytes, disk.availableBytes, true)]
        }
        // The root volume first, the others in the reader's order.
        entries = entries.filter { $0.isRoot } + entries.filter { !$0.isRoot }
        let read = snapshot.diskIO.flatMap { $0.readBytesPerSecond ?? displayed.diskReadBytesPerSecond }
            .flatMap(MonitorFormat.cellRate)
        let write = snapshot.diskIO.flatMap { $0.writeBytesPerSecond ?? displayed.diskWriteBytesPerSecond }
            .flatMap(MonitorFormat.cellRate)
        guard !entries.isEmpty || read != nil || write != nil else { return nil }
        let shown = entries.prefix(maxVolumes).map { entry -> SystemPage.Volume in
            let used = entry.total - min(entry.total, entry.available)
            let fraction = (Double(used) / Double(entry.total) * 400).rounded() / 400
            return SystemPage.Volume(id: entry.id, name: entry.name, usedFraction: fraction,
                                     usage: "\(MonitorFormat.diskGigabytes(used)) / \(MonitorFormat.diskGigabytes(entry.total)) GB")
        }
        // The value is printed from the exact fraction; only the bar's is rounded.
        let rootFraction = entries.first.map { Double($0.total - min($0.total, $0.available)) / Double($0.total) }
        return SystemPage.Disk(value: rootFraction.flatMap { DSFormat.percent($0 * 100) },
                               volumes: Array(shown), moreVolumes: max(0, entries.count - maxVolumes),
                               read: read, write: write)
    }

    // MARK: Machine tiles

    static func thermalLevel(_ state: ThermalState) -> Int? {
        switch state {
        case .nominal: return 1
        case .fair: return 2
        case .serious: return 3
        case .critical: return 4
        case .unknown: return nil
        }
    }

    /// The tiles fit one row: at most `maxTiles` (Thermal 97 | 97 | 97 | rest). Low Power is
    /// shown only when it is on (a state is shown when it is abnormal); then, if both
    /// temperatures were read, they share one "SoC · SSD" tile so Uptime keeps its place.
    static let maxTiles = 4

    static func tiles(_ snapshot: SystemSnapshot, temperatures: TemperatureReadings?) -> [DSTile] {
        var tiles: [DSTile] = []
        if let level = thermalLevel(snapshot.thermalState) {
            tiles.append(DSTile(label: L10n.thermalTile, value: .ladder(.thermal(level: level),
                                                                       word: L10n.thermalLevel(snapshot.thermalState))))
        }
        let soc = temperatures?.socCelsius.flatMap { $0.isFinite ? $0 : nil }
        let ssd = temperatures?.ssdCelsius.flatMap { $0.isFinite ? $0 : nil }
        let lowPower = snapshot.isLowPowerModeEnabled
        if lowPower, let soc, let ssd,
           let socText = MonitorFormat.wholeNumber(soc), let ssdText = MonitorFormat.wholeNumber(ssd) {
            tiles.append(DSTile(label: L10n.socAndSSDTile, value: .number("\(socText) · \(ssdText)", unit: "°C")))
        } else {
            if let text = soc.flatMap(MonitorFormat.oneDecimal) {
                tiles.append(DSTile(label: L10n.socTemperatureTile, value: .number(text, unit: "°C")))
            }
            if let text = ssd.flatMap(MonitorFormat.oneDecimal) {
                tiles.append(DSTile(label: L10n.ssdTemperatureTile, value: .number(text, unit: "°C")))
            }
        }
        if lowPower {
            tiles.append(DSTile(label: L10n.lowPowerTile, value: .word(L10n.onOff(true))))
        }
        if let uptime = MonitorFormat.uptimeParts(sinceBoot(snapshot)) {
            tiles.append(DSTile(label: L10n.uptimeTile, value: .reading(uptime)))
        }
        return tiles
    }

    /// The tiles with the Uptime tile's tooltip saying since when the Mac is awake ("Awake since
    /// 07:21", or for how long when that is more than a day ago); as they are without a reading.
    static func withAwakeHelp(_ tiles: [DSTile], awakeSince: Date?, now: Date) -> [DSTile] {
        guard let awakeSince else { return tiles }
        guard let help = ActivityReadings.withinDay(awakeSince, now: now).map(L10n.awakeSinceHelp)
                ?? ActivityReadings.words(now.timeIntervalSince(awakeSince)).map(L10n.awakeForHelp) else { return tiles }
        return tiles.map { tile in
            var tile = tile
            if tile.label == L10n.uptimeTile { tile.help = help }
            return tile
        }
    }

    /// Time since boot including sleep, as `uptime` says it. `uptimeSeconds` stops while the
    /// Mac sleeps, so it stands in only when the continuous clock was not read.
    static func sinceBoot(_ snapshot: SystemSnapshot) -> Double {
        if let seconds = snapshot.secondsSinceBoot, seconds.isFinite, seconds >= 0 { return seconds }
        return snapshot.uptimeSeconds
    }
}
