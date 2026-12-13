import Foundation
import SystemCore
import DeviceCore

// The activity readings (sleep and wake, idle time, pressure, counts, capture, GPU time per app,
// purgeable space) are read only while the visible content shows them: on their own queue,
// every 2 s, the GPU's a second time at first; dropped once hidden, and nothing is read then.

@MainActor
func runActivitySamplingChecks(_ check: (Bool, String) -> Void) {
    let off = SamplingDemand.none
    check(SamplingPolicy.activityInterval(panelVisible: true, demand: SamplingDemand(activity: true), isSleeping: false, lowPower: false) == 2
            && SamplingPolicy.activityInterval(panelVisible: true, demand: SamplingDemand(capture: true), isSleeping: false, lowPower: true) == 5,
          "activity: every 2 s, 5 s in Low Power Mode")
    check(SamplingPolicy.activityInterval(panelVisible: false, demand: SamplingDemand(gpuApps: true), isSleeping: false, lowPower: false) == nil
            && SamplingPolicy.activityInterval(panelVisible: true, demand: SamplingDemand(purgeable: true), isSleeping: true, lowPower: false) == nil
            && SamplingPolicy.activityInterval(panelVisible: true, demand: off, isSleeping: false, lowPower: false) == nil,
          "activity: nothing while hidden, asleep or not shown")
    // Memory reads the activity counters (the thread count under the process table); no
    // standard tab reads GPU time per app, capture or purgeable space.
    check(MonitorPage.allCases.filter { SamplingDemand.page($0).readsActivity } == [.memory]
            && MonitorPage.allCases.allSatisfy { page in
                let demand = SamplingDemand.page(page)
                return !demand.gpuApps && !demand.capture && !demand.purgeable
            },
          "activity: the Memory tab reads the counters, no standard tab the others")
    check(SamplingDemand(activity: true).union(SamplingDemand(gpuApps: true)) == SamplingDemand(activity: true, gpuApps: true)
            && SamplingDemand(capture: true).union(off).capture && off.union(SamplingDemand(purgeable: true)).purgeable,
          "activity: a union keeps every flag")

    let calls = Locked<[String]>([])
    let onMain = Locked(false)
    func note(_ name: String) {
        if Thread.isMainThread { onMain.update { $0 = true } }
        calls.update { $0.append(name) }
    }
    func reads() -> Int { calls.get().filter { $0 != "reset" }.count }
    let now = Date()
    let sources = ActivitySources(
        activity: {
            note("activity")
            return SystemActivity(awakeSince: now.addingTimeInterval(-1_500), inputIdleSeconds: 12, thermalPressure: .nominal,
                                  processCount: 617, threadCount: 3_247)
        },
        capture: {
            note("capture")
            return CaptureActivity(microphone: .inUse, camera: .notInUse)
        },
        gpuApps: {
            let first = !calls.get().contains("gpu")
            note("gpu")
            let apps = first ? [] : [GPUAppUsage(id: "app:a", name: "A", processCount: 1, gpuPercent: 12.3)]
            return GPUAppSnapshot(timestamp: Date(), isSupported: true, apps: apps, appCount: apps.count, otherUserProcessCount: 3,
                                  intervalSeconds: first ? nil : 0.25, limitations: [])
        },
        resetGPUApps: { note("reset") },
        volumes: {
            note("volumes")
            return [VolumeStats(name: "Macintosh HD", fileSystem: "apfs", totalBytes: 500_000_000_000, freeBytes: 100_000_000_000,
                                availableBytes: 90_000_000_000, isRoot: true, isRemovable: false,
                                importantUsageAvailableBytes: 130_800_000_000)]
        })
    let monitor = MonitorModel(systemRead: { makeSystemSnapshot(at: 1, usage: 1) }, processRead: { emptyProcesses() },
                               usesDeviceMonitor: false, activitySources: sources)
    monitor.demandOverride = SamplingDemand(activity: true, gpuApps: true, capture: true, purgeable: true)
    pumpMainRunLoop(timeout: 0.3) { false }
    check(calls.get().isEmpty && !monitor.activity.isRunning, "activity: nothing is read before the panel shows")
    monitor.updateVisibility(true)
    check(pumpMainRunLoop { monitor.activityStore.gpuApps?.first?.percent == "12.3%" },
          "activity: the GPU list from its second read, a quarter second after the first")
    let readings = monitor.activityStore.readings
    check(readings.processes == "617" && readings.threads == "3,247" && readings.inputIdleParts != nil && readings.isCapturing
            && readings.camera != nil, "activity: counts, idle time and capture, mapped for display")
    check(monitor.activityStore.purgeable["/"] == "40.8 GB", "activity: the startup volume's purgeable space")
    check(!onMain.get(), "activity: nothing is read on the main thread")
    monitor.stop()
    pumpMainRunLoop(timeout: 0.1) { false }
    let atClose = reads()
    pumpMainRunLoop(timeout: 2.5) { false }
    check(reads() == atClose && !monitor.activity.isRunning, "activity: nothing is read while hidden")
    check(monitor.activityStore.readings == ActivityReadings() && monitor.activityStore.gpuApps == nil
            && monitor.activityStore.purgeable.isEmpty, "activity: what is hidden is dropped, never kept stale")
    check(calls.get().contains("reset"), "activity: the GPU window starts over the next time it shows")

    monitor.demandOverride = nil
    monitor.select(.power)
    monitor.updateVisibility(true)
    pumpMainRunLoop(timeout: 0.3) { false }
    check(reads() == atClose, "activity: the Power tab reads none of them")
    monitor.select(.system)
    pumpMainRunLoop(timeout: 0.3) { false }
    check(reads() == atClose, "activity: nor the System tab (its Uptime tooltip reads the wake time itself)")
    let before = calls.get().count
    monitor.select(.memory)
    pumpMainRunLoop(timeout: 0.3) { false }
    let onMemory = calls.get().dropFirst(before)
    check(!onMemory.isEmpty && onMemory.allSatisfy { $0 == "activity" }, "activity: the Memory tab reads the counters only")
    monitor.stop()
}
