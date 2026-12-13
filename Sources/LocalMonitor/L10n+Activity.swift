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
    /// "25 min ago".
    static func timeAgoText(_ duration: String) -> String { tr(en: "\(duration) ago", zh: "\(duration)前") }
    static var justNow: String { tr(en: "just now", zh: "刚刚") }
}
