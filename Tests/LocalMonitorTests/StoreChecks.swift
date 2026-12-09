import Foundation
import Combine
import SystemCore
import DeviceCore

// The rule that carries CPU usage and network rates across a sampling restart, the stores that
// publish each tab's data separately from the panel chrome, and the footer caption rules.

func runSnapshotContinuityChecks(_ check: (Bool, String) -> Void) {
    let earlier = makeSystemSnapshot(at: 100, usage: 41.5, download: 3000, upload: 700, received: 111)
    let first = makeSystemSnapshot(at: 200, usage: nil, memoryUsed: 6, gpu: 9, received: 999)

    // Nothing is invented without an earlier value.
    let alone = SnapshotContinuity.carryingForward(first, from: nil)
    check(alone.cpu?.usagePercent == nil && alone.network?.downloadBytesPerSecond == nil
            && alone.network?.uploadBytesPerSecond == nil, "no earlier snapshot: nothing is carried")
    let fromEmpty = SnapshotContinuity.carryingForward(first, from: makeSystemSnapshot(at: 50, usage: nil))
    check(fromEmpty.cpu?.usagePercent == nil && fromEmpty.network?.downloadBytesPerSecond == nil,
          "an earlier snapshot without values carries nothing")

    // The delta fields come from the earlier snapshot; everything else is as measured.
    let carried = SnapshotContinuity.carryingForward(first, from: earlier)
    check(carried.cpu?.usagePercent == 41.5, "CPU usage is carried forward")
    check(carried.network?.downloadBytesPerSecond == 3000 && carried.network?.uploadBytesPerSecond == 700,
          "network rates are carried forward")
    check(carried.timestamp == first.timestamp && carried.uptimeSeconds == 200, "timestamp and uptime stay as measured")
    check(carried.network?.receivedBytes == 999 && carried.network?.sentBytes == 50 && carried.network?.intervalSeconds == nil,
          "network totals and interval stay as measured")
    check(carried.cpu?.logicalCoreCount == 8 && carried.cpu?.physicalCoreCount == 4 && carried.cpu?.loadAverage1 == 1.5
            && carried.cpu?.loadAverage5 == nil && carried.cpu?.loadAverage15 == 0.8, "other CPU fields stay as measured")
    check(carried.memory?.usedBytes == 6 && carried.gpu?.utilizationPercent == 9 && carried.gpu?.name == "Test GPU"
            && carried.disk?.availableBytes == 30 && carried.thermalState == .nominal
            && !carried.isLowPowerModeEnabled && carried.limitations == ["note"], "all other groups stay as measured")
    // The carried snapshot shows the rows the bare first snapshot would drop.
    L10n.language = .english
    check(!VisibleMetrics.cpuRows(first.cpu).contains { $0.title == L10n.cpuUsage }
            && VisibleMetrics.cpuRows(carried.cpu).first?.title == L10n.cpuUsage && VisibleMetrics.cpuGauge(carried.cpu) != nil,
          "the CPU usage row and gauge stay visible")
    check(VisibleMetrics.networkRows(first.network).count == 1 && VisibleMetrics.networkRows(carried.network).count == 3,
          "the network rate rows stay visible")

    // Measured values are never replaced.
    let measured = makeSystemSnapshot(at: 300, usage: 5, download: 10, upload: 20)
    let kept = SnapshotContinuity.carryingForward(measured, from: earlier)
    check(kept.cpu?.usagePercent == 5 && kept.network?.downloadBytesPerSecond == 10 && kept.network?.uploadBytesPerSecond == 20,
          "measured values win over earlier ones")
    let zero = SnapshotContinuity.carryingForward(makeSystemSnapshot(at: 300, usage: 0, download: 0, upload: 0), from: earlier)
    check(zero.cpu?.usagePercent == 0 && zero.network?.downloadBytesPerSecond == 0, "a measured zero is a value, not a gap")

    // Each field is carried on its own.
    let partial = SnapshotContinuity.carryingForward(makeSystemSnapshot(at: 300, usage: 12, download: 64, upload: nil), from: earlier)
    check(partial.cpu?.usagePercent == 12 && partial.network?.downloadBytesPerSecond == 64
            && partial.network?.uploadBytesPerSecond == 700 && partial.network?.intervalSeconds == 2,
          "only the missing rate is carried")
    let onlyCPU = SnapshotContinuity.carryingForward(first, from: makeSystemSnapshot(at: 90, usage: 33))
    check(onlyCPU.cpu?.usagePercent == 33 && onlyCPU.network?.downloadBytesPerSecond == nil, "CPU carried without network rates")

    // A group that could not be read at all is not made up from the earlier snapshot.
    let unreadable = SnapshotContinuity.carryingForward(makeSystemSnapshot(at: 300, usage: nil, hasCPU: false, hasNetwork: false), from: earlier)
    check(unreadable.cpu == nil && unreadable.network == nil, "a group that was not read stays absent")
    let fromUnreadable = SnapshotContinuity.carryingForward(first, from: makeSystemSnapshot(at: 90, usage: nil, hasCPU: false, hasNetwork: false))
    check(fromUnreadable.cpu?.usagePercent == nil && fromUnreadable.network?.downloadBytesPerSecond == nil,
          "nothing to carry from a snapshot whose groups were not read")
}

@MainActor
func runStoreChecks(_ check: (Bool, String) -> Void) {
    // System store: sessions, carry-forward on the first snapshot only, history as measured.
    let store = SystemStore()
    var systemChanges = 0
    let systemObserver = store.objectWillChange.sink { systemChanges += 1 }
    check(store.snapshot == nil && !store.isSampling && store.history == SystemHistory(), "system store starts empty")
    store.setSampling(true)
    check(store.isSampling && systemChanges == 1, "sampling start is published")
    store.setSampling(true)
    check(systemChanges == 1, "an unchanged sampling state is not published again")

    store.publish(makeSystemSnapshot(at: 1, usage: nil))
    check(store.snapshot?.cpu?.usagePercent == nil && store.snapshot?.network?.downloadBytesPerSecond == nil,
          "the very first snapshot has nothing to carry and invents nothing")
    store.publish(makeSystemSnapshot(at: 1.25, usage: 20, download: 100, upload: 40))
    check(store.snapshot?.cpu?.usagePercent == 20, "the warm-up sample brings measured values")
    check(systemChanges == 3, "one notification per published sample")

    // Close and reopen: a new session whose first snapshot has no deltas.
    store.setSampling(false)
    check(!store.isSampling && store.snapshot?.cpu?.usagePercent == 20, "closing keeps the last snapshot")
    store.setSampling(true)
    store.publish(makeSystemSnapshot(at: 60, usage: nil, memoryUsed: 6, received: 777))
    check(store.snapshot?.cpu?.usagePercent == 20 && store.snapshot?.network?.downloadBytesPerSecond == 100
            && store.snapshot?.network?.uploadBytesPerSecond == 40, "on reopen the delta rows are never absent")
    check(store.snapshot?.timestamp == Date(timeIntervalSince1970: 60) && store.snapshot?.memory?.usedBytes == 6
            && store.snapshot?.network?.receivedBytes == 777, "everything else is the new measurement")
    store.publish(makeSystemSnapshot(at: 60.25, usage: 35, download: 300, upload: 10))
    check(store.snapshot?.cpu?.usagePercent == 35 && store.snapshot?.network?.downloadBytesPerSecond == 300,
          "the warm-up sample replaces the carried values")
    store.publish(makeSystemSnapshot(at: 62, usage: nil))
    check(store.snapshot?.cpu?.usagePercent == nil && store.snapshot?.network?.downloadBytesPerSecond == nil,
          "only the first snapshot of a session carries values; later gaps are shown as gaps")

    // Restart while sampling (tab change, power state): again a first snapshot.
    store.publish(makeSystemSnapshot(at: 64, usage: 50, download: 1, upload: 2))
    store.setSampling(true)
    store.publish(makeSystemSnapshot(at: 66, usage: nil))
    check(store.snapshot?.cpu?.usagePercent == 50, "a restart without a stop also starts a new session")

    // History records what was measured, including the gaps, and survives the close.
    check(store.history.cpuUsagePercent.map { $0.value } == [nil, 20, nil, 35, nil, 50, nil],
          "history never contains carried values")
    check(store.history.networkDownloadBytesPerSecond.map { $0.value } == [nil, 100, nil, 300, nil, 1, nil],
          "network history as measured")
    check(store.history.memoryUsedFraction.count == 7 && store.history.cpuUsagePercent.first?.timestamp == Date(timeIntervalSince1970: 1),
          "history is kept across close and reopen")
    let bounded = SystemStore(historyCapacity: 4)
    bounded.setSampling(true)
    for index in 0..<50 { bounded.publish(makeSystemSnapshot(at: Double(index), usage: Double(index))) }
    check(bounded.history.cpuUsagePercent.map { $0.value } == [46, 47, 48, 49], "store history stays bounded")
    let seeded = SystemStore(initialSnapshot: makeSystemSnapshot(at: 5, usage: 9))
    check(seeded.snapshot?.cpu?.usagePercent == 9 && seeded.history.cpuUsagePercent.isEmpty && !seeded.isSampling,
          "a preview seed is displayed but not recorded")
    systemObserver.cancel()

    // Device store.
    let devices = DeviceStore()
    var deviceChanges = 0
    let deviceObserver = devices.objectWillChange.sink { deviceChanges += 1 }
    check(devices.snapshot == nil && !devices.showsProgress, "device store starts empty")
    devices.setShowsProgress(false)
    check(deviceChanges == 0, "unchanged progress is not published")
    devices.setShowsProgress(true)
    check(devices.showsProgress && deviceChanges == 1, "progress is published")
    devices.publish(DeviceSnapshot(status: .noDevice, message: ""))
    check(devices.snapshot?.status == .noDevice && !devices.showsProgress, "a result ends the progress display")
    devices.publish(DeviceSnapshot(status: .available, devices: [ConnectedDeviceSnapshot(id: "0", kind: .iPhone)], message: ""))
    check(devices.snapshot?.devices.count == 1 && deviceChanges == 4, "silent results are published once each")
    check(DeviceStore(initialSnapshot: DeviceSnapshot(status: .timedOut, message: "")).snapshot?.status == .timedOut,
          "device preview seed")
    deviceObserver.cancel()

    // The model publishes page-level state only: data goes through the stores.
    let monitor = MonitorModel(initialDevices: DeviceSnapshot(status: .noDevice, message: ""),
                               initialSystem: makeSystemSnapshot(at: 7, usage: 11))
    check(monitor.system?.cpu?.usagePercent == 11 && monitor.devices?.status == .noDevice,
          "model accessors forward to the stores")
    check(monitor.systemStore.snapshot?.timestamp == monitor.system?.timestamp
            && monitor.deviceStore.snapshot == monitor.devices, "stores hold the seeded snapshots")
    var chromeChanges = 0
    let chromeObserver = monitor.objectWillChange.sink { chromeChanges += 1 }
    monitor.systemStore.setSampling(true)
    monitor.systemStore.publish(makeSystemSnapshot(at: 8, usage: 12))
    monitor.systemStore.setSampling(false)
    monitor.deviceStore.setShowsProgress(true)
    monitor.deviceStore.publish(DeviceSnapshot(status: .timedOut, message: ""))
    check(chromeChanges == 0, "system samples and device reads do not invalidate the panel chrome")
    check(monitor.system?.cpu?.usagePercent == 12 && monitor.devices?.status == .timedOut && !monitor.isSampling
            && !monitor.showsDeviceProgress, "the accessors follow the stores")
    monitor.page = .battery
    check(chromeChanges == 1, "a tab change does")
    monitor.updateVisibility(true)
    monitor.updateVisibility(false)
    check(chromeChanges == 1, "opening and closing the panel on another tab publishes nothing on the model")
    chromeObserver.cancel()
}

func runSamplingCaptionChecks(_ check: (Bool, String) -> Void) {
    for language in AppLanguage.allCases {
        L10n.language = language
        let tag = language.rawValue
        check(SamplingCaption.system(isSampling: true, lowPower: false) == L10n.systemSamplingEvery(seconds: 2),
              "system caption while sampling (\(tag))")
        check(SamplingCaption.system(isSampling: true, lowPower: true) == L10n.systemSamplingEvery(seconds: 5),
              "system caption in Low Power Mode (\(tag))")
        check(SamplingCaption.system(isSampling: false, lowPower: false) == L10n.systemSamplingPaused,
              "system caption when paused (\(tag))")
        check(SamplingCaption.battery(hasBattery: true, lowPower: false) == L10n.batteryRefreshEvery(seconds: 5)
                && SamplingCaption.battery(hasBattery: true, lowPower: true) == L10n.batteryRefreshEvery(seconds: 10),
              "battery caption follows its interval (\(tag))")
        check(SamplingCaption.battery(hasBattery: false, lowPower: false) == L10n.batteryEventsOnlyCaption,
              "battery caption without a battery (\(tag))")
        check(SamplingCaption.devices(lastIssue: nil, lowPower: false) == L10n.devicesCheckEvery(seconds: 10)
                && SamplingCaption.devices(lastIssue: .deviceUnreadable, lowPower: false) == L10n.devicesCheckEvery(seconds: 10),
              "devices caption while re-reading (\(tag))")
        check(SamplingCaption.devices(lastIssue: nil, lowPower: true) == L10n.devicesPolicyCaption
                && SamplingCaption.devices(lastIssue: .notificationCleanupFailed, lowPower: false) == L10n.devicesPolicyCaption,
              "devices caption without a timer (\(tag))")
    }
}
