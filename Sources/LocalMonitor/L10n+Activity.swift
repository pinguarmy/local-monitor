import Foundation
import SystemCore
import DeviceCore

// Strings of the activity readings (`ActivityReadings`, `GPUAppReading`): row labels for the
// blocks that show them, and the words of their values. Same contract as the rest of `L10n`:
// both languages or it does not compile.
extension L10n {
    // MARK: Row labels

    static var activityMicrophone: String { tr(en: "Microphone", zh: "麦克风") }
    static var activityCamera: String { tr(en: "Camera", zh: "摄像头") }
    static var activityAwakeFor: String { tr(en: "Awake for", zh: "已唤醒") }
    static var activityLastSleep: String { tr(en: "Last sleep", zh: "上次睡眠") }
    static var activityLastWake: String { tr(en: "Last wake", zh: "上次唤醒") }
    /// Time since the last keyboard, mouse or trackpad input.
    static var activityInputIdle: String { tr(en: "Idle", zh: "闲置") }
    static var activityThermalPressure: String { tr(en: "Thermal pressure", zh: "热压力") }
    static var activityProcesses: String { tr(en: "Processes", zh: "进程") }
    static var activityUserProcesses: String { tr(en: "Your processes", zh: "你的进程") }
    static var activityThreads: String { tr(en: "Threads", zh: "线程") }
    static var gpuAppsSection: String { tr(en: "GPU by app", zh: "各应用 GPU") }
    /// Next to a volume's purgeable space, as Finder words it.
    static var purgeableKey: String { tr(en: "purgeable", zh: "可清除") }

    // MARK: Values

    static func captureState(_ state: CaptureState) -> String {
        switch state {
        case .notInUse: return tr(en: "Not in use", zh: "未使用")
        case .inUse: return tr(en: "In use", zh: "使用中")
        case .inUseOrPlaying: return tr(en: "In use or playing", zh: "使用中或在播放")
        }
    }

    /// The pressure levels, worded like the Thermal tile's states where they mean the same.
    static func thermalPressure(_ level: ThermalPressure) -> String {
        switch level {
        case .nominal: return tr(en: "Nominal", zh: "正常")
        case .moderate: return tr(en: "Moderate", zh: "偏高")
        case .heavy: return tr(en: "Heavy", zh: "严重")
        case .trapping: return tr(en: "Critical", zh: "危急")
        case .sleeping: return tr(en: "Overheated", zh: "过热")
        }
    }

    /// "12 s": a duration under a minute.
    static func durationSeconds(_ seconds: Int) -> String { tr(en: "\(seconds) s", zh: "\(seconds) 秒") }
    /// "2 d": whole days of a duration in words ("2 d 3 h").
    static func durationDays(_ days: Int) -> String { tr(en: "\(days) d", zh: "\(days) 天") }
    /// "25 min ago".
    static func timeAgoText(_ duration: String) -> String { tr(en: "\(duration) ago", zh: "\(duration)前") }
    static var justNow: String { tr(en: "just now", zh: "刚刚") }

    // MARK: Sleep and wake

    /// After the awake time: "since 07:21".
    static func sinceTime(_ time: String) -> String { tr(en: "since \(time)", zh: "\(time) 起") }
    /// Before the last sleep's time and length: "last sleep 23:41 · 7 h 40 min".
    static var lastSleepKey: String { tr(en: "last sleep", zh: "上次睡眠") }
    static var noSleepSinceStartup: String { tr(en: "no sleep since startup", zh: "开机后未睡眠") }
    /// The tooltip of the 24-hour band of the sleep and wake block.
    static var awakeBandHelp: String {
        tr(en: "Lit where the Mac was awake with its screen on, as recorded in the background",
           zh: "亮起处表示 Mac 唤醒且屏幕亮着（来自后台记录）")
    }
    /// The key under the band: a lit cell, an empty one.
    static var awakeBandAwake: String { tr(en: "awake", zh: "唤醒") }
    static var awakeBandAsleep: String { tr(en: "asleep or screen off", zh: "睡眠或屏幕关闭") }
    /// In place of the band while Record in Background is off.
    static var awakeBandNeedsRecording: String {
        tr(en: "Record in Background shows the last 24 hours here.", zh: "开启“后台记录”后，这里显示最近 24 小时。")
    }
    /// The Uptime tile's tooltip: since when the Mac is awake, and that a click copies.
    static func awakeSinceHelp(_ time: String) -> String {
        tr(en: "Awake since \(time) · click to copy", zh: "自 \(time) 起唤醒 · 点按拷贝")
    }
    static func awakeForHelp(_ duration: String) -> String {
        tr(en: "Awake for \(duration) · click to copy", zh: "已唤醒 \(duration) · 点按拷贝")
    }

    // MARK: Other readings

    /// The GPU-by-app header when no app of the user's used the GPU in the window.
    static var gpuAppsNone: String { tr(en: "none", zh: "无") }
    /// An audio device some app runs: an input records (or, on a headset, may only play).
    static var audioInUse: String { tr(en: "in use", zh: "使用中") }
    static var audioPlaying: String { tr(en: "playing", zh: "播放中") }

    /// The Memory tab's count note: "607 processes · 3,210 threads · 286 processes of other
    /// accounts cannot be read." Threads are left out until they are read; the last part only
    /// when some process could not be read.
    static func processCountNote(processes: Int, threads: String?, unreadable: Int) -> String {
        var parts = [tr(en: processes == 1 ? "1 process" : "\(MonitorFormat.grouped(processes)) processes",
                        zh: "\(MonitorFormat.grouped(processes)) 个进程")]
        if let threads { parts.append(tr(en: "\(threads) threads", zh: "\(threads) 个线程")) }
        if unreadable > 0 {
            let count = MonitorFormat.grouped(unreadable)
            parts.append(tr(en: unreadable == 1 ? "1 process of another account cannot be read"
                                : "\(count) processes of other accounts cannot be read",
                            zh: "其他账户的 \(count) 个进程无法读取"))
        }
        return parts.joined(separator: DSStrings.separator) + tr(en: ".", zh: "。")
    }
}
