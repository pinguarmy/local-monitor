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

    /// A present battery charging at 82 % from a 67 W adapter, with the driver's whole-Mac
    /// power telemetry (14.2 W load, updated 20 s ago).
    static var battery: BatterySnapshot {
        let now = Date()
        return BatterySnapshot(
            timestamp: now, isPresent: true, percentage: 82, powerSource: "AC Power", isCharging: true, isCharged: false,
            condition: "Good", maximumCapacityMAh: 4563, designCapacityMAh: 5103, healthPercent: 89.4, cycleCount: 214,
            temperatureCelsius: 31.4, voltageVolts: 12.48, amperageMA: 1490, powerWatts: 18.6,
            reportedHealthPercent: 90, timeToFullChargeMinutes: 48, adapterWatts: 67,
            systemPower: SystemPowerTelemetry(systemLoadWatts: 14.2, adapterInputWatts: 32.8, batteryWatts: 18.6,
                                              adapterInputVoltageVolts: 20.1, adapterInputCurrentMA: 1632,
                                              updatedAt: now.addingTimeInterval(-20)))
    }

    /// What the host reader returns on the test Mac (no name, serial or identifier of any kind).
    static var host: HostInfo {
        HostInfo(chipName: "Apple M2", modelIdentifier: "Mac14,2", logicalCoreCount: 8, physicalCoreCount: 8,
                 performanceCoreCount: 4, efficiencyCoreCount: 4, memoryBytes: 8 * gib, osVersion: "27.0.1",
                 osBuild: "26A434", gpuCoreCount: 10)
    }

    /// A connected 5 GHz link, as the Wi-Fi reader returns it.
    static var wifi: WiFiSnapshot {
        WiFiSnapshot(state: .connected, link: WiFiLink(rssiDBm: -52, noiseDBm: -91, snrDB: 39, transmitRateMbps: 866,
                                                       channelNumber: 149, band: .band5GHz, channelWidthMHz: 80,
                                                       phyMode: .ac))
    }

    static var temperatures: TemperatureSnapshot {
        TemperatureSnapshot(status: .available, socCelsius: 46.2, storageCelsius: 38.0, batteryCelsius: 31.4)
    }

    /// Earbuds with their case, a keyboard and a mouse low on charge, with neutral names.
    static var accessories: AccessoryBatterySnapshot {
        let sides: [AccessoryBatteryPart] = [AccessoryBatteryPart(side: .left, percent: 80),
                                             AccessoryBatteryPart(side: .right, percent: 85)]
        return AccessoryBatterySnapshot(isAvailable: true, accessories: [
            AccessoryBattery(id: "headphones-1", kind: .headphones, parts: sides, name: "Travel Earbuds"),
            AccessoryBattery(id: "chargingCase-1", kind: .chargingCase, percent: 62, name: "Travel Earbuds"),
            AccessoryBattery(id: "keyboard-1", kind: .keyboard, percent: 100, name: "Desk Keyboard"),
            AccessoryBattery(id: "mouse-1", kind: .mouse, percent: 14, name: "Desk Mouse"),
        ])
    }

    /// One iPhone on USB charging with full details and one iPad on Wi-Fi low on charge.
    static var devices: DeviceSnapshot {
        DeviceSnapshot(
            status: .available,
            devices: [
                ConnectedDeviceSnapshot(
                    id: "0", productType: "iPhone16,1", productVersion: "18.1", kind: .iPhone,
                    batteryPercentage: 64, chargingState: .charging, externalPowerConnected: true,
                    temperatureCelsius: 29.8, cycleCount: 312, designCapacityMAh: 3274, fullChargeCapacityMAh: 3041,
                    batteryDetailsStatus: "available", batteryVoltageMillivolts: 4120, batteryCurrentMilliamps: 1450,
                    name: "Work iPhone", transport: .usb),
                ConnectedDeviceSnapshot(id: "1", productType: "iPad13,16", productVersion: "17.6", kind: .iPad,
                                        batteryPercentage: 18, chargingState: .notCharging, cycleCount: 87,
                                        designCapacityMAh: 7606, fullChargeCapacityMAh: 7420,
                                        name: "Studio iPad", transport: .wifi),
            ],
            frameworkLoaded: true,
            message: "Preview fixture")
    }

    /// The fixture's performance and efficiency cores: 4P+4E, or another Mac's with the harness
    /// option `--preview-cores 5P+10E`, to look at the per-core block of a machine not at hand.
    static func coreCounts(_ options: HarnessOptions = HarnessOptions()) -> (performance: Int, efficiency: Int) {
        let parts = (options.value(after: "--preview-cores") ?? "").uppercased().split(separator: "+")
        guard parts.count == 2, parts[0].hasSuffix("P"), parts[1].hasSuffix("E"),
              let performance = Int(parts[0].dropLast()), let efficiency = Int(parts[1].dropLast()),
              (1...64).contains(performance), (0...64).contains(efficiency) else { return (4, 4) }
        return (performance, efficiency)
    }

    static var cores: [CPUCoreStats] {
        let counts = coreCounts()
        let performance: [Double] = [62, 48, 31, 22]
        let efficiency: [Double] = [9, 7, 4, 3]
        return (0..<(counts.performance + counts.efficiency)).map { index -> CPUCoreStats in
            guard index >= counts.performance else {
                return CPUCoreStats(index: index, kind: .performance, usagePercent: performance[index % 4])
            }
            let load: Double = efficiency[(index - counts.performance) % 4]
            return CPUCoreStats(index: index, kind: .efficiency, usagePercent: load)
        }
    }

    /// A fully sampled system snapshot: per-core loads, composition, volumes, rates.
    static var system: SystemSnapshot {
        // Built in parts: one nested expression is too much for some compilers' type checker.
        let counts = coreCounts()
        let count: Int = counts.performance + counts.efficiency
        let cpu: CPUStats = CPUStats(logicalCoreCount: count, physicalCoreCount: count, usagePercent: 23.4,
                                     loadAverage1: 2.14, loadAverage5: 1.87, loadAverage15: 1.62, cores: cores,
                                     performanceCoreCount: counts.performance, efficiencyCoreCount: counts.efficiency)
        let gpu: GPUStats = GPUStats(name: "Apple M2", utilizationPercent: 12, coreCount: 10)
        // The kernel manages 0.56 GB less than the 8 GB installed, as on a real Mac: the rest is
        // reserved at boot.
        let composition: MemoryComposition = MemoryComposition(
            usableBytes: 7619 * mib, appBytes: 3676 * mib, wiredBytes: 1434 * mib,
            compressedBytes: 737 * mib, cachedFilesBytes: 1526 * mib, freeBytes: 246 * mib)
        let activity: MemoryActivity = MemoryActivity(
            pageInsPerSecond: 12, pageOutsPerSecond: 0, swapInsPerSecond: 0.4, swapOutsPerSecond: 0,
            compressionsPerSecond: 40, decompressionsPerSecond: 25, intervalSeconds: 2)
        let memory: MemoryStats = MemoryStats(
            totalBytes: 8 * gib, usedBytes: 5847 * mib, availableBytes: 1772 * mib,
            compressedBytes: 737 * mib, swapUsedBytes: 1239 * mib, pressure: .normal,
            composition: composition, swapTotalBytes: 2 * gib, compressorLogicalBytes: 1695 * mib,
            activity: activity)
        // Volume sizes in decimal gigabytes, as Finder states them: "182 / 245 GB".
        let disk: DiskStats = DiskStats(totalBytes: 245_000_000_000, freeBytes: 63_000_000_000,
                                        availableBytes: 63_000_000_000)
        let wifi: NetworkInterfaceStats = NetworkInterfaceStats(
            name: "en0", kind: .wifi, receivedBytes: 1884 * mib, sentBytes: 236 * mib,
            downloadBytesPerSecond: 2_527_000, uploadBytesPerSecond: 188_000)
        let network: NetworkStats = NetworkStats(
            receivedBytes: 1884 * mib, sentBytes: 236 * mib, downloadBytesPerSecond: 2_527_000,
            uploadBytesPerSecond: 188_000, intervalSeconds: 2, interfaces: [wifi])
        let volume: VolumeStats = VolumeStats(name: "Macintosh HD", fileSystem: "apfs", totalBytes: 245_000_000_000,
                                              freeBytes: 63_000_000_000, availableBytes: 63_000_000_000,
                                              isRoot: true, isRemovable: false)
        let diskIO: DiskIOStats = DiskIOStats(readBytes: 40 * gib, writtenBytes: 12 * gib,
                                              readBytesPerSecond: 13_000_000, writeBytesPerSecond: 3_250_000,
                                              intervalSeconds: 2)
        let uptime: TimeInterval = 274_320 // 3 d 04 h 12 min
        // Awake 3 d 04 h, booted 5 d 02 h ago: the tile shows the time since boot.
        let sinceBoot: TimeInterval = 442_020 // 5 d 02 h 47 min
        return SystemSnapshot(
            timestamp: Date(), cpu: cpu, gpu: gpu, memory: memory, disk: disk, network: network,
            thermalState: .nominal, isLowPowerModeEnabled: false, uptimeSeconds: uptime, limitations: [],
            secondsSinceBoot: sinceBoot, volumes: [volume], diskIO: diskIO)
    }

    /// Two minutes of history ending in `system`: a CPU burst a minute ago, steady memory.
    static var history: SystemHistory {
        var history = SystemHistory(capacity: samples)
        let now = Date()
        for index in 0..<samples {
            let age: Double = Double(samples - 1 - index) * interval
            let time: Date = now.addingTimeInterval(-age)
            let inBurst: Bool = index > 28 && index < 36
            let burst: Double = inBurst ? 40 * wave(index - 29, 14) : 0
            let swing: Double = 10 * wave(index, 17)
            let cpu: Double = 18 + swing + burst
            let cores = (0..<8).map { core -> CPUCoreStats in
                let scale: Double = core < 4 ? 1.6 - Double(core) * 0.25 : 0.25 - Double(core - 4) * 0.04
                let jitter: Double = 0.7 + 0.6 * wave(index + core * 7, 9)
                let load: Double = min(100, cpu * scale * jitter)
                let kind: CPUCoreKind = core < 4 ? .performance : .efficiency
                return CPUCoreStats(index: core, kind: kind, usagePercent: load)
            }
            let down: Double = 900_000 + 1_700_000 * wave(index, 23, 1)
            let up: Double = 60_000 + 220_000 * wave(index, 13, 2)
            let base: Double = Double(5700 * mib)
            let drift: Double = Double(160 * mib) * wave(index, 40)
            let used: Double = base + drift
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

    /// 24 hours ending in `history`: a day's activity at one sample a minute, the last hour
    /// at 10 s, the last ten minutes at 2 s (as the recorder takes them while the panel is
    /// closed), with a night's sleep 7.5 to 9 hours ago and the lid closed for four minutes
    /// 35 minutes ago, so every range has data and real gaps. The recorder never writes a
    /// sample for those times; the fixture leaves them out the same way.
    static var recorded: RecordedHistory {
        var recorded = RecordedHistory()
        let now: Date = Date()
        var age: Double = -86_400
        var resumes: Bool = false
        while age < -120 {
            let step: Double = age < -3_600 ? 60 : (age < -600 ? 10 : 2)
            let night: Bool = age > -32_400 && age < -27_000
            let lid: Bool = age > -2_100 && age < -1_860
            if night || lid {
                resumes = true
            } else {
                let time: Date = now.addingTimeInterval(age)
                recorded.append(pastPoint(age: age, at: time), startsSession: resumes, interval: step, padsPause: true)
                resumes = false
            }
            age += step
        }
        let recent: SystemHistory = history
        for index in recent.cpuUsagePercent.indices {
            recorded.append(recent.point(index), startsSession: false)
        }
        return recorded
    }

    /// One sample `age` seconds before now (negative): a daily rhythm with slower and faster
    /// swings on top. Short expressions with explicit types: some compilers' type checkers
    /// give up on long mixed-literal ones.
    private static func pastPoint(age: Double, at time: Date) -> RecordedPoint {
        let minute: Int = Int(-age / 60)
        let tick: Int = Int(-age / 2)
        let daily: Double = wave(minute, 1_440, 1.3)
        let swing: Double = wave(minute, 47) * wave(tick, 23)
        let cpu: Double = 6 + 14 * daily + 22 * swing
        let cores: [Double?] = (0..<8).map { core -> Double? in
            let fast: Double = 1.5 - Double(core) * 0.25
            let slow: Double = 0.3 - Double(core - 4) * 0.05
            let scale: Double = core < 4 ? fast : slow
            return min(100, cpu * scale)
        }
        let gigabyte: Double = Double(gib)
        let usedGB: Double = 4.9 + 0.9 * daily + 0.2 * wave(minute, 90)
        let down: Double = 150_000 + 2_400_000 * wave(minute, 31, 2) * daily
        let up: Double = 40_000 + 260_000 * wave(minute, 19, 1) * daily
        let read: Double = 6_000_000 * wave(minute, 13) * daily
        let write: Double = 1_800_000 * wave(minute, 11, 3)
        let gpu: Double = 3 + 18 * wave(minute, 29) * daily
        return RecordedPoint(time: time, cpu: cpu, cores: cores, memoryUsed: usedGB * gigabyte, gpu: gpu,
                             download: down, upload: up, diskRead: read, diskWrite: write)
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

    /// The part B readings: the fixtures above through the app's own mappings.
    static var extras: ExtraReadings {
        let charging = Self.battery
        return ExtraReadings(
            host: HostSummary.make(host, os: OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 1)),
            wifi: WiFiLinkReading.make(wifi),
            temperatures: TemperatureReadings.make(temperatures),
            systemPower: SystemPowerReading.make(charging.systemPower, now: charging.timestamp),
            accessories: AccessoryReading.make(accessories))
    }
}
