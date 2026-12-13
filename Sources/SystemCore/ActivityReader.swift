import Foundation
import Darwin
import IOKit

// What the Mac is doing besides computing: when it last slept and woke, how long ago a key,
// the pointer or the trackpad was last used, the thermal pressure level, and how many
// processes and threads exist. `ActivityMetrics` decodes; `SystemActivityReader` makes the
// calls (three sysctls, one registry property, libnotify, a Mach and two libproc counts).
// No root, no permission prompt, nothing written.

/// The kernel's thermal pressure level, one step finer than `ThermalState`: at `trapping`
/// macOS slows the Mac down hard, at `sleeping` it is about to put it to sleep to cool it.
public enum ThermalPressure: String, Codable, Sendable, CaseIterable {
    case nominal, moderate, heavy, trapping, sleeping
}

/// One reading of `SystemActivityReader`. Every value is nil when it could not be read.
public struct SystemActivity: Codable, Sendable, Equatable {
    public let timestamp: Date
    /// When the Mac started (kern.boottime).
    public let bootTime: Date?
    /// The last sleep and the last wake since the start (kern.sleeptime, kern.waketime); nil
    /// when the Mac has not slept since it started. A maintenance wake counts as a wake.
    public let lastSleep: Date?
    public let lastWake: Date?
    /// Start of the current awake period: the last wake, or the start when the Mac has not
    /// slept since.
    public let awakeSince: Date?
    /// Seconds since the last keyboard, mouse or trackpad input (IOHIDSystem's "HIDIdleTime").
    /// Only this number is read: no event, key or position.
    public let inputIdleSeconds: Double?
    public let thermalPressure: ThermalPressure?
    /// Every process on the Mac, of every user.
    public let processCount: Int?
    /// The current user's processes.
    public let userProcessCount: Int?
    /// Every thread of every process, as the kernel counts them.
    public let threadCount: Int?

    public init(timestamp: Date = Date(), bootTime: Date? = nil, lastSleep: Date? = nil, lastWake: Date? = nil,
                awakeSince: Date? = nil, inputIdleSeconds: Double? = nil, thermalPressure: ThermalPressure? = nil,
                processCount: Int? = nil, userProcessCount: Int? = nil, threadCount: Int? = nil) {
        self.timestamp = timestamp
        self.bootTime = bootTime
        self.lastSleep = lastSleep
        self.lastWake = lastWake
        self.awakeSince = awakeSince
        self.inputIdleSeconds = inputIdleSeconds
        self.thermalPressure = thermalPressure
        self.processCount = processCount
        self.userProcessCount = userProcessCount
        self.threadCount = threadCount
    }
}

/// The checks between the kernel's values and a `SystemActivity`. Pure.
enum ActivityMetrics {
    /// Sleep and wake times (already checked dates) as the snapshot reports them. The kernel
    /// leaves both at zero until the first sleep; a time before the start is not of this run.
    static func sleepWake(boot: Date?, sleep: Date?, wake: Date?) -> (lastSleep: Date?, lastWake: Date?, awakeSince: Date?) {
        func sinceBoot(_ date: Date?) -> Date? {
            guard let date else { return nil }
            if let boot, date < boot { return nil }
            return date
        }
        let lastSleep = sinceBoot(sleep)
        let lastWake = sinceBoot(wake)
        switch (lastSleep, lastWake) {
        case (nil, nil): return (nil, nil, boot)
        case let (sleep?, wake?): return (sleep, wake, wake >= sleep ? wake : nil)
        case let (nil, wake?): return (nil, wake, wake)
        case let (sleep?, nil): return (sleep, nil, nil)
        }
    }

    /// "HIDIdleTime" is nanoseconds, as a number (8 raw bytes on some older systems). Nil for
    /// anything else and for more than ten years.
    static func idleSeconds(_ value: Any?) -> Double? {
        var nanoseconds = SystemMetrics.unsignedNumber(value)
        if nanoseconds == nil, let data = value as? Data, data.count == 8 {
            nanoseconds = data.withUnsafeBytes { UInt64(littleEndian: $0.loadUnaligned(as: UInt64.self)) }
        }
        guard let nanoseconds else { return nil }
        let seconds = Double(nanoseconds) / 1_000_000_000
        return seconds < 315_360_000 ? seconds : nil
    }

    /// The state of the "com.apple.system.thermalpressurelevel" notification: on macOS 0...4
    /// (OSThermalNotification.h). Nil for any other value.
    static func thermalPressure(_ state: UInt64) -> ThermalPressure? {
        switch state {
        case 0: return .nominal
        case 1: return .moderate
        case 2: return .heavy
        case 3: return .trapping
        case 4: return .sleeping
        default: return nil
        }
    }

    /// A count from the kernel; nil unless positive (a failed call answers 0 or -1).
    static func count(_ value: Int) -> Int? {
        value > 0 ? value : nil
    }
}

/// Reads `SystemActivity`: about 35 µs of CPU on an M2 with 600 processes (70 µs on an M5 Pro
/// with 900), most of it the two process listings; the first read also sets up the registry
/// handle, the notification token and the processor-set port (under 1 ms) and keeps them. Own
/// one instance on a serial queue; the class is not Sendable and must not be called concurrently.
public final class SystemActivityReader {
    private var hidSystem: io_service_t = IO_OBJECT_NULL
    private var thermalToken: Int32?
    private var processorSet: processor_set_name_t = 0
    private var pids = [pid_t](repeating: 0, count: 2048)
    private let uid = geteuid()

    public init() {}

    deinit {
        if hidSystem != IO_OBJECT_NULL { IOObjectRelease(hidSystem) }
        if let thermalToken { _ = NotifyLibrary.shared?.cancel(thermalToken) }
        if processorSet != 0 { mach_port_deallocate(mach_task_self_, processorSet) }
    }

    public func read() -> SystemActivity {
        let now = Date()
        let times = Self.sleepWake(now: now)
        let processes = processCounts()
        return SystemActivity(timestamp: now, bootTime: times.boot, lastSleep: times.lastSleep, lastWake: times.lastWake,
                              awakeSince: times.awakeSince, inputIdleSeconds: inputIdleSeconds(), thermalPressure: thermalPressure(),
                              processCount: processes.all, userProcessCount: processes.user, threadCount: threadCount())
    }

    /// `SystemActivity.awakeSince` alone: three sysctls, a few microseconds, on any thread. For a
    /// caller that shows nothing else of the reading.
    public static func awakeSince(now: Date = Date()) -> Date? {
        sleepWake(now: now).awakeSince
    }

    private static func sleepWake(now: Date) -> (boot: Date?, lastSleep: Date?, lastWake: Date?, awakeSince: Date?) {
        func date(_ name: String) -> Date? {
            Sysctl.timeValue(name).flatMap { HostFacts.bootDate(seconds: Int64($0.tv_sec), microseconds: Int64($0.tv_usec), now: now) }
        }
        let boot = date("kern.boottime")
        let times = ActivityMetrics.sleepWake(boot: boot, sleep: date("kern.sleeptime"), wake: date("kern.waketime"))
        return (boot, times.lastSleep, times.lastWake, times.awakeSince)
    }

    private func inputIdleSeconds() -> Double? {
        if hidSystem == IO_OBJECT_NULL {
            hidSystem = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        }
        guard hidSystem != IO_OBJECT_NULL else { return nil }
        return ActivityMetrics.idleSeconds(IORegistry.property(hidSystem, "HIDIdleTime"))
    }

    private func thermalPressure() -> ThermalPressure? {
        guard let library = NotifyLibrary.shared else { return nil }
        if thermalToken == nil {
            var token: Int32 = 0
            let status = "com.apple.system.thermalpressurelevel".withCString { library.registerCheck($0, &token) }
            guard status == 0 else { return nil }
            thermalToken = token
        }
        var state: UInt64 = 0
        guard let token = thermalToken, library.getState(token, &state) == 0 else { return nil }
        return ActivityMetrics.thermalPressure(state)
    }

    /// Every process, and the current user's, as `ProcessReader` counts them.
    private func processCounts() -> (all: Int?, user: Int?) {
        var all = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        while all >= pids.count, pids.count < 65_536 {
            pids = [pid_t](repeating: 0, count: pids.count * 2)
            all = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        }
        let userBytes = Int(proc_listpids(UInt32(PROC_UID_ONLY), uid, &pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        return (ActivityMetrics.count(all), ActivityMetrics.count(userBytes / MemoryLayout<pid_t>.size))
    }

    /// The default processor set's load statistics carry the kernel's thread count; its name
    /// port needs no privilege.
    private func threadCount() -> Int? {
        if processorSet == 0 {
            let host = mach_host_self()
            defer { mach_port_deallocate(mach_task_self_, host) }
            guard processor_set_default(host, &processorSet) == KERN_SUCCESS else { return nil }
        }
        var info = processor_set_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<processor_set_load_info>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { processor_set_statistics(processorSet, PROCESSOR_SET_LOAD_INFO, $0, &count) }
        }
        return status == KERN_SUCCESS ? ActivityMetrics.count(Int(info.thread_count)) : nil
    }
}

/// libnotify's three calls, resolved at run time: the SDKs before macOS 27 have no Swift module
/// for notify.h. Nil when one is missing, and then nothing is called.
struct NotifyLibrary {
    typealias RegisterCheck = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<Int32>) -> UInt32
    typealias GetState = @convention(c) (Int32, UnsafeMutablePointer<UInt64>) -> UInt32
    typealias Cancel = @convention(c) (Int32) -> UInt32

    static let shared = NotifyLibrary()

    let registerCheck: RegisterCheck
    let getState: GetState
    let cancel: Cancel

    init?() {
        // RTLD_DEFAULT ((void *)-2): every image already loaded; libnotify is part of libSystem.
        let everywhere = UnsafeMutableRawPointer(bitPattern: -2)
        guard let register = dlsym(everywhere, "notify_register_check"), let get = dlsym(everywhere, "notify_get_state"),
              let cancel = dlsym(everywhere, "notify_cancel") else { return nil }
        registerCheck = unsafeBitCast(register, to: RegisterCheck.self)
        getState = unsafeBitCast(get, to: GetState.self)
        self.cancel = unsafeBitCast(cancel, to: Cancel.self)
    }
}
