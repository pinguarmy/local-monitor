import Foundation
import SystemCore
import BatteryCore
import DeviceCore

/// The live values next to the tab labels, as whole numbers so that a store comparing two of
/// them publishes only when a label would change. Nil where nothing was read.
struct PanelTabValues: Equatable {
    var cpuPercent: Int?
    var memoryPercent: Int?
    var batteryPercent: Int?
    var deviceCount: Int?

    func value(for page: MonitorPage) -> String? {
        switch page {
        case .system: return cpuPercent.map { MonitorFormat.integerPercent($0) }
        case .memory: return memoryPercent.map { MonitorFormat.integerPercent($0) }
        case .power: return batteryPercent.map { MonitorFormat.integerPercent($0) }
        case .devices: return deviceCount.map { String($0) }
        }
    }
}

/// CPU and memory for the tab strip while neither System nor Memory is shown: the recorder's
/// latest reading (it reads while the panel is open, whichever tab is shown), so the strip
/// stays a four-number summary on every tab (FINAL-SPEC O4).
struct LightLoad: Equatable {
    var cpuPercent: Double?
    var memoryPercent: Double?
}

/// Pure rules of the panel chrome: header chip, live state, tab strip and footer.
enum PanelChromeModel {
    ///
    /// `systemLive` and `devicesLive` say whether those reads are running now (for devices:
    /// whether the count is from this panel session). A store keeps its last snapshot after its
    /// tab stops being sampled; that value is not current, so it is not shown (FINAL-SPEC O7)
    /// instead of an hours-old CPU % next to a live battery value. While the system is not
    /// sampled, CPU % and memory % come from `light`, the recorder's latest reading.
    /// The Devices count is the connected external devices: iPhones and iPads plus
    /// `peripheralCount` (`DevicesPageModel.peripheralRowCount`); with none there is no number.
    static func tabValues(system: SystemSnapshot?, carried: DeltaValues, battery: BatterySnapshot?,
                          devices: DeviceSnapshot?, peripheralCount: Int? = nil, systemLive: Bool = true,
                          devicesLive: Bool = true, light: LightLoad? = nil) -> PanelTabValues {
        let system = systemLive ? system : nil
        let carried = systemLive ? carried : .none
        let devices = devicesLive ? devices : nil
        let peripheralCount = devicesLive ? peripheralCount : nil
        let light = systemLive ? nil : light
        let displayed = SnapshotContinuity.displayed(system, carried: carried)
        let memory = system?.memory.flatMap { memory -> Double? in
            memory.totalBytes > 0 ? Double(memory.usedBytes) / Double(memory.totalBytes) * 100 : nil
        } ?? light?.memoryPercent
        let batteryPercent = battery.flatMap { $0.availability == .present ? $0.percentage : nil }
        // A count is a reading only when the device interface answered.
        let phoneCount = devices.flatMap { snapshot -> Int? in
            switch snapshot.status {
            case .available, .noDevice: return snapshot.devices.count
            case .requiresUnlockAndTrust, .unavailable, .timedOut: return snapshot.devices.isEmpty ? nil : snapshot.devices.count
            }
        }
        let devicesTotal = (phoneCount ?? 0) + (peripheralCount ?? 0)
        let deviceCount: Int? = devicesTotal > 0 ? devicesTotal : nil
        return PanelTabValues(cpuPercent: StatusItemPresentation.wholePercentValue(displayed.cpuUsagePercent ?? light?.cpuPercent),
                              memoryPercent: StatusItemPresentation.wholePercentValue(memory),
                              batteryPercent: batteryPercent.map { min(100, max(0, $0)) },
                              deviceCount: deviceCount)
    }

    /// The four tabs; each keeps the room of its value ("100%", the device count's two digits)
    /// while it has none, so no label moves when a value appears.
    static func tabs(_ values: PanelTabValues) -> [DSTabItem] {
        MonitorPage.allCases.map { page in
            DSTabItem(id: page.index, label: page.label, value: values.value(for: page), valueField: valueField(page))
        }
    }

    /// The characters a tab keeps for its value: a percentage's four, the device count's two.
    static func valueField(_ page: MonitorPage) -> Int { page == .devices ? 2 : 4 }

    /// "4P+4E", "5S+10P" on an M5 Pro (or "8 cores" without a split).
    static func coreSummary(_ facts: MachineFacts) -> String? {
        if let superCores = facts.superCores, superCores > 0 {
            let rest = [("P", facts.performanceCores), ("E", facts.efficiencyCores)].compactMap { letter, count -> String? in
                guard let count, count > 0 else { return nil }
                return "\(count)\(letter)"
            }
            return (["\(superCores)S"] + rest).joined(separator: "+")
        }
        if let performance = facts.performanceCores, let efficiency = facts.efficiencyCores, performance + efficiency > 0 {
            return "\(performance)P+\(efficiency)E"
        }
        return facts.logicalCores.map { L10n.coreCount($0) }
    }

    /// The header chip: "Apple M2 · 4P+4E · 8 GB". Parts that were not read are left out. The
    /// chip name comes from the host summary when there is one, else from the one sysctl
    /// `MachineFacts` reads.
    static func chip(facts: MachineFacts, host: HostSummary?) -> String? {
        let name = host?.chipName.flatMap { $0.isEmpty ? nil : $0 } ?? facts.chipName.flatMap { $0.isEmpty ? nil : $0 }
        let parts = [name,
                     coreSummary(facts),
                     facts.memoryBytes.map { MonitorFormat.installedMemory($0) }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// What clicking the chip copies: the host's own summary when there is one, else the chip
    /// and "macOS 27.0.1" ("Apple M2 · 4P+4E · 8 GB · macOS 27.0.1"). Nothing personal.
    /// `osVersion` replaces the version text in the checks.
    static func copySummary(facts: MachineFacts, host: HostSummary?, osVersion: String? = nil) -> String {
        if let text = host?.copyText, !text.isEmpty { return text }
        let os = (osVersion ?? facts.osVersion).map { "macOS " + $0 }
        return [chip(facts: facts, host: host), os].compactMap { $0 }.joined(separator: " · ")
    }

    /// The reads behind the visible tab, as the header says them; nil when nothing reads on a
    /// timer there ("paused").
    static func liveInterval(page: MonitorPage, lowPower: Bool, hasBattery: Bool, deviceIssue: DeviceReadIssue?) -> TimeInterval? {
        switch page {
        case .system, .memory:
            return SamplingPolicy.systemInterval(panelVisible: true, page: page, isSleeping: false, lowPower: lowPower)
        case .power:
            return SamplingPolicy.batteryInterval(panelVisible: true, page: page, isSleeping: false, lowPower: lowPower,
                                                  hasBattery: hasBattery)
        case .devices:
            return SamplingPolicy.deviceRefreshInterval(panelVisible: true, page: page, isSleeping: false, lowPower: lowPower,
                                                        lastIssue: deviceIssue)
        }
    }

    /// The same for the blocks of a custom layout: the system reads' interval, else the
    /// battery's, the devices', the accessories' or the activity readings'.
    static func liveInterval(demand: SamplingDemand, lowPower: Bool, hasBattery: Bool,
                             deviceIssue: DeviceReadIssue?) -> TimeInterval? {
        SamplingPolicy.systemInterval(panelVisible: true, demand: demand, isSleeping: false, lowPower: lowPower)
            ?? SamplingPolicy.batteryInterval(panelVisible: true, demand: demand, isSleeping: false, lowPower: lowPower,
                                              hasBattery: hasBattery)
            ?? SamplingPolicy.deviceRefreshInterval(panelVisible: true, demand: demand, isSleeping: false,
                                                    lowPower: lowPower, lastIssue: deviceIssue)
            ?? SamplingPolicy.accessoryInterval(panelVisible: true, demand: demand, isSleeping: false, lowPower: lowPower)
            ?? SamplingPolicy.activityInterval(panelVisible: true, demand: demand, isSleeping: false, lowPower: lowPower)
    }

    /// "live · 2 s" or "paused".
    static func liveState(interval: TimeInterval?) -> String {
        guard let interval else { return L10n.livePaused }
        return L10n.live(seconds: Int(interval.rounded()))
    }
}
