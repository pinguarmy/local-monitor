import Foundation

/// Event-driven reader for USB-connected, already-trusted iPhone/iPad devices.
///
/// While it is running the monitor holds ONE notification subscription on a dedicated thread,
/// so it always knows which devices are attached. A read then talks to those devices at once:
/// there is no subscribe / scan wait / unsubscribe per read as in `DeviceReader`. Only the
/// first read after a start waits (bounded, `DeviceScanPolicy`) for the framework to announce
/// the devices that were already attached.
///
/// Nothing is polled. The app decides when to read: when `onChange` says the set of attached
/// devices changed, when the user refreshes, and on its own slow timer for battery values.
/// While subscribed and idle the monitor costs no measurable CPU and no wake-ups (measured with
/// no device attached: over 10 s the process used the same CPU time subscribed as stopped, to
/// within 10 µs, with zero idle wake-ups).
///
/// Same rules as the one-shot path: read-only, never pairs, never writes, no UDID, serial
/// number, device name or pairing record is requested, Wi-Fi-only devices are skipped, nothing
/// is written to disk. What stays in memory per attached device is its model code, OS version
/// and device class (so that a refresh does not ask again) and its last good card (so that a
/// transient failure does not wipe it); both are dropped when the device detaches or the
/// monitor stops.
///
/// Threading: every method may be called from any thread and none blocks on native code.
/// `start` and `stop` return immediately; loading the framework, subscribing and unsubscribing
/// happen on the monitor's own thread. `onChange` is delivered on the main actor. Use one
/// monitor per process.
public final class DeviceMonitor: @unchecked Sendable {
    typealias ChangeDelivery = DeviceNotificationSession.ChangeDelivery

    private let backend: DeviceMonitorBackend
    private let gate: DeviceReadGate
    private let tuning: DeviceMonitorTuning
    private let lock = NSLock()
    private var session: DeviceNotificationSession?

    public init() {
        backend = MobileDeviceMonitorBackend.shared
        gate = DeviceReadGate.native
        tuning = .standard
    }

    // Internal injection: a fake backend, a private gate and short waits for tests.
    init(backend: DeviceMonitorBackend, gate: DeviceReadGate, tuning: DeviceMonitorTuning = .standard) {
        self.backend = backend
        self.gate = gate
        self.tuning = tuning
    }

    /// True from `start` until `stop`, unless the subscription could not be set up or had to be
    /// abandoned (then a read says why, and another `start` tries again).
    public var isRunning: Bool {
        lock.lock(); defer { lock.unlock() }
        return session?.isAlive ?? false
    }

    /// Starts watching for attached devices. Returns immediately; the framework is loaded and
    /// the subscription made on the monitor's thread.
    ///
    /// `onChange` is called on the main actor when a device was attached or detached. Bursts
    /// are coalesced into one call (a phone that shows up over USB and Wi-Fi is two events),
    /// and a change that a `read()` in flight will already report is not announced again, so
    /// opening the view costs one read, not two. It is never called after `stop()` has returned
    /// on the main thread. The usual handler calls `read()`.
    ///
    /// Calling `start` while the monitor is running does nothing and keeps the first handler.
    /// After a failed notification cleanup (issue `notificationCleanupFailed`) it does nothing
    /// until the app is restarted.
    public func start(onChange: @escaping @MainActor @Sendable () -> Void) {
        start(deliver: { stillWanted in
            Task { @MainActor in
                if stillWanted() { onChange() }
            }
        })
    }

    /// `deliver` is called on a utility queue for each coalesced change, with a check that
    /// answers whether the session still wants it (false once it was stopped).
    func start(deliver: @escaping ChangeDelivery) {
        lock.lock(); defer { lock.unlock() }
        if let current = session, current.isAlive { return }
        session = nil
        guard !gate.isQuarantined else { return }
        let fresh = DeviceNotificationSession(backend: backend, gate: gate, tuning: tuning, deliverChange: deliver)
        session = fresh
        fresh.start()
    }

    /// Stops watching. Returns immediately; the unsubscribe happens on the monitor's thread.
    /// The cache of product facts and last good cards is dropped. Safe to call when stopped,
    /// before the subscription has finished starting, and right before another `start`.
    public func stop() {
        lock.lock()
        let old = session
        session = nil
        lock.unlock()
        old?.requestStop()
    }

    /// Reads the attached USB devices now and returns within the deadline (clamped to
    /// 0.05...15 seconds). One native read runs at a time in the whole process; while one is
    /// still running, another read is answered at once (`timedOut`, issue `readInProgress`, or
    /// stale cards as below).
    ///
    /// With `staleFallback` (the default, meant for silent refreshes), a device that is still
    /// attached but cannot be read right now (locked, timed out) keeps its previous good card:
    /// the card comes back with `staleReason` set and `lastReadAt` unchanged, and the snapshot
    /// stays `available`. Stale cards expire after `DeviceStalePolicy.maximumAge`. Pass false
    /// for a refresh the user asked for when the truthful error should replace the card; that
    /// also forgets the previous reading of every device that failed. A detached device is
    /// always removed, never shown stale.
    ///
    /// When the monitor is not running the result is `unavailable` with no issue.
    public func read(timeout: TimeInterval = 5, staleFallback: Bool = true) async -> DeviceSnapshot {
        guard let current = currentSession() else {
            if gate.isQuarantined {
                return DeviceSnapshot(status: .unavailable, frameworkLoaded: gate.frameworkLoaded,
                                      message: DeviceMessage.notificationCleanupFailed,
                                      issue: .notificationCleanupFailed)
            }
            return DeviceSnapshot(status: .unavailable, frameworkLoaded: gate.frameworkLoaded,
                                  message: DeviceMessage.monitorNotRunning)
        }
        return await current.read(timeout: timeout, staleFallback: staleFallback)
    }

    private func currentSession() -> DeviceNotificationSession? {
        lock.lock(); defer { lock.unlock() }
        return session
    }

    deinit { session?.requestStop() }
}

/// The monitor's waits. Tests shorten them; the app uses `standard`.
struct DeviceMonitorTuning {
    /// How long the first read after a start may wait for the initial attach notifications,
    /// counted from the moment the subscription was made. Same cap as the one-shot scan.
    var maximumScan: TimeInterval = 1.5
    /// See `DeviceScanPolicy.quietPeriod`.
    var quietPeriod: TimeInterval = DeviceScanPolicy.quietPeriod
    /// Attach and detach events closer together than this become one `onChange`.
    var changeCoalescing: TimeInterval = 0.25
    /// See `DeviceStalePolicy.maximumAge`.
    var staleMaximumAge: TimeInterval = DeviceStalePolicy.maximumAge

    static let standard = DeviceMonitorTuning()
}

/// When a previous good card may stand in for a read that just failed. Pure.
enum DeviceStalePolicy {
    /// A stale card older than this is dropped and the failure is reported instead: a reading
    /// from ten minutes ago says little about a battery, however clearly it is labelled.
    static let maximumAge: TimeInterval = 600

    /// The previous card marked as stale, or nil when there is none, when it has no read time,
    /// when it is too old (or the clock moved backwards, so its age is unknown), or when
    /// `reason` is not a failed read.
    static func staleCard(previous: ConnectedDeviceSnapshot?, reason: DeviceReadStatus, now: Date,
                          maximumAge: TimeInterval = DeviceStalePolicy.maximumAge) -> ConnectedDeviceSnapshot? {
        guard let previous, let readAt = previous.lastReadAt else { return nil }
        guard reason == .timedOut || reason == .requiresUnlockAndTrust || reason == .unavailable else { return nil }
        let age = now.timeIntervalSince(readAt)
        guard age >= 0, age <= maximumAge else { return nil }
        return previous.markedStale(reason: reason)
    }
}

/// Decides when `onChange` is due. Pure bookkeeping, driven under the session's lock.
///
/// Two rules. Events are coalesced: the first one arms a timer and the ones that follow before
/// it fires ride along. And a change is not announced when a read will report it anyway: while
/// a read is in flight nothing is announced, and when the read ends, only events that happened
/// after it copied the set of devices (or all of them, if its result never reached the caller)
/// still need an announcement.
struct DeviceChangeLedger {
    /// Attach and detach events so far.
    private(set) var eventCount: UInt64 = 0
    /// Events the app already knows about, through `onChange` or through a delivered read.
    private(set) var announcedEvents: UInt64 = 0
    private(set) var timerArmed = false
    private(set) var readsInFlight = 0

    /// An attach or detach changed the set. True when the caller must arm the coalescing timer.
    mutating func recordEvent() -> Bool {
        eventCount += 1
        guard !timerArmed, readsInFlight == 0 else { return false }
        timerArmed = true
        return true
    }

    /// The coalescing timer fired. True when `onChange` must be delivered now.
    mutating func timerFired() -> Bool {
        timerArmed = false
        guard eventCount > announcedEvents, readsInFlight == 0 else { return false }
        announcedEvents = eventCount
        return true
    }

    mutating func readBegan() { readsInFlight += 1 }

    /// A read is over. `observedEvents` is the event count at the moment it copied the set of
    /// devices, or nil when it never did or its result did not reach the caller (deadline,
    /// busy gate). True when the caller must arm the coalescing timer for what is left.
    mutating func readEnded(observedEvents: UInt64?) -> Bool {
        readsInFlight = max(0, readsInFlight - 1)
        if let observedEvents { announcedEvents = max(announcedEvents, observedEvents) }
        guard readsInFlight == 0, eventCount > announcedEvents, !timerArmed else { return false }
        timerArmed = true
        return true
    }
}
