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
        var samples: [Double?]
        var performance: [Double]
        var efficiency: [Double]
        var other: [Double]
        var heatPerformance: [[Double?]]
        var heatEfficiency: [[Double?]]
        var heatOther: [[Double?]]
        var top: [DSTopItem]
        var hasCores: Bool { !(performance + efficiency + other).filter { $0.isFinite }.isEmpty }
        var hasHeat: Bool { !(heatPerformance + heatEfficiency + heatOther).isEmpty }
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
        var downloadNow: Double?
        var uploadNow: Double?
    }

    struct GPU: Equatable {
        var value: String?
        var samples: [Double?]
        var showsMatrix: Bool
        var caption: String?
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

enum SystemPageModel {
    static let maxVolumes = 3

    static func make(snapshot: SystemSnapshot?, carried: DeltaValues, history: SystemHistory,
                     processes: ProcessSnapshot?, extras: ExtraReadings) -> SystemPage {
        guard let snapshot else { return .empty }
        let displayed = SnapshotContinuity.displayed(snapshot, carried: carried)
        return SystemPage(cpu: cpu(snapshot.cpu, displayed: displayed, history: history, processes: processes),
                          memory: memory(snapshot.memory, processes: processes),
                          network: network(snapshot.network, displayed: displayed, history: history, wifi: extras.wifi),
                          gpu: gpu(snapshot.gpu, history: history),
                          disk: disk(snapshot),
                          tiles: tiles(snapshot, temperatures: extras.temperatures))
    }

    // MARK: CPU

    static func cpu(_ cpu: CPUStats?, displayed: DeltaValues, history: SystemHistory,
                    processes: ProcessSnapshot?) -> SystemPage.CPU? {
        guard let cpu else { return nil }
        let cores = (cpu.cores ?? []).sorted { $0.index < $1.index }
        func now(_ kind: CPUCoreKind) -> [Double] {
            cores.filter { $0.kind == kind }.map { $0.usagePercent ?? .nan }
        }
        // Heat rows follow the history's own core order (sorted by index), split by kind.
        func heat(_ kind: CPUCoreKind) -> [[Double?]] {
            cores.enumerated().filter { $0.element.kind == kind }.map { history.coreHistory($0.offset) }
        }
        let loads = [cpu.loadAverage1, cpu.loadAverage5, cpu.loadAverage15].map { $0.flatMap(MonitorFormat.loadAverage) }
        var load: DSMetaItem?
        if loads.contains(where: { $0 != nil }) {
            // The key names the windows that were read, in order.
            let windows = zip(["1", "5", "15"], loads).filter { $0.1 != nil }.map { $0.0 }
            let values = loads.compactMap { $0 }.enumerated().map { DSMetaItem.Value(text: $0.element, strong: $0.offset == 0) }
            load = DSMetaItem(key: L10n.loadKey(windows: windows), values: values)
        }
        let top = processes.map { snapshot in
            snapshot.groups.compactMap { group -> (String, Double)? in
                guard let cpu = group.cpuPercent, cpu.isFinite, cpu > 0 else { return nil }
                return (group.name, cpu)
            }
            .sorted { $0.1 > $1.1 }
            .prefix(3)
            .compactMap { DSTopItem.cpu(name: $0.0, percent: $0.1) }
        } ?? []
        return SystemPage.CPU(value: displayed.cpuUsagePercent.flatMap(MonitorFormat.wholeNumber),
                              load: load, samples: history.cpuUsagePercent.values,
                              performance: now(.performance), efficiency: now(.efficiency), other: now(.unknown),
                              heatPerformance: heat(.performance), heatEfficiency: heat(.efficiency), heatOther: heat(.unknown),
                              top: top)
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

    static func composition(_ memory: MemoryStats) -> DSComposition? {
        guard let parts = memory.composition else { return nil }
        let total = Double(parts.usableBytes ?? memory.totalBytes)
        return DSComposition(app: Double(parts.appBytes), compressed: Double(parts.compressedBytes),
                             wired: Double(parts.wiredBytes), cached: Double(parts.cachedFilesBytes),
                             free: Double(parts.freeBytes), total: total > 0 ? total : nil)
    }

    static func memory(_ memory: MemoryStats?, processes: ProcessSnapshot?) -> SystemPage.Memory? {
        guard let memory else { return nil }
        let top = processes.map { snapshot in
            snapshot.groups.sorted { $0.footprintBytes > $1.footprintBytes }.prefix(3)
                .compactMap { DSTopItem.memory(name: $0.name, bytes: Double($0.footprintBytes)) }
        } ?? []
        return SystemPage.Memory(meta: [pressureItem(memory.pressure), usedOfTotal(memory)].compactMap { $0 },
                                 composition: composition(memory), top: top)
    }

    // MARK: Network

    /// The interface the header names: the busiest Wi-Fi or Ethernet interface.
    static func primaryInterface(_ network: NetworkStats) -> NetworkInterfaceStats? {
        (network.interfaces ?? []).filter { $0.kind != .other }
            .max { ($0.receivedBytes &+ $0.sentBytes) < ($1.receivedBytes &+ $1.sentBytes) }
    }

    static func network(_ network: NetworkStats?, displayed: DeltaValues, history: SystemHistory,
                        wifi: WiFiLinkReading?) -> SystemPage.Network? {
        guard let network else { return nil }
        var meta: [DSMetaItem] = []
        let interface = primaryInterface(network)
        if let interface {
            meta.append(.note(L10n.interfaceKind(interface.kind) + " · " + interface.name))
        }
        let link = interface?.kind == .wifi ? wifi.map(wifiItems) ?? [] : []
        meta += link
        // Totals since boot only when the Wi-Fi link does not already fill the line.
        if link.isEmpty, let down = DSFormat.memory(Double(network.receivedBytes)),
           let up = DSFormat.memory(Double(network.sentBytes)) {
            meta.append(DSMetaItem(key: L10n.totalKey, values: [.init(text: "↓ " + down.spaced), .init(text: "↑ " + up.spaced)]))
        }
        return SystemPage.Network(meta: meta,
                                  download: history.networkDownloadBytesPerSecond.values,
                                  upload: history.networkUploadBytesPerSecond.values,
                                  downloadNow: displayed.downloadBytesPerSecond,
                                  uploadNow: displayed.uploadBytesPerSecond)
    }

    /// "−52 dBm · 866 Mbps · ch 149": each part only when it was read. Never a network name.
    static func wifiItems(_ wifi: WiFiLinkReading) -> [DSMetaItem] {
        var items: [DSMetaItem] = []
        if let rssi = wifi.rssiDBm { items.append(.reading(nil, MonitorFormat.signedInteger(rssi) + " dBm")) }
        if let rate = wifi.transmitRateMbps, rate.isFinite, rate > 0 {
            items.append(.reading(nil, String(format: "%.0f", rate) + " Mbps"))
        }
        if let channel = wifi.channel { items.append(.reading(L10n.channelKey, "\(channel)")) }
        return items
    }

    // MARK: GPU and disk

    static func gpu(_ gpu: GPUStats?, history: SystemHistory) -> SystemPage.GPU? {
        guard let gpu else { return nil }
        let name = gpu.name.flatMap { $0.isEmpty ? nil : $0 }
        let cores = gpu.coreCount.map { L10n.gpuCores($0) }
        let caption = [name, cores].compactMap { $0 }.joined(separator: " · ")
        let value = gpu.utilizationPercent.flatMap { DSFormat.percent($0) }
        guard value != nil || !caption.isEmpty else { return nil }
        return SystemPage.GPU(value: value, samples: history.gpuUtilizationPercent.values,
                              showsMatrix: gpu.utilizationPercent != nil, caption: caption.isEmpty ? nil : caption)
    }

    static func disk(_ snapshot: SystemSnapshot) -> SystemPage.Disk? {
        typealias Entry = (id: String, name: String, total: UInt64, available: UInt64, isRoot: Bool)
        var entries: [Entry] = (snapshot.volumes ?? []).filter { $0.totalBytes > 0 }
            .map { ($0.id, $0.name, $0.totalBytes, $0.availableBytes, $0.isRoot) }
        if entries.isEmpty, let disk = snapshot.disk, disk.totalBytes > 0 {
            // A reader without the volume list reports the root volume only.
            entries = [("/", L10n.rootVolume, disk.totalBytes, disk.availableBytes, true)]
        }
        // The root volume first, the others in the reader's order.
        entries = entries.filter { $0.isRoot } + entries.filter { !$0.isRoot }
        let read = snapshot.diskIO?.readBytesPerSecond.flatMap(MonitorFormat.cellRate)
        let write = snapshot.diskIO?.writeBytesPerSecond.flatMap(MonitorFormat.cellRate)
        guard !entries.isEmpty || read != nil || write != nil else { return nil }
        let shown = entries.prefix(maxVolumes).map { entry -> SystemPage.Volume in
            let used = entry.total - min(entry.total, entry.available)
            return SystemPage.Volume(id: entry.id, name: entry.name, usedFraction: Double(used) / Double(entry.total),
                                     usage: "\(MonitorFormat.diskGigabytes(used)) / \(MonitorFormat.diskGigabytes(entry.total)) GB")
        }
        return SystemPage.Disk(value: shown.first?.usedFraction.flatMap { DSFormat.percent($0 * 100) },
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

    static func tiles(_ snapshot: SystemSnapshot, temperatures: TemperatureReadings?) -> [DSTile] {
        var tiles: [DSTile] = []
        if let level = thermalLevel(snapshot.thermalState) {
            tiles.append(DSTile(label: L10n.thermalTile, value: .ladder(.thermal(level: level),
                                                                       word: L10n.thermalLevel(snapshot.thermalState))))
        }
        if let soc = temperatures?.socCelsius.flatMap(MonitorFormat.oneDecimal) {
            tiles.append(DSTile(label: L10n.socTemperatureTile, value: .number(soc, unit: "°C")))
        }
        if let ssd = temperatures?.ssdCelsius.flatMap(MonitorFormat.oneDecimal) {
            tiles.append(DSTile(label: L10n.ssdTemperatureTile, value: .number(ssd, unit: "°C")))
        }
        tiles.append(DSTile(label: L10n.lowPowerTile, value: .word(L10n.onOff(snapshot.isLowPowerModeEnabled))))
        if let uptime = MonitorFormat.uptimeParts(snapshot.uptimeSeconds) {
            tiles.append(DSTile(label: L10n.uptimeTile, value: .reading(uptime)))
        }
        return tiles
    }
}
