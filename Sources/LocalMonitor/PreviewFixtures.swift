import Foundation
import BatteryCore
import SystemCore
import DeviceCore

/// Built-in representative data for `--render-preview --preview-fixture`, so CI runners without
/// a battery or a connected iPhone still render every populated tab. Deterministic: the same
/// numbers on every run (only "now" moves). Generic app names only. Never used in normal runs.
enum PreviewFixtures {
    private static let gib: UInt64 = 1024 * 1024 * 1024
    private static let mib: UInt64 = 1024 * 1024
    static let samples = 60
    static let interval: TimeInterval = 2

    /// A wave in 0…1 that is the same on every run.
    private static func wave(_ index: Int, _ period: Double, _ phase: Double = 0) -> Double {
        (sin(Double(index) / period * 2 * .pi + phase) + 1) / 2
    }

    /// A present battery charging at 82 % from a 67 W adapter.
    static var battery: BatterySnapshot {
        BatterySnapshot(
            isPresent: true, percentage: 82, powerSource: "AC Power", isCharging: true, isCharged: false,
            condition: "Good", maximumCapacityMAh: 4563, designCapacityMAh: 5103, healthPercent: 89.4, cycleCount: 214,
            temperatureCelsius: 31.4, voltageVolts: 12.48, amperageMA: 1490, powerWatts: 18.6,
            reportedHealthPercent: 90, timeToFullChargeMinutes: 48, adapterWatts: 67)
    }

    /// One iPhone charging with full details and one iPad low on charge.
    static var devices: DeviceSnapshot {
        DeviceSnapshot(
            status: .available,
            devices: [
                ConnectedDeviceSnapshot(
                    id: "0", productType: "iPhone16,1", productVersion: "18.1", kind: .iPhone,
                    batteryPercentage: 64, chargingState: .charging, externalPowerConnected: true,
                    temperatureCelsius: 29.8, cycleCount: 312, designCapacityMAh: 3274, fullChargeCapacityMAh: 3041,
                    batteryDetailsStatus: "available", batteryVoltageMillivolts: 4120, batteryCurrentMilliamps: 1450),
                ConnectedDeviceSnapshot(id: "1", productType: "iPad13,16", productVersion: "17.6", kind: .iPad,
                                        batteryPercentage: 18, chargingState: .notCharging, cycleCount: 87,
                                        designCapacityMAh: 7606, fullChargeCapacityMAh: 7420),
            ],
            frameworkLoaded: true,
            message: "Preview fixture")
    }

    static var cores: [CPUCoreStats] {
        let loads: [Double] = [62, 48, 31, 22, 9, 7, 4, 3]
        return loads.enumerated().map { index, load in
            CPUCoreStats(index: index, kind: index < 4 ? .performance : .efficiency, usagePercent: load)
        }
    }

    /// A fully sampled system snapshot: per-core loads, composition, volumes, rates.
    static var system: SystemSnapshot {
        SystemSnapshot(
            timestamp: Date(),
            cpu: CPUStats(logicalCoreCount: 8, physicalCoreCount: 8, usagePercent: 23.4,
                          loadAverage1: 2.14, loadAverage5: 1.87, loadAverage15: 1.62,
                          cores: cores, performanceCoreCount: 4, efficiencyCoreCount: 4),
            gpu: GPUStats(name: "Apple M2", utilizationPercent: 12, coreCount: 10),
            memory: MemoryStats(totalBytes: 8 * gib, usedBytes: 5847 * mib, availableBytes: 2345 * mib,
                                compressedBytes: 737 * mib, swapUsedBytes: 1239 * mib, pressure: .normal,
                                composition: MemoryComposition(usableBytes: 8 * gib, appBytes: 3676 * mib, wiredBytes: 1434 * mib,
                                                               compressedBytes: 737 * mib, cachedFilesBytes: 1526 * mib,
                                                               freeBytes: 819 * mib),
                                swapTotalBytes: 2 * gib, compressorLogicalBytes: 1695 * mib,
                                activity: MemoryActivity(pageInsPerSecond: 12, pageOutsPerSecond: 0, swapInsPerSecond: 0.4,
                                                         swapOutsPerSecond: 0, compressionsPerSecond: 40,
                                                         decompressionsPerSecond: 25, intervalSeconds: 2)),
            // Volume sizes in decimal gigabytes, as Finder states them: "182 / 245 GB".
            disk: DiskStats(totalBytes: 245_000_000_000, freeBytes: 63_000_000_000, availableBytes: 63_000_000_000),
            network: NetworkStats(receivedBytes: 1884 * mib, sentBytes: 236 * mib, downloadBytesPerSecond: 2_527_000,
                                  uploadBytesPerSecond: 188_000, intervalSeconds: 2,
                                  interfaces: [NetworkInterfaceStats(name: "en0", kind: .wifi, receivedBytes: 1884 * mib,
                                                                     sentBytes: 236 * mib, downloadBytesPerSecond: 2_527_000,
                                                                     uploadBytesPerSecond: 188_000)]),
            thermalState: .nominal, isLowPowerModeEnabled: false, uptimeSeconds: 3 * 86_400 + 4 * 3600 + 12 * 60,
            limitations: [],
            // Awake 3 d 04 h, booted 5 d 02 h ago: the tile shows the time since boot.
            secondsSinceBoot: 5 * 86_400 + 2 * 3600 + 47 * 60,
            volumes: [VolumeStats(name: "Macintosh HD", fileSystem: "apfs", totalBytes: 245_000_000_000,
                                  freeBytes: 63_000_000_000, availableBytes: 63_000_000_000, isRoot: true, isRemovable: false)],
            diskIO: DiskIOStats(readBytes: 40 * gib, writtenBytes: 12 * gib, readBytesPerSecond: 13_000_000,
                                writeBytesPerSecond: 3_250_000, intervalSeconds: 2))
    }

    /// Two minutes of history ending in `system`: a CPU burst a minute ago, steady memory.
    static var history: SystemHistory {
        var history = SystemHistory(capacity: samples)
        let now = Date()
        for index in 0..<samples {
            let time = now.addingTimeInterval(-Double(samples - 1 - index) * interval)
            let burst = index > 28 && index < 36 ? 40 * wave(index - 29, 14) : 0
            let cpu = 18 + 10 * wave(index, 17) + burst
            let cores = (0..<8).map { core -> CPUCoreStats in
                let scale = core < 4 ? 1.6 - Double(core) * 0.25 : 0.25 - Double(core - 4) * 0.04
                return CPUCoreStats(index: core, kind: core < 4 ? .performance : .efficiency,
                                    usagePercent: min(100, cpu * scale * (0.7 + 0.6 * wave(index + core * 7, 9))))
            }
            let down = 900_000 + 1_700_000 * wave(index, 23, 1)
            let up = 60_000 + 220_000 * wave(index, 13, 2)
            let used = Double(5700 * mib) + Double(160 * mib) * wave(index, 40)
            let snapshot = SystemSnapshot(
                timestamp: time,
                cpu: CPUStats(logicalCoreCount: 8, physicalCoreCount: 8, usagePercent: cpu, loadAverage1: nil,
                              loadAverage5: nil, loadAverage15: nil, cores: cores),
                gpu: GPUStats(name: "Apple M2", utilizationPercent: 4 + 20 * wave(index, 11)),
                memory: MemoryStats(totalBytes: 8 * gib, usedBytes: UInt64(used), availableBytes: 0, compressedBytes: 0,
                                    swapUsedBytes: nil, pressure: .normal),
                disk: nil,
                network: NetworkStats(receivedBytes: 0, sentBytes: 0, downloadBytesPerSecond: down, uploadBytesPerSecond: up,
                                      intervalSeconds: interval),
                thermalState: .nominal, isLowPowerModeEnabled: false, uptimeSeconds: 0, limitations: [],
                diskIO: DiskIOStats(readBytes: 0, writtenBytes: 0, readBytesPerSecond: 8_000_000 * wave(index, 7),
                                    writeBytesPerSecond: 2_000_000 * wave(index, 5), intervalSeconds: interval))
            history.append(snapshot)
        }
        return history
    }

    /// Apps with their processes, as the process reader groups them.
    static var processes: ProcessSnapshot {
        typealias App = (id: String, name: String, cpu: Double, members: [(String, UInt64, Double)])
        let apps: [App] = [
            ("app:com.apple.Safari", "Safari",
             38.6, [("Safari Web Content", 92, 2.6)] + Array(repeating: ("Safari Web Content", 51, 2.4), count: 11)
                + [("Safari Networking", 148, 5.9), ("Safari", 131, 1.5)]),
            ("app:com.apple.dt.Xcode", "Xcode", 84.3, [("Xcode", 640, 80.1), ("SourceKitService", 230, 4.2)]),
            ("app:com.apple.mail", "Mail", 9.2, [("Mail", 410, 7.0), ("MailCacheDelete", 200, 2.2)]),
            ("app:com.apple.Music", "Music", 2.1, [("Music", 380, 2.1)]),
            ("app:com.apple.Terminal", "Terminal", 3.0, [("Terminal", 210, 1.8), ("zsh", 50, 0.6), ("zsh", 50, 0.6)]),
            ("app:com.apple.finder", "Finder", 1.4, [("Finder", 120, 1.4)]),
            ("app:com.apple.Notes", "Notes", 0.4, [("Notes", 100, 0.4)]),
            ("app:com.apple.Preview", "Preview", 0.0, [("Preview", 80, 0.0)]),
            ("app:com.apple.iCal", "Calendar", 0.2, [("Calendar", 64, 0.2)]),
            ("app:com.apple.Photos", "Photos", 1.1, [("Photos", 58, 1.1)]),
            ("app:com.apple.MobileSMS", "Messages", 0.3, [("Messages", 47, 0.3)]),
            ("app:com.apple.systempreferences", "System Settings", 0.1, [("System Settings", 41, 0.1)]),
        ]
        var pid: Int32 = 400
        let groups = apps.map { app -> ProcessGroup in
            let entries = app.members.map { member -> ProcessEntry in
                pid += 7
                return ProcessEntry(pid: pid, name: member.0, footprintBytes: member.1 * mib, cpuPercent: member.2)
            }
            return ProcessGroup(id: app.id, name: app.name, processCount: entries.count,
                                footprintBytes: entries.reduce(0) { $0 + $1.footprintBytes }, cpuPercent: app.cpu,
                                powerWatts: app.cpu / 20, diskReadBytesPerSecond: nil, diskWriteBytesPerSecond: nil,
                                processes: entries)
        }
        return ProcessSnapshot(timestamp: Date(), groups: groups, groupCount: groups.count,
                               readableProcessCount: groups.reduce(0) { $0 + $1.processCount }, unreadableProcessCount: 328,
                               readableFootprintBytes: groups.reduce(0) { $0 + $1.footprintBytes },
                               readableCPUPercent: groups.compactMap { $0.cpuPercent }.reduce(0, +), intervalSeconds: 2,
                               limitations: [])
    }

    /// Five minutes of battery power: on battery, then plugged in and charging.
    static var powerHistory: MetricHistory {
        var history = MetricHistory(capacity: PowerStore.capacity)
        let now = Date()
        for index in 0..<PowerStore.capacity {
            let time = now.addingTimeInterval(-Double(PowerStore.capacity - 1 - index) * 5)
            let value: Double? = index < 26 ? -(11 + 2 * wave(index, 6)) : index == 26 ? nil
                : 18.6 + 3 * exp(-Double(index - 27) / 4)
            history.record(value, at: time)
        }
        return history
    }

    /// The Part B readings, as their readers would return them.
    static var extras: ExtraReadings {
        ExtraReadings(
            host: HostSummary(chipName: "Apple M2",
                              copyText: "Apple M2 · 4P+4E · 8 GB · macOS 15.1 (24B83) · Mac14,2"),
            wifi: WiFiLinkReading(rssiDBm: -52, transmitRateMbps: 866, channel: 149),
            temperatures: TemperatureReadings(socCelsius: 46.2, ssdCelsius: 38.0),
            systemPower: SystemPowerReading(systemWatts: 14.2, updatedAt: Date()),
            accessories: [
                AccessoryReading(id: "a", kind: "airpods", parts: [.init(key: "left", percent: 80),
                                                                   .init(key: "right", percent: 85),
                                                                   .init(key: "case", percent: 62)]),
                AccessoryReading(id: "k", kind: "keyboard", parts: [.init(key: nil, percent: 100)]),
                AccessoryReading(id: "m", kind: "mouse", parts: [.init(key: nil, percent: 14)]),
            ])
    }
}
