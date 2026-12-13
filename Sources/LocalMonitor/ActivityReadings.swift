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
    /// The microphone, the camera: in use, or in use or playing (a headset).
    var microphoneInUse = false
    var cameraInUse = false
    /// How long the Mac has been awake since it last woke or started, in words: "25 min",
    /// "4 h 12 min", "2 d 3 h".
    var awakeFor: String?
    /// When the current awake period began, "07:21", if within the last 24 hours (a time of
    /// day further back would read as today's).
    var awakeSince: String?
    /// When the Mac last went to sleep and last woke, as time ago: "1h 25m ago", "just now".
    /// Nil when it has not slept since it started.
    var lastSleep: String?
    var lastWake: String?
    /// The last sleep in the last 24 hours: when it began ("23:41") and how long it lasted
    /// ("7 h 40 min"; nil under a minute).
    var sleptAt: String?
    var sleptFor: String?
    /// Time since the last keyboard, mouse or trackpad input: "12 s", "5 min", "2h 05m"; the
    /// same as a tile reading (digits and units apart).
    var inputIdle: String?
    var inputIdleParts: [DSReadingPart]?
    /// "Nominal", "Moderate", "Heavy", "Critical" or "Overheated", and its step on a ladder of
    /// five (1 nominal … 5 overheated).
    var thermalPressure: String?
    var thermalPressureLevel: Int?
    /// Grouped counts: "617", "3,247".
    var processes: String?
    var userProcesses: String?
    var threads: String?

    /// `now` is when the durations end: the time the block is drawn.
    static func make(system: SystemActivity?, capture: CaptureActivity?, now: Date) -> ActivityReadings {
        var readings = ActivityReadings()
        readings.microphone = capture?.microphone.map(L10n.captureState)
        readings.camera = capture?.camera.map(L10n.captureState)
        readings.microphoneInUse = capture?.microphone == .inUse
        readings.cameraInUse = capture?.camera == .inUse
        readings.isCapturing = readings.microphoneInUse || readings.cameraInUse
        guard let system else { return readings }
        readings.awakeFor = system.awakeSince.flatMap { words(now.timeIntervalSince($0)) }
        readings.awakeSince = system.awakeSince.flatMap { withinDay($0, now: now) }
        readings.lastSleep = system.lastSleep.flatMap { ago($0, now: now) }
        readings.lastWake = system.lastWake.flatMap { ago($0, now: now) }
        if let sleep = system.lastSleep, let wake = system.lastWake, wake >= sleep {
            readings.sleptAt = withinDay(sleep, now: now)
            readings.sleptFor = readings.sleptAt == nil ? nil : MonitorFormat.duration(minutes: Int(wake.timeIntervalSince(sleep) / 60))
        }
        readings.inputIdle = system.inputIdleSeconds.flatMap(duration)
        readings.inputIdleParts = system.inputIdleSeconds.flatMap(durationParts)
        readings.thermalPressure = system.thermalPressure.map(L10n.thermalPressure)
        readings.thermalPressureLevel = system.thermalPressure.flatMap { ThermalPressure.allCases.firstIndex(of: $0) }.map { $0 + 1 }
        readings.processes = system.processCount.map { MonitorFormat.grouped($0) }
        readings.userProcesses = system.userProcessCount.map { MonitorFormat.grouped($0) }
        readings.threads = system.threadCount.map { MonitorFormat.grouped($0) }
        return readings
    }

    /// "12 s" under a minute, "25 min" under an hour, then the Uptime tile's "4h 12m" or
    /// "2d 03h 05m". Nil for a negative or non-finite span.
    static func duration(_ seconds: TimeInterval) -> String? {
        durationParts(seconds).map { $0.map { $0.text }.joined() }
    }

    /// `duration` as a tile reading: the digits and the units apart.
    static func durationParts(_ seconds: TimeInterval) -> [DSReadingPart]? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        if seconds < 60 { return parts(L10n.durationSeconds(Int(seconds))) }
        if seconds < 3_600 { return parts(L10n.windowMinutes(Int(seconds / 60))) }
        return MonitorFormat.uptimeParts(seconds)
    }

    /// "12 s" as a number and its unit.
    private static func parts(_ text: String) -> [DSReadingPart] {
        guard let space = text.firstIndex(of: " ") else { return [DSReadingPart(text: text)] }
        return [DSReadingPart(text: String(text[..<space])), DSReadingPart(text: String(text[space...]), isUnit: true)]
    }

    /// A span in the words of a meta line: "12 s", "25 min", "13 h 24 min", from a day on
    /// "2 d 3 h". Nil for a negative or non-finite span.
    static func words(_ seconds: TimeInterval) -> String? {
        guard seconds.isFinite, seconds >= 0, seconds < 1e9 else { return nil }
        if seconds < 60 { return L10n.durationSeconds(Int(seconds)) }
        let minutes = Int(seconds / 60)
        guard minutes >= 1_440 else { return MonitorFormat.duration(minutes: minutes) }
        let hours = minutes / 60 % 24
        return L10n.durationDays(minutes / 1_440) + (hours > 0 ? " " + L10n.windowHours(hours) : "")
    }

    /// The time of day of `date` ("07:21") when it is less than a day before `now`.
    static func withinDay(_ date: Date, now: Date) -> String? {
        let age = now.timeIntervalSince(date)
        return age > -5 && age < 86_400 ? MonitorFormat.shortClock(date) : nil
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
