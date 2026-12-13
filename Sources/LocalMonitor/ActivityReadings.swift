import Foundation
import SystemCore
import DeviceCore

// The activity readings as display text in the app's language, for the blocks that show them:
// `SystemActivity` (SystemActivityReader: sleep and wake, input idle, thermal pressure, process
// and thread counts), `CaptureActivity` (CaptureActivityReader: microphone and camera in use)
// and `GPUAppSnapshot` (GPUAppReader: GPU time per app). Pure: nothing here reads anything;
// when and how often to read belongs to the block that shows the values. Row labels are the
// `L10n.activity…` strings and `L10n.gpuAppsSection`.
//
// A value is nil when its reading is absent, so a block leaves that row out: nothing that was
// not measured is ever shown as "0" or "—".

/// The activity values as text.
struct ActivityReadings: Equatable {
    /// "In use", "Not in use", or "In use or playing" when only a headset runs (it may be playing).
    var microphone: String?
    var camera: String?
    /// The microphone or the camera is in use (not a headset that may only be playing): a block
    /// may draw itself as active.
    var isCapturing = false
    /// How long the Mac has been awake since it last woke or started: "25 min", "4h 12m".
    var awakeFor: String?
    /// When the Mac last went to sleep and last woke, as time ago: "1h 25m ago", "just now".
    /// Nil when it has not slept since it started.
    var lastSleep: String?
    var lastWake: String?
    /// Time since the last keyboard, mouse or trackpad input: "12 s", "5 min", "2h 05m".
    var inputIdle: String?
    /// "Nominal", "Moderate", "Heavy", "Critical" or "Overheated".
    var thermalPressure: String?
    /// Grouped counts: "617", "3,247".
    var processes: String?
    var userProcesses: String?
    var threads: String?

    /// `now` is when the durations end: the time the block is drawn.
    static func make(system: SystemActivity?, capture: CaptureActivity?, now: Date) -> ActivityReadings {
        var readings = ActivityReadings()
        readings.microphone = capture?.microphone.map(L10n.captureState)
        readings.camera = capture?.camera.map(L10n.captureState)
        readings.isCapturing = capture?.microphone == .inUse || capture?.camera == .inUse
        guard let system else { return readings }
        readings.awakeFor = system.awakeSince.flatMap { duration(now.timeIntervalSince($0)) }
        readings.lastSleep = system.lastSleep.flatMap { ago($0, now: now) }
        readings.lastWake = system.lastWake.flatMap { ago($0, now: now) }
        readings.inputIdle = system.inputIdleSeconds.flatMap(duration)
        readings.thermalPressure = system.thermalPressure.map(L10n.thermalPressure)
        readings.processes = system.processCount.map { MonitorFormat.grouped($0) }
        readings.userProcesses = system.userProcessCount.map { MonitorFormat.grouped($0) }
        readings.threads = system.threadCount.map { MonitorFormat.grouped($0) }
        return readings
    }

    /// "12 s" under a minute, "25 min" under an hour, then the Uptime tile's "4h 12m" or
    /// "2d 03h 05m". Nil for a negative or non-finite span.
    static func duration(_ seconds: TimeInterval) -> String? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        if seconds < 60 { return L10n.durationSeconds(Int(seconds)) }
        if seconds < 3_600 { return L10n.windowMinutes(Int(seconds / 60)) }
        return MonitorFormat.uptimeParts(seconds).map { $0.map { $0.text }.joined() }
    }

    /// A volume's purgeable space in Finder's decimal gigabytes ("40.8 GB"): what macOS can free
    /// for important work beyond the space available now. Nil unless the volume was read with
    /// `SystemReader(volumeUsageCapacity: true)` and something is purgeable. Its label is
    /// `L10n.purgeableKey`.
    static func purgeable(_ volume: VolumeStats) -> String? {
        guard let important = volume.importantUsageAvailableBytes, important > volume.availableBytes else { return nil }
        return MonitorFormat.diskGigabytes(important - volume.availableBytes) + " GB"
    }

    /// "25 min ago"; "just now" under ten seconds. Nil for a time in the future (a clock that
    /// was set back) beyond a few seconds of slack.
    static func ago(_ date: Date, now: Date) -> String? {
        let seconds = now.timeIntervalSince(date)
        guard seconds > -5 else { return nil }
        if seconds < 10 { return L10n.justNow }
        return duration(seconds).map(L10n.timeAgoText)
    }
}

/// One row of the GPU-by-app list.
struct GPUAppReading: Equatable, Identifiable {
    /// The app's group id, the same as its row in the Memory tab.
    let id: String
    /// The name the Memory tab shows for the app.
    let name: String
    /// Its GPU time over the last window: "12.3%", or "<0.1%" for a trace.
    let percent: String
    /// The same share as 0...1 of the GPU's time, for a bar.
    let fraction: Double

    /// The `limit` busiest apps, busiest first. Nil when there is nothing to show yet: the GPU
    /// publishes no time per app (Intel), or this is the first read (no window). Empty when
    /// the window was measured and none of the user's apps used the GPU.
    static func make(_ snapshot: GPUAppSnapshot?, limit: Int = 5) -> [GPUAppReading]? {
        guard let snapshot, snapshot.isSupported, snapshot.intervalSeconds != nil else { return nil }
        return snapshot.apps.prefix(max(0, limit)).compactMap { app -> GPUAppReading? in
            guard app.gpuPercent.isFinite, app.gpuPercent > 0 else { return nil }
            let text: String? = app.gpuPercent < 0.05 ? "<0.1%" : MonitorFormat.percentOneDecimal(app.gpuPercent)
            guard let text else { return nil }
            return GPUAppReading(id: app.id, name: MemoryPageModel.displayName(app.name, isApp: MemoryPageModel.isApp(app.id)),
                                 percent: text, fraction: min(app.gpuPercent / 100, 1))
        }
    }
}
