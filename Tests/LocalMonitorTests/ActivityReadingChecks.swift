import Foundation
import SystemCore
import DeviceCore

// The activity mappings (`ActivityReadings`, `GPUAppReading`): absent readings stay absent,
// values read in both languages, durations and counts take the panel's formats.
@MainActor
func runActivityReadingChecks(_ check: (Bool, String) -> Void) {
    runActivityValueChecks(check)
    runActivityWordingChecks(check)
    runGPUAppReadingChecks(check)
    L10n.language = .english
}

private let activityBoot = Date(timeIntervalSince1970: 1_797_000_000)

/// Started at `activityBoot`, slept an hour later, woke another hour later; read 25 minutes
/// after that wake.
private func activityFixture() -> (system: SystemActivity, now: Date) {
    let sleep: Date = activityBoot.addingTimeInterval(3_600)
    let wake: Date = activityBoot.addingTimeInterval(7_200)
    let system = SystemActivity(timestamp: wake, bootTime: activityBoot, lastSleep: sleep, lastWake: wake, awakeSince: wake,
                                inputIdleSeconds: 12.4, thermalPressure: .heavy, processCount: 617, userProcessCount: 399,
                                threadCount: 3_247)
    return (system, wake.addingTimeInterval(1_500))
}

@MainActor
private func runActivityValueChecks(_ check: (Bool, String) -> Void) {
    let fixture = activityFixture()
    let capture = CaptureActivity(microphone: .inUseOrPlaying, camera: .inUse)
    L10n.language = .english
    let english = ActivityReadings.make(system: fixture.system, capture: capture, now: fixture.now)
    check(english.awakeFor == "25 min" && english.lastWake == "25 min ago" && english.lastSleep == "1h 25m ago",
          "activity: awake for and the last wake and sleep as time ago")
    check(english.inputIdle == "12 s" && english.thermalPressure == "Heavy", "activity: idle seconds and the pressure level")
    check(english.processes == "617" && english.userProcesses == "399" && english.threads == "3,247", "activity: grouped counts")
    check(english.microphone == "In use or playing" && english.camera == "In use" && english.isCapturing,
          "activity: a headset may only be playing; the camera makes the block active")
    L10n.language = .simplifiedChinese
    let chinese = ActivityReadings.make(system: fixture.system, capture: capture, now: fixture.now)
    check(chinese.awakeFor == "25 分钟" && chinese.lastWake == "25 分钟前" && chinese.lastSleep == "1h 25m前",
          "activity zh: durations and time ago")
    check(chinese.inputIdle == "12 秒" && chinese.thermalPressure == "严重" && chinese.microphone == "使用中或在播放",
          "activity zh: idle, pressure and the headset state")

    // Absent readings stay absent: no zero, no dash.
    let empty = ActivityReadings.make(system: nil, capture: nil, now: fixture.now)
    check(empty == ActivityReadings(), "activity: nothing read → every value absent")
    let bare = ActivityReadings.make(system: SystemActivity(timestamp: fixture.now), capture: CaptureActivity(microphone: nil, camera: .notInUse),
                                     now: fixture.now)
    check(bare.awakeFor == nil && bare.lastSleep == nil && bare.inputIdle == nil && bare.threads == nil && bare.microphone == nil,
          "activity: values the reader did not get are absent")
    check(bare.camera == L10n.captureState(.notInUse) && !bare.isCapturing, "activity: an idle camera is said, not active")
    let headsetOnly = ActivityReadings.make(system: nil, capture: CaptureActivity(microphone: .inUseOrPlaying, camera: .notInUse),
                                            now: fixture.now)
    check(!headsetOnly.isCapturing, "activity: a headset that may only be playing does not make the block active")

    // Durations: the Uptime tile's format from an hour on; nothing for a span that makes no sense.
    L10n.language = .english
    check(ActivityReadings.duration(59.9) == "59 s" && ActivityReadings.duration(60) == "1 min"
            && ActivityReadings.duration(7_500) == "2h 05m" && ActivityReadings.duration(183_900) == "2d 03h 05m",
          "activity: seconds, minutes, hours and days")
    check(ActivityReadings.duration(-1) == nil && ActivityReadings.duration(.nan) == nil && ActivityReadings.duration(.infinity) == nil,
          "activity: no duration for a negative or non-finite span")
    let now = fixture.now
    check(ActivityReadings.ago(now.addingTimeInterval(-3), now: now) == L10n.justNow
            && ActivityReadings.ago(now.addingTimeInterval(2), now: now) == L10n.justNow
            && ActivityReadings.ago(now.addingTimeInterval(60), now: now) == nil,
          "activity: just now, with a little slack for the clock, and nothing for the future")
}

@MainActor
private func runActivityWordingChecks(_ check: (Bool, String) -> Void) {
    let labels: [() -> String] = [
        { L10n.activityMicrophone }, { L10n.activityCamera }, { L10n.activityAwakeFor }, { L10n.activityLastSleep },
        { L10n.activityLastWake }, { L10n.activityInputIdle }, { L10n.activityThermalPressure }, { L10n.activityProcesses },
        { L10n.activityUserProcesses }, { L10n.activityThreads }, { L10n.gpuAppsSection }, { L10n.purgeableKey }
    ]
    let states: [() -> String] = CaptureState.allCases.map { state in { L10n.captureState(state) } }
    let levels: [() -> String] = ThermalPressure.allCases.map { level in { L10n.thermalPressure(level) } }
    for entries in [labels, states, levels] {
        L10n.language = .english
        let english = entries.map { $0() }
        L10n.language = .simplifiedChinese
        let chinese = entries.map { $0() }
        check(english.allSatisfy { !$0.isEmpty && !containsCJK($0) } && chinese.allSatisfy { containsCJK($0) },
              "activity wording: English without CJK, every Chinese entry translated")
        check(Set(english).count == english.count && Set(chinese).count == chinese.count,
              "activity wording: no two entries read the same: \(english)")
    }
    L10n.language = .simplifiedChinese
    check(L10n.durationSeconds(5) == "5 秒" && L10n.timeAgoText("3 分钟") == "3 分钟前" && L10n.justNow == "刚刚",
          "activity wording zh: seconds, time ago, just now")
}

@MainActor
private func runGPUAppReadingChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    let editor = GPUAppUsage(id: "app:Editor", name: "Editor", processCount: 2, gpuPercent: 12.5)
    let trace = GPUAppUsage(id: "exe:render", name: "render", processCount: 1, gpuPercent: 0.01)
    let measured = GPUAppSnapshot(timestamp: Date(), isSupported: true, apps: [editor, trace], appCount: 2,
                                  otherUserProcessCount: 4, intervalSeconds: 2, limitations: [])
    let rows = GPUAppReading.make(measured) ?? []
    check(rows.map { $0.id } == ["app:Editor", "exe:render"] && rows.map { $0.name } == ["Editor", "render"],
          "GPU apps: the core's order and the Memory tab's names")
    check(rows.map { $0.percent } == ["12.5%", "<0.1%"] && abs((rows.first?.fraction ?? 0) - 0.125) < 1e-9,
          "GPU apps: a share with one decimal, a trace as <0.1%, and the bar fraction")
    check(GPUAppReading.make(measured, limit: 1)?.count == 1, "GPU apps: the block's limit")
    let unsupported = GPUAppSnapshot(timestamp: Date(), isSupported: false, apps: [], appCount: 0, otherUserProcessCount: 0,
                                     intervalSeconds: nil, limitations: [])
    let baseline = GPUAppSnapshot(timestamp: Date(), isSupported: true, apps: [], appCount: 0, otherUserProcessCount: 4,
                                  intervalSeconds: nil, limitations: [])
    let idle = GPUAppSnapshot(timestamp: Date(), isSupported: true, apps: [], appCount: 0, otherUserProcessCount: 4,
                              intervalSeconds: 2, limitations: [])
    check(GPUAppReading.make(nil) == nil && GPUAppReading.make(unsupported) == nil && GPUAppReading.make(baseline) == nil,
          "GPU apps: nothing to show without a reader, without per-app time, or before the first window")
    check(GPUAppReading.make(idle) == [], "GPU apps: a measured window without GPU work is an empty list")

    // Purgeable space: Finder's available space less what is available now, in decimal GB.
    func volume(important: UInt64?) -> VolumeStats {
        VolumeStats(name: "Macintosh HD", fileSystem: "apfs", totalBytes: 994_610_155_520, freeBytes: 254_276_304_896,
                    availableBytes: 254_276_304_896, isRoot: true, isRemovable: false, importantUsageAvailableBytes: important)
    }
    check(ActivityReadings.purgeable(volume(important: 295_032_478_733)) == "40.8 GB",
          "purgeable: the important-usage space beyond the available space")
    check(ActivityReadings.purgeable(volume(important: nil)) == nil && ActivityReadings.purgeable(volume(important: 1_000)) == nil,
          "purgeable: absent when not read or when nothing is purgeable")
}
