import Foundation
import Combine
import SystemCore
import DeviceCore

// The rule that carries CPU usage and network rates across a sampling restart, the stores that
// publish each tab's data separately from the panel chrome, and the footer caption rules.

/// Canonical JSON of a snapshot, to compare two of them field for field, including any field
/// `SystemCore` adds later (the type is `Codable`, not `Equatable`).
private func encoded(_ snapshot: SystemSnapshot?) -> Data? {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return snapshot.flatMap { try? encoder.encode($0) }
}

func runSnapshotContinuityChecks(_ check: (Bool, String) -> Void) {
    let earlier = makeSystemSnapshot(at: 100, usage: 41.5, download: 3000, upload: 700, received: 111)
    let first = makeSystemSnapshot(at: 200, usage: nil, memoryUsed: 6, gpu: 9, received: 999)
    let onScreen = SnapshotContinuity.displayed(earlier, carried: .none)
    check(onScreen == DeltaValues(cpuUsagePercent: 41.5, downloadBytesPerSecond: 3000, uploadBytesPerSecond: 700),
          "a measured snapshot displays its own deltas")
    check(SnapshotContinuity.displayed(nil, carried: onScreen) == .none, "nothing is displayed without a snapshot")
    check(SnapshotContinuity.displayed(first, carried: .none) == .none, "a first snapshot alone displays no deltas")

    // Nothing is invented without an earlier value.
    check(SnapshotContinuity.carried(for: first, previouslyDisplayed: .none) == .none, "no earlier values: nothing is carried")
    let emptyBefore = SnapshotContinuity.displayed(makeSystemSnapshot(at: 50, usage: nil), carried: .none)
    check(SnapshotContinuity.carried(for: first, previouslyDisplayed: emptyBefore) == .none,
          "an earlier snapshot without values carries nothing")

    // The deltas the first snapshot lacks come from what was on screen before.
    let carried = SnapshotContinuity.carried(for: first, previouslyDisplayed: onScreen)
    check(carried == onScreen, "CPU usage and network rates are carried")
    check(SnapshotContinuity.displayed(first, carried: carried) == onScreen, "and are on screen under the first snapshot")
    // The rows the bare first snapshot would drop stay visible, with the earlier values.
    L10n.language = .english
    let carriedCPURows = VisibleMetrics.cpuRows(first.cpu, carried: carried)
    check(!VisibleMetrics.cpuRows(first.cpu).contains { $0.title == L10n.cpuUsage } && VisibleMetrics.cpuGauge(first.cpu) == nil,
          "without carried values the first snapshot has no CPU usage row or gauge")
    check(carriedCPURows.first?.title == L10n.cpuUsage && carriedCPURows.first?.value == MonitorFormat.percent(41.5)
            && VisibleMetrics.cpuGauge(first.cpu, carried: carried)?.fraction == 0.415,
          "the CPU usage row and gauge stay visible")
    check(carriedCPURows.count == VisibleMetrics.cpuRows(first.cpu).count + 1, "the other CPU rows are the measured ones")
    let carriedNetworkRows = VisibleMetrics.networkRows(first.network, carried: carried)
    check(VisibleMetrics.networkRows(first.network).count == 1 && carriedNetworkRows.count == 3
            && carriedNetworkRows[0].value == MonitorFormat.bytesPerSecond(3000)
            && carriedNetworkRows[1].value == MonitorFormat.bytesPerSecond(700)
            && carriedNetworkRows[2] == VisibleMetrics.networkRows(first.network)[0],
          "the network rate rows stay visible above the measured totals")
    check(VisibleMetrics.cpuGauge(first.cpu, carried: DeltaValues(cpuUsagePercent: .nan)) == nil,
          "a carried value that is not finite gives no gauge")

    // Measured values are never replaced.
    let measured = makeSystemSnapshot(at: 300, usage: 5, download: 10, upload: 20)
    check(SnapshotContinuity.carried(for: measured, previouslyDisplayed: onScreen) == .none, "nothing is carried under measured values")
    check(VisibleMetrics.cpuRows(measured.cpu, carried: onScreen).first?.value == MonitorFormat.percent(5)
            && VisibleMetrics.cpuGauge(measured.cpu, carried: onScreen)?.fraction == 0.05
            && VisibleMetrics.networkRows(measured.network, carried: onScreen)[0].value == MonitorFormat.bytesPerSecond(10)
            && VisibleMetrics.networkRows(measured.network, carried: onScreen)[1].value == MonitorFormat.bytesPerSecond(20),
          "measured values win over carried ones")
    let zero = makeSystemSnapshot(at: 300, usage: 0, download: 0, upload: 0)
    check(SnapshotContinuity.carried(for: zero, previouslyDisplayed: onScreen) == .none
            && VisibleMetrics.cpuRows(zero.cpu, carried: onScreen).first?.value == MonitorFormat.percent(0),
          "a measured zero is a value, not a gap")

    // Each field is carried on its own.
    let partial = SnapshotContinuity.carried(for: makeSystemSnapshot(at: 300, usage: 12, download: 64, upload: nil),
                                             previouslyDisplayed: onScreen)
    check(partial == DeltaValues(uploadBytesPerSecond: 700), "only the missing rate is carried")
    let cpuBefore = SnapshotContinuity.displayed(makeSystemSnapshot(at: 90, usage: 33), carried: .none)
    check(SnapshotContinuity.carried(for: first, previouslyDisplayed: cpuBefore) == DeltaValues(cpuUsagePercent: 33),
          "CPU carried without network rates")

    // A group that could not be read at all is not made up from the earlier values.
    let unreadable = makeSystemSnapshot(at: 300, usage: nil, hasCPU: false, hasNetwork: false)
    check(SnapshotContinuity.carried(for: unreadable, previouslyDisplayed: onScreen) == .none
            && SnapshotContinuity.displayed(unreadable, carried: onScreen) == .none,
          "nothing is carried into a group that was not read")
    check(VisibleMetrics.cpuRows(nil, carried: onScreen).isEmpty && VisibleMetrics.cpuGauge(nil, carried: onScreen) == nil
            && VisibleMetrics.networkRows(nil, carried: onScreen).isEmpty, "a group that was not read stays absent")
    let unreadBefore = SnapshotContinuity.displayed(makeSystemSnapshot(at: 90, usage: nil, hasCPU: false, hasNetwork: false),
                                                    carried: onScreen)
    check(SnapshotContinuity.carried(for: first, previouslyDisplayed: unreadBefore) == .none,
          "nothing to carry from a snapshot whose groups were not read")

    // A restart before the warm-up sample: what was on screen then is still what is carried.
    let restarted = makeSystemSnapshot(at: 201, usage: nil)
    check(SnapshotContinuity.carried(for: restarted, previouslyDisplayed: SnapshotContinuity.displayed(first, carried: carried))
            == onScreen, "carried values survive a second restart")
}

@MainActor
func runStoreChecks(_ check: (Bool, String) -> Void) {
    // System store: sessions, carried values next to the first snapshot only, history as measured.
    let store = SystemStore()
    var systemChanges = 0
    let systemObserver = store.objectWillChange.sink { systemChanges += 1 }
    check(store.snapshot == nil && !store.isSampling && store.history == SystemHistory() && store.carried == .none,
          "system store starts empty")
    store.setSampling(true)
    check(store.isSampling && systemChanges == 1, "sampling start is published")
    store.setSampling(true)
    check(systemChanges == 1, "an unchanged sampling state is not published again")

    store.publish(makeSystemSnapshot(at: 1, usage: nil))
    check(store.snapshot?.cpu?.usagePercent == nil && store.snapshot?.network?.downloadBytesPerSecond == nil
            && store.carried == .none, "the very first snapshot has nothing to carry and invents nothing")
    store.publish(makeSystemSnapshot(at: 1.25, usage: 20, download: 100, upload: 40))
    check(store.snapshot?.cpu?.usagePercent == 20 && store.carried == .none, "the warm-up sample brings measured values")
    check(systemChanges == 3, "one notification per published sample")

    // Close and reopen: a new session whose first snapshot has no deltas.
    store.setSampling(false)
    check(!store.isSampling && store.snapshot?.cpu?.usagePercent == 20, "closing keeps the last snapshot")
    store.setSampling(true)
    let reopened = makeSystemSnapshot(at: 60, usage: nil, memoryUsed: 6, received: 777)
    // Read by an observer at the moment `snapshot` changes: the carried values are already there.
    var carriedAtPublication: DeltaValues?
    let publicationObserver = store.$snapshot.dropFirst().sink { _ in carriedAtPublication = store.carried }
    store.publish(reopened)
    publicationObserver.cancel()
    let reopenedDeltas = DeltaValues(cpuUsagePercent: 20, downloadBytesPerSecond: 100, uploadBytesPerSecond: 40)
    check(store.carried == reopenedDeltas && carriedAtPublication == reopenedDeltas, "on reopen the delta rows are never absent")
    check(encoded(reopened) != nil && encoded(store.snapshot) == encoded(reopened),
          "the published snapshot is the measured one, field for field")
    check(store.snapshot?.cpu?.usagePercent == nil && store.snapshot?.network?.downloadBytesPerSecond == nil,
          "carried values are never written into the snapshot")
    store.publish(makeSystemSnapshot(at: 60.25, usage: 35, download: 300, upload: 10))
    check(store.snapshot?.cpu?.usagePercent == 35 && store.snapshot?.network?.downloadBytesPerSecond == 300
            && store.carried == .none, "the warm-up sample replaces the carried values")
    store.publish(makeSystemSnapshot(at: 62, usage: nil))
    check(store.snapshot?.cpu?.usagePercent == nil && store.carried == .none,
          "only the first snapshot of a session carries values; later gaps are shown as gaps")

    // Restart while sampling (tab change, power state): again a first snapshot.
    store.publish(makeSystemSnapshot(at: 64, usage: 50, download: 1, upload: 2))
    store.setSampling(true)
    store.publish(makeSystemSnapshot(at: 66, usage: nil))
    check(store.carried.cpuUsagePercent == 50, "a restart without a stop also starts a new session")
    // Restarted once more before any sample with deltas arrived.
    store.setSampling(true)
    store.publish(makeSystemSnapshot(at: 66.1, usage: nil))
    check(store.carried == DeltaValues(cpuUsagePercent: 50, downloadBytesPerSecond: 1, uploadBytesPerSecond: 2),
          "a restart before the warm-up sample keeps the carried values")

    // History records what was measured, including the gaps, and survives the close.
    check(store.history.cpuUsagePercent.map { $0.value } == [nil, 20, nil, 35, nil, 50, nil, nil],
          "history never contains carried values")
    check(store.history.networkDownloadBytesPerSecond.map { $0.value } == [nil, 100, nil, 300, nil, 1, nil, nil],
          "network history as measured")
    check(store.history.memoryUsedFraction.count == 8 && store.history.cpuUsagePercent.first?.timestamp == Date(timeIntervalSince1970: 1),
          "history is kept across close and reopen")
    let bounded = SystemStore(historyCapacity: 4)
    bounded.setSampling(true)
    for index in 0..<50 { bounded.publish(makeSystemSnapshot(at: Double(index), usage: Double(index))) }
    check(bounded.history.cpuUsagePercent.map { $0.value } == [46, 47, 48, 49], "store history stays bounded")
    let seeded = SystemStore(initialSnapshot: makeSystemSnapshot(at: 5, usage: 9))
    check(seeded.snapshot?.cpu?.usagePercent == 9 && seeded.history.cpuUsagePercent.isEmpty && !seeded.isSampling
            && seeded.carried == .none, "a preview seed is displayed but not recorded")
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
