import Foundation
import AppKit
import BatteryCore
import SystemCore
import DeviceCore

// Checks for the fixes of the review findings on reads and the values they feed: the joined
// process sweep after a stop, values carried across a sampling restart, the network header's
// interface, the Wi-Fi value, the tab strip on every tab, menu bar titles, hover clean-up and
// the panel's visibility rule.

@MainActor
func runReviewFixChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    runJoinedSweepStopChecks(check)
    runCarriedDeltaChecks(check)
    runCarriedProcessCPUChecks(check)
    runInterfaceChoiceChecks(check)
    runWiFiClearChecks(check)
    runTabStripLightChecks(check)
    runStatusTitleFixChecks(check)
    runSmallStateFixChecks(check)
    runReviewLayoutChecks(check)
}

// MARK: - Joined sweep after stop()

@MainActor
private func runJoinedSweepStopChecks(_ check: (Bool, String) -> Void) {
    let sweeps = Locked(0)
    let store = ProcessStore()
    let sampler = ProcessSampler(store: store) {
        sweeps.update { $0 += 1 }
        return PreviewFixtures.processes
    }
    guard let stale = sampler.beginJoinedRead() else {
        check(false, "a joined sweep starts when none runs")
        return
    }
    // The tab is hidden between the tick and the sweep reaching the process queue.
    sampler.stop()
    // 0: not back yet, 1: back without a sweep, 2: back with one.
    let outcome = Locked(0)
    DispatchQueue.global(qos: .utility).async {
        let value = stale.run()
        outcome.update { $0 = value == nil ? 1 : 2 }
    }
    check(pumpMainRunLoop { outcome.get() != 0 }, "the stale joined sweep returns")
    check(outcome.get() == 1 && sweeps.get() == 0, "a joined sweep begun before stop() is not taken after it")
    sampler.finishJoinedRead(stale, result: nil)
    check(store.snapshot == nil && sampler.readCount == 0, "a skipped sweep publishes nothing and is not counted")

    guard let live = sampler.beginJoinedRead() else {
        check(false, "a skipped sweep does not leave a read in flight")
        return
    }
    let fresh = Locked<ProcessSnapshot?>(nil)
    let freshCost = Locked<Double>(0)
    DispatchQueue.global(qos: .utility).async {
        if let value = live.run() {
            freshCost.update { $0 = value.milliseconds }
            fresh.update { $0 = value.snapshot }
        }
    }
    check(pumpMainRunLoop { fresh.get() != nil }, "the next joined sweep returns")
    if let snapshot = fresh.get() {
        sampler.finishJoinedRead(live, result: (snapshot: snapshot, milliseconds: freshCost.get()))
    }
    check(sweeps.get() == 1 && store.snapshot != nil && sampler.readCount == 1,
          "a joined sweep of the current session runs and is published")
}

// MARK: - Values carried across a restart

private func coreSnapshot(at seconds: TimeInterval, cores: [Double?], read: Double?, write: Double?,
                          activity: MemoryActivity?) -> SystemSnapshot {
    let list = cores.enumerated().map {
        CPUCoreStats(index: $0.offset, kind: $0.offset < cores.count / 2 ? .performance : .efficiency, usagePercent: $0.element)
    }
    return SystemSnapshot(
        timestamp: Date(timeIntervalSince1970: seconds),
        cpu: CPUStats(logicalCoreCount: cores.count, physicalCoreCount: cores.count, usagePercent: read == nil ? nil : 20,
                      loadAverage1: 1, loadAverage5: nil, loadAverage15: nil, cores: list,
                      performanceCoreCount: cores.count / 2, efficiencyCoreCount: cores.count - cores.count / 2),
        gpu: nil,
        memory: MemoryStats(totalBytes: 8 << 30, usedBytes: 5 << 30, availableBytes: 3 << 30, compressedBytes: 1 << 30,
                            swapUsedBytes: nil, pressure: .normal, activity: activity),
        disk: nil, network: nil, thermalState: .nominal, isLowPowerModeEnabled: false, uptimeSeconds: seconds,
        limitations: [],
        volumes: [VolumeStats(name: "Macintosh HD", fileSystem: "apfs", totalBytes: 500_000_000_000,
                              freeBytes: 200_000_000_000, availableBytes: 200_000_000_000, isRoot: true, isRemovable: false)],
        diskIO: DiskIOStats(readBytes: 1, writtenBytes: 1, readBytesPerSecond: read, writeBytesPerSecond: write,
                            intervalSeconds: read == nil ? nil : 2))
}

@MainActor
private func runCarriedDeltaChecks(_ check: (Bool, String) -> Void) {
    let activity = MemoryActivity(pageInsPerSecond: 12, pageOutsPerSecond: 0, swapInsPerSecond: 0.4, swapOutsPerSecond: 0,
                                  compressionsPerSecond: 120, decompressionsPerSecond: 0, intervalSeconds: 2)
    let measured = coreSnapshot(at: 10, cores: [40, 30, 5, 2], read: 2_000_000, write: 300_000, activity: activity)
    let baseline = coreSnapshot(at: 20, cores: [nil, nil, nil, nil], read: nil, write: nil, activity: nil)

    let store = SystemStore()
    store.setSampling(true)
    store.publish(measured, recorded: store.recorded)
    store.setSampling(false)
    // The panel opens again: the session's first snapshot has no deltas of its own.
    store.setSampling(true)
    store.publish(baseline, recorded: store.recorded)
    let carried = store.carried
    check(carried.coreUsage == [0: 40, 1: 30, 2: 5, 3: 2], "per-core loads are carried into a restarted session")
    check(carried.diskReadBytesPerSecond == 2_000_000 && carried.diskWriteBytesPerSecond == 300_000,
          "disk rates are carried")
    check(carried.memoryActivity == activity, "the memory activity is carried")

    let page = SystemPageModel.make(snapshot: baseline, carried: carried, history: store.history, processes: nil,
                                    extras: .none)
    check(page.cpu?.hasCores == true && page.cpu?.performance == [40, 30] && page.cpu?.efficiency == [5, 2],
          "the core strip stays on screen on a restarted session")
    check(page.disk?.read != nil && page.disk?.write != nil, "the disk read/write row stays on a restarted session")
    let memory = MemoryPageModel.make(snapshot: baseline, history: store.history, processes: nil, carried: carried)
    let uncarried = MemoryPageModel.make(snapshot: baseline, history: store.history, processes: nil)
    let carriedKeys = memory.header?.activity.map { $0.key } ?? []
    let bareKeys = uncarried.header?.activity.map { $0.key } ?? []
    check(carriedKeys.contains(L10n.swapKey) && carriedKeys.contains(L10n.pagesKey)
            && !bareKeys.contains(L10n.swapKey) && !bareKeys.contains(L10n.pagesKey),
          "the Memory activity line (swap and pages) stays on a restarted session")

    // The warm-up sample replaces every carried value.
    store.publish(coreSnapshot(at: 20.25, cores: [10, 10, 1, 1], read: 5, write: 5, activity: nil), recorded: store.recorded)
    check(store.carried == .none, "nothing is carried after the session's first snapshot")

    // A value is never drawn on another core than the one it was measured on.
    let moreCores = coreSnapshot(at: 30, cores: [nil, nil, nil, nil, nil, nil], read: nil, write: nil, activity: nil)
    let shown = DeltaValues(coreUsage: [0: 40, 1: 30, 2: 5, 3: 2])
    check(SnapshotContinuity.carried(for: moreCores, previouslyDisplayed: shown).coreUsage.isEmpty,
          "per-core loads are not carried when the core count differs")
    check(SystemPageModel.make(snapshot: baseline, carried: .none, history: SystemHistory(), processes: nil,
                               extras: .none).cpu?.hasCores == false,
          "nothing carried: a baseline snapshot has no core strip (nothing invented)")

    // Loads are whole percentages, as drawn: a change below a percent redraws nothing.
    let fractional = coreSnapshot(at: 40, cores: [40.2, 29.6, 5.4, 2.49], read: 1, write: 1, activity: nil)
    let fractionalPage = SystemPageModel.make(snapshot: fractional, carried: .none, history: SystemHistory(),
                                              processes: nil, extras: .none)
    check(fractionalPage.cpu?.performance == [40, 30] && fractionalPage.cpu?.efficiency == [5, 2],
          "core loads are rounded to the whole percent they are drawn at")
}

@MainActor
private func runCarriedProcessCPUChecks(_ check: (Bool, String) -> Void) {
    func group(_ id: String, _ name: String, cpu: Double?, bytes: UInt64) -> ProcessGroup {
        ProcessGroup(id: id, name: name, processCount: 1, footprintBytes: bytes, cpuPercent: cpu, powerWatts: nil,
                     diskReadBytesPerSecond: nil, diskWriteBytesPerSecond: nil,
                     processes: [ProcessEntry(pid: 100, name: name, footprintBytes: bytes, cpuPercent: cpu)])
    }
    func snapshot(_ groups: [ProcessGroup]) -> ProcessSnapshot {
        ProcessSnapshot(timestamp: Date(), groups: groups, groupCount: groups.count, readableProcessCount: groups.count,
                        unreadableProcessCount: 0, readableFootprintBytes: groups.reduce(0) { $0 + $1.footprintBytes },
                        readableCPUPercent: nil, intervalSeconds: nil, limitations: [])
    }
    let measured = snapshot([group("app:a", "Alpha", cpu: 38.6, bytes: 900 << 20),
                             group("app:b", "Beta", cpu: 12, bytes: 400 << 20),
                             group("exe:c", "gamma", cpu: 0, bytes: 100 << 20)])
    let baseline = snapshot([group("app:a", "Alpha", cpu: nil, bytes: 910 << 20),
                             group("app:b", "Beta", cpu: nil, bytes: 410 << 20),
                             group("exe:c", "gamma", cpu: nil, bytes: 100 << 20)])
    let store = ProcessStore()
    store.publish(measured, milliseconds: 1)
    check(store.carriedCPU.isEmpty, "a snapshot with CPU values carries nothing")
    store.publish(baseline, milliseconds: 1)
    check(store.carriedCPU == ["app:a": 38.6, "app:b": 12, "exe:c": 0], "a baseline sweep carries the CPU shown before")
    let apps = MemoryPageModel.apps(baseline, carriedCPU: store.carriedCPU)
    check(apps.first { $0.id == "app:a" }?.cpuPercent == 38.6, "the table's CPU column stays on a restarted session")
    let byCPU = DSProcessList.sorted(apps, by: DSProcessSort(key: .cpu, ascending: false)).map { $0.id }
    check(byCPU == ["app:a", "app:b", "exe:c"], "the CPU sort keeps its order on a restarted session")
    let tops = SystemPageModel.tops(baseline, carriedCPU: store.carriedCPU)
    check(tops.cpu.map { $0.name } == ["Alpha", "Beta"], "the System tab's CPU Top line stays on a restarted session")
    check(SystemPageModel.tops(baseline).cpu.isEmpty, "without carried values a baseline sweep has no CPU Top line")

    let state = SystemPageState()
    let first = state.tops(from: store)
    _ = state.tops(from: store)
    check(state.topBuilds == 1 && first == tops, "the Top lines are built once per process snapshot")
    store.publish(measured, milliseconds: 1)
    check(store.carriedCPU.isEmpty && state.tops(from: store).cpu.first?.name == "Alpha" && state.topBuilds == 2,
          "the next sweep replaces carried values and rebuilds the Top lines")
}

// MARK: - Network header and Wi-Fi

private func runInterfaceChoiceChecks(_ check: (Bool, String) -> Void) {
    let wifi = NetworkInterfaceStats(name: "en0", kind: .wifi, receivedBytes: 90_000_000_000, sentBytes: 5_000_000_000,
                                     downloadBytesPerSecond: 200, uploadBytesPerSecond: 100)
    let wired = NetworkInterfaceStats(name: "en7", kind: .ethernet, receivedBytes: 20_000_000, sentBytes: 1_000_000,
                                      downloadBytesPerSecond: 40_000_000, uploadBytesPerSecond: 300_000)
    let moving = NetworkStats(receivedBytes: 1, sentBytes: 1, downloadBytesPerSecond: 1, uploadBytesPerSecond: 1,
                              intervalSeconds: 2, interfaces: [wifi, wired])
    check(SystemPageModel.primaryInterface(moving)?.name == "en7",
          "the header names the interface carrying the traffic now, not the one with most bytes since boot")
    let header = SystemPageModel.network(moving, displayed: DeltaValues(), history: SystemHistory(), wifi: nil)
    let totals = header?.meta.first { $0.key == L10n.totalKey }?.values.map { $0.text } ?? []
    let expected = [DSFormat.memory(20_000_000), DSFormat.memory(1_000_000)].compactMap { $0?.spaced }
    check(totals == ["↓ " + expected[0], "↑ " + expected[1]],
          "the totals since boot are those of the interface the header names: \(totals)")
    let noRates = [wifi, wired].map {
        NetworkInterfaceStats(name: $0.name, kind: $0.kind, receivedBytes: $0.receivedBytes, sentBytes: $0.sentBytes,
                              downloadBytesPerSecond: nil, uploadBytesPerSecond: nil)
    }
    let first = NetworkStats(receivedBytes: 1, sentBytes: 1, downloadBytesPerSecond: nil, uploadBytesPerSecond: nil,
                             intervalSeconds: nil, interfaces: noRates)
    check(SystemPageModel.primaryInterface(first)?.name == "en0", "without rates the totals since boot decide")
}

@MainActor
private func runWiFiClearChecks(_ check: (Bool, String) -> Void) {
    let sources = ExtraSources(host: { PreviewFixtures.host }, wifi: { PreviewFixtures.wifi },
                               temperatures: { PreviewFixtures.temperatures }, accessories: { PreviewFixtures.accessories })
    let store = ExtrasStore()
    let sampler = ExtrasSampler(store: store, sources: sources)
    func readLink(wifi: Bool) {
        guard let read = sampler.beginJoinedLink(wifi: wifi) else {
            check(false, "a link read starts (wifi \(wifi))")
            return
        }
        let result = Locked<JoinedLinkResult?>(nil)
        DispatchQueue.global(qos: .utility).async { result.update { $0 = read.run() } }
        _ = pumpMainRunLoop { result.get() != nil }
        if let value = result.get() { sampler.finishJoinedLink(read, result: value, isWanted: true) }
    }
    readLink(wifi: true)
    check(store.readings.wifi != nil && sampler.lastLinkHadWiFi, "a Wi-Fi read publishes the link")
    readLink(wifi: false)
    check(store.readings.wifi == nil && store.readings.temperatures != nil && !sampler.lastLinkHadWiFi,
          "a read without the Wi-Fi link clears the old link value")
}

// MARK: - Tab strip on every tab

@MainActor
private func runTabStripLightChecks(_ check: (Bool, String) -> Void) {
    let battery = BatterySnapshot(isPresent: true, percentage: 70)
    let light = LightLoad(cpuPercent: 12.4, memoryPercent: 61.6)
    let off = PanelChromeModel.tabValues(system: makeSystemSnapshot(at: 1, usage: 95, memoryUsed: 6), carried: .none,
                                         battery: battery, devices: nil, systemLive: false, devicesLive: false, light: light)
    check(off == PanelTabValues(cpuPercent: 12, memoryPercent: 62, batteryPercent: 70),
          "on Power and Devices the strip shows the recorder's latest CPU and memory")
    let live = PanelChromeModel.tabValues(system: makeSystemSnapshot(at: 1, usage: 95, memoryUsed: 6), carried: .none,
                                          battery: battery, devices: nil, systemLive: true, devicesLive: false, light: light)
    check(live.cpuPercent == 95 && live.memoryPercent == 75, "while the system is sampled its own values win")

    let reads = Locked<[SystemReadParts]>([])
    let sources = ExtraSources(host: { PreviewFixtures.host }, wifi: { PreviewFixtures.wifi },
                               temperatures: { PreviewFixtures.temperatures }, accessories: { PreviewFixtures.accessories })
    let monitor = MonitorModel(processRead: { PreviewFixtures.processes }, extraSources: sources, usesDeviceMonitor: false,
                               systemReadParts: { parts in
                                   let first: Bool = reads.update { list -> Bool in
                                       list.append(parts)
                                       return list.count == 1
                                   }
                                   return makeSystemSnapshot(at: 1, usage: first ? nil : 30.2, memoryUsed: 6)
                               })
    monitor.page = .devices
    monitor.updateVisibility(true)
    check(pumpMainRunLoop { monitor.tabValues.values.memoryPercent == 75 }, "the Devices tab gets memory % for the strip")
    check(pumpMainRunLoop(timeout: 3) { monitor.tabValues.values.cpuPercent == 30 }, "and CPU % from the warm-up read")
    check(reads.get().allSatisfy { $0 == .background }, "the strip's values are the recorder's reads: nothing is read twice")
    monitor.stop()
    _ = pumpMainRunLoop(timeout: 0.1) { false }
    let before = reads.get().count
    _ = pumpMainRunLoop(timeout: 1.3) { false }
    check(reads.get().count == before && monitor.tabValues.values.cpuPercent == nil && monitor.tabValues.values.memoryPercent == nil,
          "with nothing else to read, nothing is read for the strip once the panel closes, and its values go")
}

// MARK: - Menu bar titles

private func runStatusTitleFixChecks(_ check: (Bool, String) -> Void) {
    let absent = BatterySnapshot(isPresent: false, availability: .absent)
    let sparkline = StatusItemPresentation.content(metric: .cpuGraph, battery: absent,
                                                   reading: MenuBarReading(cpuPercent: 23, graphic: .sparkline(DSMenuBarSparkline(samples: [23]))))
    check(sparkline.title == " 23%" && sparkline.graphic != nil, "the sparkline style shows its percentage after the line")
    check(StatusItemPresentation.layout(title: sparkline.title, hasGlyph: true).image == .imageLeading,
          "the sparkline leads its percentage")
    let idle = StatusItemPresentation.content(metric: .cpuGraph, battery: absent,
                                              reading: MenuBarReading(cpuPercent: 6, graphic: .sparkline(DSMenuBarSparkline(samples: [6]))))
    check(idle.title == " \u{2007}6%", "a one-digit sparkline percentage is padded like the CPU title")
    let cores = StatusItemPresentation.content(metric: .cores, battery: absent, reading: MenuBarReading(cpuPercent: 23))
    check(cores.title.isEmpty, "the core bars have no title")

    check(BatteryPresentation.statusItemTitle(BatterySnapshot(isPresent: true, percentage: 5)) == " \u{2007}5%",
          "a one-digit battery title is padded to two digits")
    check(BatteryPresentation.statusItemTitle(BatterySnapshot(isPresent: true, percentage: 50)) == " 50%", "battery title")
}

// MARK: - Small states

@MainActor
private func runSmallStateFixChecks(_ check: (Bool, String) -> Void) {
    let critical = DevicesPageModel.device(ConnectedDeviceSnapshot(id: "1", productType: "iPhone16,1", kind: .iPhone,
                                                                    batteryPercentage: 6))
    let warning = DevicesPageModel.device(ConnectedDeviceSnapshot(id: "2", productType: "iPhone16,1", kind: .iPhone,
                                                                   batteryPercentage: 15))
    check(critical.tone == .critical && critical.state?.contains(DSStrings.veryLow) == true,
          "a device at the critical level says very low")
    check(warning.tone == .warning && warning.state?.contains(DSStrings.low) == true
            && warning.state?.contains(DSStrings.veryLow) == false, "a device at the warning level says low")

    let pages = PanelPageStates()
    pages.hover.set(.cpu, slot: 12)
    pages.hover.set(.network, slot: 3)
    pages.memory.setHovered("app:a")
    pages.pointerLeft()
    check(pages.hover.slots.isEmpty && pages.memory.hoveredID == nil,
          "closing the panel or changing the tab clears hover read-outs and the hovered row")

    check(PanelVisibility.samples(shown: true, occluded: false, suspended: false), "a shown panel samples")
    check(!PanelVisibility.samples(shown: true, occluded: true, suspended: false),
          "a pinned panel whose window is hidden (another Space, screen saver) does not sample")
    check(!PanelVisibility.samples(shown: true, occluded: false, suspended: true)
            && !PanelVisibility.samples(shown: false, occluded: false, suspended: false),
          "a suspended or closed panel does not sample")
}
