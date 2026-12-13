import Foundation
import SystemCore
import DeviceCore

// The activity readings for `--preview-fixture` and the checks: the same Mac as the other
// fixtures (its process counts are `processes`'), awake since its lid was opened 31 minutes ago
// (`recorded` has that sleep), earbuds on a call, the camera on, three apps on the GPU and some
// purgeable space on its volume.
extension PreviewFixtures {
    static var activity: SystemActivity {
        let now: Date = Date()
        let boot: Date = now.addingTimeInterval(-442_020)
        let sleep: Date = now.addingTimeInterval(-2_100)
        let wake: Date = now.addingTimeInterval(-1_860)
        return SystemActivity(timestamp: now, bootTime: boot, lastSleep: sleep, lastWake: wake, awakeSince: wake,
                              inputIdleSeconds: 14, thermalPressure: .nominal, processCount: 357, userProcessCount: 29,
                              threadCount: 3_207)
    }

    /// Earbuds on a call (they may only be playing) and the camera in use.
    static var capture: CaptureActivity { CaptureActivity(microphone: .inUseOrPlaying, camera: .inUse) }

    static var gpuApps: GPUAppSnapshot {
        let apps: [GPUAppUsage] = [GPUAppUsage(id: "app:com.apple.Safari", name: "Safari", processCount: 2, gpuPercent: 6.4),
                                   GPUAppUsage(id: "app:com.apple.dt.Xcode", name: "Xcode", processCount: 1, gpuPercent: 3.1),
                                   GPUAppUsage(id: "app:com.apple.Photos", name: "Photos", processCount: 1, gpuPercent: 0.8)]
        return GPUAppSnapshot(timestamp: Date(), isSupported: true, apps: apps, appCount: apps.count, otherUserProcessCount: 3,
                              intervalSeconds: 2, limitations: [])
    }

    /// `system`'s volume with 3.3 GB that macOS could purge, as the purgeable block reads it.
    static var purgeable: [String: String] {
        var purgeable: [String: String] = [:]
        for volume in system.volumes ?? [] {
            let readable = VolumeStats(name: volume.name, fileSystem: volume.fileSystem, totalBytes: volume.totalBytes,
                                       freeBytes: volume.freeBytes, availableBytes: volume.availableBytes, isRoot: volume.isRoot,
                                       isRemovable: volume.isRemovable,
                                       importantUsageAvailableBytes: volume.availableBytes + 3_300_000_000)
            purgeable[volume.id] = ActivityReadings.purgeable(readable)
        }
        return purgeable
    }

    /// Fills a preview model's activity store, which no read ever fills.
    @MainActor
    static func seedActivity(_ store: ActivityStore) {
        store.publish(ActivityReadings.make(system: activity, capture: capture, now: Date()))
        store.publish(gpuApps: GPUAppReading.make(gpuApps))
        store.publish(purgeable: purgeable)
    }
}
