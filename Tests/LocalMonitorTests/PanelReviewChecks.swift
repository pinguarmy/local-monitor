import Foundation
import AppKit
import SwiftUI
import BatteryCore
import SystemCore
import DeviceCore

// Rules behind the fixes of the panel review: one row of machine tiles, uptime since boot,
// chart time from timestamps, the Memory table's scale and names, the machine chip, tab values
// of tabs that are not sampled, the Power history's spacing, a System ↔ Memory switch that
// keeps the sampling session, and pages that fit the 550 pt viewport. Called by
// PresentationRunner, which owns the assertion count.

private let mib: UInt64 = 1024 * 1024

@MainActor
func runPanelReviewChecks(_ check: (Bool, String) -> Void) {
    runMachineTileChecks(check)
    runChartTimeChecks(check)
    runMemoryTableChecks(check)
    runMachineFactChecks(check)
    runPowerHistoryChecks(check)
    runTabSwitchSessionChecks(check)
    runPanelLayoutChecks(check)
    runReviewTwoChecks(check)
    L10n.language = .english
}

// MARK: - Machine tiles, uptime, GPU

private func machine(lowPower: Bool, thermal: ThermalState = .nominal, boot: Double? = nil,
                     awake: Double = 3600) -> SystemSnapshot {
    SystemSnapshot(timestamp: Date(), cpu: nil, gpu: nil, memory: nil, disk: nil, network: nil, thermalState: thermal,
                   isLowPowerModeEnabled: lowPower, uptimeSeconds: awake, limitations: [], secondsSinceBoot: boot)
}

@MainActor
private func runMachineTileChecks(_ check: (Bool, String) -> Void) {
    let temperatures: [TemperatureReadings?] = [nil, TemperatureReadings(socCelsius: 46.2, ssdCelsius: nil),
                                                TemperatureReadings(socCelsius: nil, ssdCelsius: 38),
                                                TemperatureReadings(socCelsius: 46.2, ssdCelsius: 38.0),
                                                TemperatureReadings(socCelsius: .nan, ssdCelsius: 38)]
    for language in AppLanguage.allCases {
        L10n.language = language
        for lowPower in [false, true] {
            for thermal in [ThermalState.nominal, .unknown] {
                for (position, reading) in temperatures.enumerated() {
                    let tiles = SystemPageModel.tiles(machine(lowPower: lowPower, thermal: thermal), temperatures: reading)
                    let tag = "\(language.rawValue) lowPower=\(lowPower) thermal=\(thermal) temperatures #\(position)"
                    check(tiles.count <= SystemPageModel.maxTiles && DSTileRow.rows(tiles, perRow: 4).count <= 1,
                          "machine tiles fit one row (\(tag))")
                    // Every tile but the last must fit its 97 pt pitch; the last takes the rest.
                    check(tiles.dropLast().allSatisfy { (DSStatTile.valueWidth($0.value) ?? 0) <= DSStatTile.valueRoom },
                          "tile values fit their pitch (\(tag))")
                }
            }
        }
    }
    L10n.language = .english
    let merged = SystemPageModel.tiles(machine(lowPower: true), temperatures: TemperatureReadings(socCelsius: 46.2, ssdCelsius: 38.0))
    check(merged.map { $0.label } == [L10n.thermalTile, L10n.socAndSSDTile, L10n.lowPowerTile, L10n.uptimeTile]
            && merged.count > 1 && merged[1].value == .number("46 · 38", unit: "°C"),
          "Low Power on with both temperatures: one SoC · SSD tile in whole degrees")
    check(SystemPageModel.tiles(machine(lowPower: false), temperatures: nil).map { $0.label } == [L10n.thermalTile, L10n.uptimeTile],
          "Low Power off has no tile")

    // Uptime is the time since boot, sleep included; the awake time only stands in.
    let booted = 16 * 86_400.0 + 12 * 3600
    let slept = SystemPageModel.tiles(machine(lowPower: false, boot: booted, awake: 6 * 86_400), temperatures: nil)
    check(MonitorFormat.uptimeParts(booted).map { DSTileValue.reading($0) } == slept.last?.value,
          "uptime counts the time asleep")
    check(SystemPageModel.sinceBoot(machine(lowPower: false, boot: nil, awake: 120)) == 120
            && SystemPageModel.sinceBoot(machine(lowPower: false, boot: .nan, awake: 120)) == 120,
          "without the continuous clock the awake time stands in")
    let fixtureUptime = SystemPageModel.tiles(PreviewFixtures.system, temperatures: nil).last?.value
    check(fixtureUptime == MonitorFormat.uptimeParts(PreviewFixtures.system.secondsSinceBoot ?? -1).map { DSTileValue.reading($0) },
          "the fixture's tile shows its time since boot")

    // GPU: a load that rounds to 0 is not called 0 while a dot is lit for it.
    check(SystemPageModel.gpuPercent(0.3) == "<1%" && SystemPageModel.gpuPercent(0) == DSFormat.percent(0)
            && SystemPageModel.gpuPercent(12.4) == DSFormat.percent(12.4) && SystemPageModel.gpuPercent(.nan) == nil,
          "GPU below half a percent reads <1%")

    // Disk sizes in decimal gigabytes, as Finder shows them.
    check(MonitorFormat.diskGigabytes(245_107_195_904) == "245" && MonitorFormat.diskGigabytes(9_500_000_000) == "9.5",
          "volume sizes in decimal GB")
}

// MARK: - Chart time

@MainActor
private func runChartTimeChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    let base = Date(timeIntervalSince1970: 1_000_000)
    // Two samples, an hour with the panel closed (one gap sample), two more.
    let times = [base, base.addingTimeInterval(2), base.addingTimeInterval(3_600), base.addingTimeInterval(3_602),
                 base.addingTimeInterval(3_604)]
    check(ChartTime.age(samplesAgo: 0, times: times) == 0 && ChartTime.age(samplesAgo: 1, times: times) == 2
            && ChartTime.age(samplesAgo: 3, times: times) == 3_602 && ChartTime.age(samplesAgo: 5, times: times) == nil
            && ChartTime.age(samplesAgo: -1, times: times) == nil, "a sample's age comes from its timestamp")
    let reading = DSChartReading(index: 1, samplesAgo: 3, values: [12], slot: 57)
    let items = ChartTime.readoutItems(reading, times: times, unit: .percent)
    check(items.first == .note("\(DSStrings.minus)1 h") && items.count == 2,
          "the read-out says an hour ago for a sample before the gap, not 3 × 2 s")
    check(ChartTime.readoutItems(reading, times: [], unit: .percent).count == 1, "without timestamps no time is shown")

    let regular = (0..<60).map { base.addingTimeInterval(Double($0) * 2) }
    check(ChartTime.windowSeconds(times: regular, capacity: 60, interval: 2) == 120
            && ChartTime.isRegular(times: regular, interval: 2), "a regular window spans capacity × interval")
    check(ChartTime.windowSeconds(times: times, capacity: 60, interval: 2) == 3_604
            && !ChartTime.isRegular(times: times, interval: 2), "a window with a closed panel spans the real time")
    check(MonitorFormat.window(seconds: 120) == "2 min" && MonitorFormat.window(seconds: 300) == "5 min"
            && MonitorFormat.window(seconds: 3 * 3600) == "3 h" && MonitorFormat.window(seconds: 0) == nil,
          "window labels")
    let axis = PowerPageModel.timeAxis(capacity: 60, interval: 5, times: times)
    check(axis.labels.count == 2 && axis.labels.first == L10n.timeAgo("60 min") && axis.labels.last == DSStrings.axisNow,
          "an uneven power history drops the middle label and names the real span")
    check(PowerPageModel.timeAxis(capacity: 60, interval: 5, times: (0..<10).map { base.addingTimeInterval(Double($0) * 5) })
            .labels.count == 3, "an even power history keeps three labels")

    // Short runs at the right edge draw only their newest reading.
    check(ChartTime.display([nil, 4, 5]) == [nil, nil, 5] && ChartTime.display([1, 2, 3]) == [1, 2, 3]
            && ChartTime.display([1, 2, 3, nil, 5]) == [1, 2, 3, nil, 5] && ChartTime.display([7]) == [7]
            && ChartTime.display([]) == [] && ChartTime.display([1, 2, nil]) == [1, 2, nil],
          "a run of fewer than three readings is drawn as its last dot")
    let mirror = ChartTime.displayMirror(download: [nil, 4, 5], upload: [nil, 1, 1])
    check(mirror.download == [nil, nil, 5] && mirror.upload == [nil, nil, nil],
          "while the network run is short only the download dot is drawn")
    let settled = ChartTime.displayMirror(download: [3, 4, 5], upload: [1, 1, 1])
    check(settled.download == [3, 4, 5] && settled.upload == [1, 1, 1], "three readings draw both lines")
}

// MARK: - Memory table

@MainActor
private func runMemoryTableChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    // Eight apps of 800…450 MB, then 40 helpers of 100 MB: the bucket is 4 GB, five times the largest app.
    let listed = (0..<8).map { index in
        DSProcessApp(id: "app:test.\(index)", name: "App \(index)", processCount: 1, cpuPercent: 1,
                     memoryBytes: Double(800 - index * 50) * Double(mib))
    }
    let helpers = (0..<40).map { index in
        DSProcessApp(id: "exe:helper\(index)", name: "helper\(index)", processCount: 1, cpuPercent: 0,
                     memoryBytes: 100 * Double(mib))
    }
    let content = MemoryPageModel.table(apps: listed + helpers, state: DSProcessListState(), unreadableCount: 0)
    check(content.rows.first?.barFraction == 1 && content.rows.dropFirst().first?.barFraction == 750.0 / 800,
          "bars are scaled to the largest listed app, not to the bucket")
    check(content.other?.barFraction == 1 && content.other?.name == L10n.otherProcesses,
          "the bucket is clamped at full width and named for processes")
    let onlyApps = (0..<10).map { index in
        DSProcessApp(id: "app:only.\(index)", name: "Only \(index)", processCount: 1, memoryBytes: Double(100 - index) * Double(mib))
    }
    check(MemoryPageModel.table(apps: onlyApps, state: DSProcessListState(), unreadableCount: 0).other?.name == L10n.otherProcesses
            && DSStrings.otherApps == L10n.otherProcesses,
          "a bucket of apps alone is Others too, as VoiceOver reads it on the attribution bar")
    check(MemoryPageModel.displayName("com.apple.CoreServices.UIAgent", isApp: false) == "CoreServices.UIAgent"
            && MemoryPageModel.displayName("com.apple.Safari", isApp: true) == "com.apple.Safari"
            && MemoryPageModel.displayName("com.apple.", isApp: false) == "com.apple.",
          "executables drop a leading com.apple. for display")
    let exe = ProcessGroup(id: "exe:com.apple.WebKit.WebContent", name: "com.apple.WebKit.WebContent", processCount: 1,
                           footprintBytes: mib, cpuPercent: nil, powerWatts: nil, diskReadBytesPerSecond: nil,
                           diskWriteBytesPerSecond: nil,
                           processes: [ProcessEntry(pid: 9, name: "com.apple.WebKit.WebContent", footprintBytes: mib, cpuPercent: nil)])
    let exeSnapshot = ProcessSnapshot(timestamp: Date(), groups: [exe], groupCount: 1, readableProcessCount: 1,
                                      unreadableProcessCount: 0, readableFootprintBytes: mib, readableCPUPercent: 0,
                                      intervalSeconds: nil, limitations: [])
    check(MemoryPageModel.apps(exeSnapshot).first?.name == "WebKit (Web Content)"
            && MemoryPageModel.apps(exeSnapshot).first?.id == exe.id, "the row's name is readable, its id kept")

    // Context menu: a process-group row copies its own name and PIDs.
    let snapshot = PreviewFixtures.processes
    let safari = snapshot.groups.first { $0.name == "Safari" }
    let appTarget = MemoryPageModel.copyTarget(rowID: "app:com.apple.Safari", kind: .app, snapshot: snapshot)
    check(appTarget?.name == "Safari" && appTarget?.pids.count == 14 && appTarget?.pids == safari?.processes.map { $0.pid },
          "an app row copies the app's name and every PID")
    let groupTarget = MemoryPageModel.copyTarget(rowID: "app:com.apple.Safari/Safari Web Content", kind: .group,
                                                 snapshot: snapshot)
    check(groupTarget?.name == "Safari Web Content" && groupTarget?.pids.count == 12,
          "a group row copies its process name and only those PIDs")
    check(MemoryPageModel.copyTarget(rowID: "app:com.apple.Safari/more", kind: .groupMore, snapshot: snapshot) == nil
            && MemoryPageModel.copyTarget(rowID: DSProcessList.otherID, kind: .other, snapshot: snapshot) == nil,
          "the more and bucket rows copy nothing")

    // The page state builds the rows once per process snapshot and list state; hover does not
    // publish the page state.
    let store = ProcessStore(initialSnapshot: snapshot)
    let state = MemoryPageState()
    _ = state.table(from: store)
    _ = state.table(from: store)
    _ = state.apps(from: store)
    check(state.appBuilds == 1 && state.tableBuilds == 1, "rows and table are built once per snapshot")
    state.toggle("app:com.apple.Safari")
    _ = state.table(from: store)
    check(state.appBuilds == 1 && state.tableBuilds == 2, "an expansion rebuilds the table only")
    store.publish(snapshot, milliseconds: 1)
    _ = state.table(from: store)
    check(state.appBuilds == 2 && state.tableBuilds == 3, "a new snapshot rebuilds both")
    var pageChanges = 0
    let observer = state.objectWillChange.sink { pageChanges += 1 }
    state.setHovered("app:com.apple.Safari")
    state.select("app:com.apple.Safari")
    check(pageChanges == 0 && state.hoveredID == "app:com.apple.Safari" && state.highlight.activeID == "app:com.apple.Safari",
          "hover and selection publish the highlight, not the page")
    observer.cancel()
}

// MARK: - Machine chip, copy summary, tab values

@MainActor
private func runMachineFactChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    check(MachineFacts.appleChipName("Apple M2") == "Apple M2" && MachineFacts.appleChipName("Intel(R) Core(TM) i7-9750H") == nil
            && MachineFacts.appleChipName(nil) == nil, "only an Apple chip's name is kept")
    check(MachineFacts.osVersionText(OperatingSystemVersion(majorVersion: 27, minorVersion: 0, patchVersion: 1)) == "27.0.1"
            && MachineFacts.osVersionText(OperatingSystemVersion(majorVersion: 15, minorVersion: 1, patchVersion: 0)) == "15.1",
          "macOS version text")
    let facts = MachineFacts(performanceCores: 4, efficiencyCores: 4, logicalCores: 8, memoryBytes: 8 * 1024 * mib,
                             chipName: "Apple M2", osVersion: "27.0.1")
    check(PanelChromeModel.chip(facts: facts, host: nil) == "Apple M2 · 4P+4E · 8 GB", "the chip names the chip without host info")
    check(PanelChromeModel.copySummary(facts: facts, host: nil) == "Apple M2 · 4P+4E · 8 GB · macOS 27.0.1",
          "the summary: chip, cores, RAM, macOS version; no build")
    let current = MachineFacts.current
    check(!PanelChromeModel.copySummary(facts: current, host: nil).contains("Version"), "no doubled Version in the summary")
    #if arch(arm64)
    check(PanelChromeModel.chip(facts: current, host: nil)?.hasPrefix("Apple") == true,
          "on Apple silicon the live chip names the chip")
    #endif

    let stale = PanelChromeModel.tabValues(system: makeSystemSnapshot(at: 1, usage: 95, memoryUsed: 6), carried: .none,
                                           battery: BatterySnapshot(isPresent: true, percentage: 70),
                                           devices: DeviceSnapshot(status: .noDevice, message: ""),
                                           systemLive: false, devicesLive: false)
    check(stale == PanelTabValues(batteryPercent: 70), "tabs that are not sampled show no value")

    // The empty Devices state draws ⌘R as a keycap.
    let parts = KeycapText.split("Press ⌘R to read again.")
    check(parts?.before == "Press" && parts?.key == "⌘R" && parts?.after == "to read again."
            && KeycapText.split("No key here.") == nil, "a step naming ⌘R splits around the key")
    L10n.language = .simplifiedChinese
    check(KeycapText.split(L10n.stepClickRefresh)?.key == "⌘R" && !L10n.stepConnectCable.contains("(")
            && !L10n.stepConnectCable.contains(")"), "zh steps: the keycap and full-width parentheses")
    L10n.language = .english
    check(!L10n.stepConnectCable.contains("'") && L10n.noDeviceDetail != L10n.noDeviceConnected + ".",
          "en steps use a typographic apostrophe and the detail adds information")
}

// MARK: - Power history

@MainActor
private func runPowerHistoryChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    let store = PowerStore()
    store.beginSession()
    let start = Date()
    func battery(_ seconds: TimeInterval) -> BatterySnapshot {
        BatterySnapshot(timestamp: start.addingTimeInterval(seconds), isPresent: true, percentage: 50,
                        powerSource: "Battery Power", isCharging: false, powerWatts: -10)
    }
    store.record(battery(0), minimumSpacing: 2.5)
    store.record(battery(0.01), minimumSpacing: 2.5)
    check(store.history.count == 1, "a read milliseconds after the previous one is not a sample of its own")
    store.record(battery(5), minimumSpacing: 2.5)
    check(store.history.count == 2, "the next timer read is recorded")
    store.beginSession()
    store.record(battery(3_600), minimumSpacing: 2.5)
    check(store.history.count == 4 && store.history.values[2] == nil, "a new session starts after a gap")

    // "updated hh:mm:ss" once per page.
    let at = Date()
    let charging = BatterySnapshot(timestamp: at, isPresent: true, percentage: 50, powerSource: "AC Power", isCharging: true,
                                   temperatureCelsius: 30)
    let same = PowerPageModel.make(battery: charging, history: MetricHistory(capacity: 60), historyInterval: 5,
                                   systemPower: SystemPowerReading(systemWatts: 10, updatedAt: at))
    check(same.flow?.meta.isEmpty == false && same.electricalMeta.isEmpty && !same.electrical.isEmpty,
          "the electrical section does not repeat the flow's update time")
    let alone = PowerPageModel.make(battery: charging, history: MetricHistory(capacity: 60), historyInterval: 5, systemPower: nil)
    check(alone.electricalMeta.count == 1, "without telemetry the electrical section says when it was read")
}

// MARK: - System ↔ Memory keeps the session

@MainActor
private func runTabSwitchSessionChecks(_ check: (Bool, String) -> Void) {
    let reads = Locked(0)
    let monitor = MonitorModel(systemRead: {
        let count = reads.update { value -> Int in
            value += 1
            return value
        }
        return makeSystemSnapshot(at: Double(count), usage: count == 1 ? nil : 5)
    }, processRead: { emptyProcesses() }, usesDeviceMonitor: false)
    monitor.updateVisibility(true)
    check(pumpMainRunLoop { monitor.systemReadCount >= 3 }, "first, warm-up and settled reads")
    let sessions = monitor.systemSessionCount
    let readsBefore = monitor.systemReadCount
    monitor.select(.memory)
    monitor.select(.system)
    monitor.select(.memory)
    check(monitor.systemSessionCount == sessions && monitor.isSampling && monitor.isSamplingProcesses,
          "System → Memory → System → Memory keeps the sampling session")
    check(monitor.systemReadCount == readsBefore, "a tab switch takes no read of its own")
    pumpMainRunLoop(timeout: 0.4) { false }
    let history = monitor.systemStore.history
    check(!history.memoryUsedBytes.values.contains(where: { $0 == nil }) && monitor.systemStore.carried == .none,
          "no gap and no rate-less restart sample in the traces")
    check(monitor.tabValues.values.cpuPercent == 5, "the sampled tab shows its value")

    monitor.select(.power)
    check(!monitor.isSampling && monitor.tabValues.values.cpuPercent == 5 && monitor.tabValues.values.memoryPercent == 50,
          "leaving System and Memory stops the panel's reads; the strip keeps the recorder's latest values")
    monitor.select(.system)
    check(monitor.systemSessionCount == sessions + 1, "coming back from Power starts a new session")
    monitor.stop()
}

// MARK: - Layout

/// Measures a page as the panel lays it out: 420 pt wide, its natural height.
@MainActor
private func pageHeight<Content: View>(_ content: Content) -> CGFloat {
    let host = NSHostingView(rootView: content.frame(width: MonitorPanel.size.width).fixedSize(horizontal: false, vertical: true))
    return host.fittingSize.height
}

@MainActor
private func runPanelLayoutChecks(_ check: (Bool, String) -> Void) {
    _ = NSApplication.shared
    for language in AppLanguage.allCases {
        L10n.language = language
        let monitor = MonitorModel(initialSystem: PreviewFixtures.system, initialHistory: PreviewFixtures.history,
                                   initialProcesses: PreviewFixtures.processes, extras: PreviewFixtures.extras,
                                   usesDeviceMonitor: false, previewSampling: true)
        let pages = PanelPageStates()
        let system = pageHeight(SystemPageView(store: monitor.systemStore, processes: monitor.processStore,
                                               extras: monitor.extrasStore, state: pages.system, hover: pages.hover,
                                               ui: PanelUIState(), showMemory: {}))
        check(system > 300 && system <= MonitorPanel.viewportHeight,
              "System with temperature tiles fits the viewport (\(language.rawValue): \(Int(system)) pt)")
        pages.memory.setMode(.map)
        let map = pageHeight(MemoryPageView(store: monitor.systemStore, processes: monitor.processStore, state: pages.memory,
                                            hover: pages.hover, ui: PanelUIState()))
        check(map > 300 && map <= MonitorPanel.viewportHeight,
              "Memory in map view fits the viewport (\(language.rawValue): \(Int(map)) pt)")
    }
    L10n.language = .english
}
