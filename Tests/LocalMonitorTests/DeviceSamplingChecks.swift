import Foundation
import BatteryCore
import DeviceCore

// The Devices tab against a fake device source: the subscription is held exactly while the
// tab is visible and the Mac is awake, a change triggers a silent read, ⌘R a read with
// progress, and nothing is read anywhere else.

/// A device source whose reads return a prepared result at once.
private final class FakeDeviceSource: DeviceSource, @unchecked Sendable {
    private struct State {
        var running = false
        var starts = 0
        var stops = 0
        var reads: [Bool] = []
        var result = DeviceSnapshot(status: .noDevice, message: "")
        var onChange: (@MainActor @Sendable () -> Void)?
    }
    private let state = Locked(State())

    var isRunning: Bool { state.get().running }
    var starts: Int { state.get().starts }
    var stops: Int { state.get().stops }
    /// One entry per read: whether it allowed a stale fallback (silent reads do).
    var reads: [Bool] { state.get().reads }

    func setResult(_ result: DeviceSnapshot) { state.update { $0.result = result } }

    func start(onChange: @escaping @MainActor @Sendable () -> Void) {
        state.update { state in
            guard !state.running else { return }
            state.running = true
            state.starts += 1
            state.onChange = onChange
        }
    }

    func stop() {
        state.update { state in
            guard state.running else { return }
            state.running = false
            state.stops += 1
            state.onChange = nil
        }
    }

    func read(timeout: TimeInterval, staleFallback: Bool) async -> DeviceSnapshot {
        state.update { state -> DeviceSnapshot in
            state.reads.append(staleFallback)
            return state.result
        }
    }

    @MainActor func simulateChange() { state.get().onChange?() }
}

@MainActor
func runDeviceSamplingChecks(_ check: (Bool, String) -> Void) {
    let source = FakeDeviceSource()
    let iPhone = ConnectedDeviceSnapshot(id: "0", kind: .iPhone, batteryPercentage: 60)
    // No accessories, so that the tab value counts the iPhone alone (it counts every row the tab shows).
    let extras = ExtraSources(host: { PreviewFixtures.host }, wifi: { PreviewFixtures.wifi },
                              temperatures: { PreviewFixtures.temperatures },
                              accessories: { AccessoryBatterySnapshot(isAvailable: true) })
    let monitor = MonitorModel(systemRead: { makeSystemSnapshot(at: 1, usage: 1) }, processRead: { emptyProcesses() },
                               devices: source, extraSources: extras)

    // Other tabs never touch the source.
    monitor.updateVisibility(true)
    monitor.select(.power)
    check(source.starts == 0 && source.reads.isEmpty && !monitor.isMonitoringDevices, "no device work off the Devices tab")

    // Devices tab: subscribe, read once silently, slow timer.
    monitor.select(.devices)
    check(source.isRunning && monitor.isMonitoringDevices && monitor.isDeviceTimerRunning, "the Devices tab subscribes")
    check(pumpMainRunLoop { monitor.devices != nil } && source.reads == [true], "one silent read on open")
    check(monitor.deviceStore.snapshot?.status == .noDevice && !monitor.showsDeviceProgress, "the result is published")
    check(monitor.liveInterval == SamplingPolicy.deviceRefreshInterval(panelVisible: true, page: .devices, isSleeping: false,
                                                                        lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                                                        lastIssue: nil),
          "the header shows the slow refresh interval")

    // A plug-in: a silent read with the new device.
    source.setResult(DeviceSnapshot(status: .available, devices: [iPhone], message: ""))
    source.simulateChange()
    check(pumpMainRunLoop { monitor.devices?.devices.count == 1 } && source.reads == [true, true], "a change triggers a silent read")
    check(monitor.tabValues.values.deviceCount == 1, "the tab value follows the device count")

    // ⌘R: a read with progress and no stale fallback.
    monitor.refreshVisiblePage()
    check(monitor.showsDeviceProgress, "a manual refresh shows progress")
    check(pumpMainRunLoop { !monitor.showsDeviceProgress } && source.reads == [true, true, false], "a manual read is not stale")

    // Suspended (screen locked): the subscription and its timer are released; waking resumes.
    monitor.updateVisibility(true, sleeping: true)
    check(!source.isRunning && !monitor.isDeviceTimerRunning && source.stops == 1, "suspension releases the subscription")
    monitor.updateVisibility(true)
    check(source.isRunning && source.starts == 2 && pumpMainRunLoop { source.reads.count == 4 }, "waking subscribes and reads again")

    // Leaving the tab or closing the panel stops everything; a late change reads nothing.
    monitor.select(.system)
    check(!source.isRunning && !monitor.isMonitoringDevices && !monitor.isDeviceTimerRunning, "leaving the tab unsubscribes")
    let readsAfterLeaving = source.reads.count
    source.simulateChange()
    pumpMainRunLoop(timeout: 0.1) { false }
    check(source.reads.count == readsAfterLeaving, "no reads after leaving the tab")
    monitor.stop()
    check(!source.isRunning && !monitor.isSampling, "closing stops every read")
}
