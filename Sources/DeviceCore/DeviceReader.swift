import Foundation

/// One-shot reader for USB-connected, already-trusted iPhone/iPad devices: every call subscribes,
/// waits for the attach notifications, reads and unsubscribes. This is the path for the CLI and
/// for a single probe. An app that keeps a devices view open uses `DeviceMonitor`, which holds
/// one subscription and reads without the scan wait.
/// No polling, pairing, or main-thread native calls; no persistent identifiers are read.
/// A process-wide gate, shared with `DeviceMonitor`, prevents hung private APIs from
/// accumulating background work and keeps the two paths from reading at the same time.
public final class DeviceReader: @unchecked Sendable {
    private let gate: DeviceReadGate
    private let operation: (TimeInterval, DeviceReadProgress) -> DeviceSnapshot

    public init() {
        gate = DeviceReadGate.native
        operation = { timeout, progress in MobileDeviceBackend.read(timeout: timeout, progress: progress) }
    }

    // Internal injection keeps timeout and unavailable-path tests independent of actual hardware.
    init(gate: DeviceReadGate, operation: @escaping (TimeInterval, DeviceReadProgress) -> DeviceSnapshot) {
        self.gate = gate
        self.operation = operation
    }

    /// Returns within the requested deadline, clamped to 0.05...15 seconds.
    /// A timed-out native call cannot be forcibly cancelled. Further reads return timedOut
    /// (issue `readInProgress`) until it exits. After a failed notification unsubscribe the gate
    /// is quarantined and every later read returns unavailable (issue `notificationCleanupFailed`).
    public func read(timeout: TimeInterval = 5) async -> DeviceSnapshot {
        await GatedDeviceRead.run(gate: gate, timeout: timeout, operation: operation)
    }
}

/// The one way a native read is started, for `DeviceReader` and `DeviceMonitor` alike: take the
/// gate or say why not, run the operation on a utility queue, and answer the caller at the
/// deadline even when the native call has not returned.
enum GatedDeviceRead {
    static func clamp(_ timeout: TimeInterval) -> TimeInterval {
        timeout.isFinite ? min(15, max(0.05, timeout)) : 5
    }

    /// - Parameters:
    ///   - refused: maps the snapshot for a busy or quarantined gate; called synchronously.
    ///   - timedOut: maps the deadline snapshot; called only when the deadline wins.
    ///   - operation: the native work; receives the clamped timeout.
    ///   - finished: called once when the operation is over (or was skipped because the
    ///     deadline had already passed), with whether its result reached the caller.
    static func run(gate: DeviceReadGate, timeout: TimeInterval,
                    refused: (DeviceSnapshot) -> DeviceSnapshot = { $0 },
                    timedOut: @escaping (DeviceSnapshot) -> DeviceSnapshot = { $0 },
                    operation: @escaping (TimeInterval, DeviceReadProgress) -> DeviceSnapshot,
                    finished: @escaping (Bool) -> Void = { _ in }) async -> DeviceSnapshot {
        let duration = clamp(timeout)
        let progress: DeviceReadProgress
        switch gate.attempt() {
        case .acquired(let acquired):
            progress = acquired
        case .busy:
            return refused(DeviceSnapshot(status: .timedOut, frameworkLoaded: gate.frameworkLoaded,
                                          message: DeviceMessage.readInProgress, issue: .readInProgress))
        case .quarantined:
            // The gate is held forever after a failed unsubscribe; waiting will never help.
            return refused(DeviceSnapshot(status: .unavailable, frameworkLoaded: gate.frameworkLoaded,
                                          message: DeviceMessage.notificationCleanupFailed,
                                          issue: .notificationCleanupFailed))
        }
        return await withCheckedContinuation { continuation in
            let completion = DeviceReadCompletion(continuation)
            // Withdrawn as soon as the operation answers, so a finished read leaves no timer behind.
            completion.attach(DeviceReadTimeout(after: duration) {
                progress.cancel()
                completion.finish {
                    timedOut(DeviceSnapshot(status: .timedOut, frameworkLoaded: progress.frameworkLoaded,
                                            message: DeviceMessage.timedOut))
                }
            })
            DispatchQueue.global(qos: .utility).async {
                defer { gate.release(progress) }
                guard !progress.isCancelled else {
                    finished(false)
                    return
                }
                let result = operation(duration, progress)
                finished(completion.finish { result })
            }
        }
    }
}

/// A one-shot deadline that can be withdrawn. `DispatchQueue.asyncAfter` cannot: its timer
/// still fires and wakes the process even when the work it guarded finished long ago, which is
/// one wake-up per completed read. A cancelled dispatch timer source is disarmed for good.
/// The handler runs at most once, on a utility queue, and does not start once `cancel()` has
/// returned.
final class DeviceReadTimeout: @unchecked Sendable {
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?

    init(after delay: TimeInterval, queue: DispatchQueue = .global(qos: .utility),
         handler: @escaping () -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + max(0, delay), repeating: .never, leeway: .milliseconds(10))
        timer.setEventHandler { [weak self] in
            // Whoever takes the timer owns the outcome: the handler here, or cancel().
            guard let self, let fired = self.take() else { return }
            fired.cancel()
            handler()
        }
        self.timer = timer
        timer.resume()
    }

    /// True until the deadline has fired or been cancelled.
    var isPending: Bool { lock.lock(); defer { lock.unlock() }; return timer != nil }

    /// Withdraws the deadline. Safe to call more than once and after it has fired.
    func cancel() { take()?.cancel() }

    private func take() -> DispatchSourceTimer? {
        lock.lock(); defer { lock.unlock() }
        let current = timer
        timer = nil
        return current
    }

    deinit { timer?.cancel() }
}

final class DeviceReadProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var loaded = false
    private var cancelled = false
    private var unsafeToRepeat = false
    var isUnsafeToRepeat: Bool { lock.lock(); defer { lock.unlock() }; return unsafeToRepeat }
    func quarantine() { lock.lock(); unsafeToRepeat = true; cancelled = true; lock.unlock() }
    var frameworkLoaded: Bool { lock.lock(); defer { lock.unlock() }; return loaded }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func markLoaded() { lock.lock(); loaded = true; lock.unlock() }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
}

enum DeviceReadGateAttempt {
    case acquired(DeviceReadProgress)
    case busy
    case quarantined
}

final class DeviceReadGate: @unchecked Sendable {
    /// The process-wide gate for the real framework. `DeviceReader()` and `DeviceMonitor()` both
    /// use it, so a one-shot read and a monitor read can never run native calls concurrently,
    /// and a quarantine caused by either stops both.
    static let native = DeviceReadGate()

    private let lock = NSLock()
    private var active: DeviceReadProgress?
    private var lastLoaded = false
    private var quarantined = false
    var frameworkLoaded: Bool {
        lock.lock(); defer { lock.unlock() }
        return active?.frameworkLoaded ?? lastLoaded
    }
    /// True after a failed notification unsubscribe, from a read or from the monitor's
    /// notification thread. Permanent for the life of the process.
    var isQuarantined: Bool {
        lock.lock(); defer { lock.unlock() }
        return quarantined || active?.isUnsafeToRepeat == true
    }
    /// Quarantines the gate from outside a read: the monitor's notification thread calls this
    /// when its unsubscribe fails. A read that is running is asked to stop; it cannot be forced.
    func quarantine() {
        lock.lock(); defer { lock.unlock() }
        quarantined = true
        active?.cancel()
    }
    /// Atomically takes the gate, or reports why it is held: a read still running (`busy`), or
    /// a failed unsubscribe that quarantined the gate (`quarantined`, permanent).
    /// Lock order is always gate lock, then progress lock; progress never takes the gate lock.
    func attempt() -> DeviceReadGateAttempt {
        lock.lock(); defer { lock.unlock() }
        if quarantined { return .quarantined }
        if let active {
            return active.isUnsafeToRepeat ? .quarantined : .busy
        }
        let progress = DeviceReadProgress()
        active = progress
        return .acquired(progress)
    }
    func acquire() -> DeviceReadProgress? {
        if case .acquired(let progress) = attempt() { return progress }
        return nil
    }
    func release(_ progress: DeviceReadProgress) {
        lock.lock(); defer { lock.unlock() }
        if active === progress {
            lastLoaded = progress.frameworkLoaded
            if !progress.isUnsafeToRepeat { active = nil }
        }
    }
}

/// Resumes the caller exactly once, with the operation's result or the deadline's, whichever
/// comes first, and withdraws the deadline timer either way.
private final class DeviceReadCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<DeviceSnapshot, Never>?
    private var timeout: DeviceReadTimeout?
    init(_ continuation: CheckedContinuation<DeviceSnapshot, Never>) { self.continuation = continuation }

    func attach(_ timeout: DeviceReadTimeout) {
        lock.lock()
        let alreadyFinished = continuation == nil
        if !alreadyFinished { self.timeout = timeout }
        lock.unlock()
        if alreadyFinished { timeout.cancel() }
    }

    /// Returns true when this call answered the caller. `result` is evaluated only then.
    @discardableResult
    func finish(_ result: () -> DeviceSnapshot) -> Bool {
        lock.lock()
        let pending = continuation
        continuation = nil
        let timer = timeout
        timeout = nil
        lock.unlock()
        timer?.cancel()
        guard let pending else { return false }
        pending.resume(returning: result())
        return true
    }
}

/// Fixed English snapshot messages shared by the reader and the native backend.
/// They never contain device data or raw framework errors.
enum DeviceMessage {
    static let frameworkUnavailable = "The MobileDevice framework or a required function is not available on this Mac."
    static let subscriptionFailed = "Could not subscribe to local device connection notifications."
    static let notificationCleanupFailed = "Could not stop device notifications. Restart the app before reading devices again."
    static let readInProgress = "A previous device read has not finished yet. Try again shortly; if it keeps timing out, restart the app."
    static let timedOut = "Device read timed out. Check the connection, unlock the device and try again."
    static let timedOutDuringRead = "Device read timed out. Check the connection and try again."
    static let communicationTimedOut = "Device communication timed out. Check the connection and try again."
    static let noDevice = "No locally connected iPhone or iPad found. Connect it with a USB cable, unlock it, trust this Mac, then refresh manually."
    static let noUSBDevice = "No USB-connected iPhone or iPad found. Devices visible only over Wi-Fi are not read."
    static let noReadableDevice = "No readable iPhone or iPad found."
    static let available = "Read from locally trusted devices. Only read-only metrics the device reports are shown."
    static let partiallyAvailable = "Some devices were read; others could not be read. Check that they are unlocked, trusted and connected."
    static let requiresUnlockAndTrust = "The device must be unlocked and trust this Mac. Complete trust manually in Finder and on the device, then refresh. This app never pairs automatically."
    static let deviceUnreadable = "A device was found but cannot be read right now. Check the connection and any device restrictions, then try again."
    static let monitorNotRunning = "Device monitoring is not running. Start it before reading devices."
    static let staleShown = "A device could not be read just now. Its last successful reading is shown and marked as stale."
}
