import Foundation

/// Event-driven reader for already-trusted iPhone/iPad devices, connected by USB or visible over Wi-Fi.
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
/// number, ECID or pairing record is requested (the device's name is, and is shown), USB
/// devices are read before Wi-Fi ones, nothing is written to disk. What stays in memory per
/// attached device is its model code, OS version, device class and name (so that a refresh
/// does not ask again) and its last good card (so that a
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
    /// It is also called once after a `read()` was answered "another read is still running"
    /// (issue `readInProgress`, or stale cards in its place), as soon as that other read is
    /// over: the refused caller is owed a retry, whatever became of the other read's result.
    /// A read that began after the refusal and answered its caller settles the debt instead.
    /// A read that hangs in native code is never over, so this cannot become a loop.
    ///
    /// The monitor paces the calls, because the usual handler opens a session on every
    /// attached device: the first call of a run comes after the coalescing delay, the next no
    /// sooner than 2 s after it, the one after that no sooner than 5 s, and from then on no
    /// sooner than 10 s, until 30 s have passed without a call (`DeviceChangePacing`). A cable
    /// that keeps connecting and disconnecting therefore costs a read every 10 s, not one per
    /// second. Nothing is lost: the last change of a burst is always announced.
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
    ///
    /// A read in flight is cancelled: it answers "not running", and it does not connect to
    /// the devices it had not reached yet. A native call that is already running cannot be
    /// interrupted, so the read keeps the process-wide gate until that call returns; a `read()`
    /// on a new session before then is answered `readInProgress` and followed by `onChange`.
    public func stop() {
        lock.lock()
        let old = session
        session = nil
        lock.unlock()
        old?.requestStop()
    }

    /// Reads the attached devices now (USB first, then Wi-Fi) and returns within the deadline (clamped to
    /// 0.05...15 seconds). One native read runs at a time in the whole process; while one is
    /// still running, another read is answered at once (`timedOut`, issue `readInProgress`, or
    /// stale cards as below) and followed by `onChange` when the running read is over.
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
    /// See `DeviceChangePacing.floors`. Empty: no pacing beyond the coalescing delay.
    var changeFloors: [TimeInterval] = DeviceChangePacing.standardFloors
    /// See `DeviceChangePacing.quietReset`.
    var changeQuietReset: TimeInterval = DeviceChangePacing.standardQuietReset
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
/// Three rules. Events are coalesced: the first one arms a timer and the ones that follow
/// before it fires ride along. A change is not announced when a read will report it anyway:
/// while a read is in flight nothing is announced, and when the read ends, only events that
/// happened after it copied the set of devices (or all of them, if its result never reached
/// the caller) still need an announcement. And a read that was refused because another read
/// held the gate is owed one announcement when the gate has been released, unless a read that
/// began after the refusal answers its caller first.
///
/// The third rule exists because "the result reached the continuation" is not "the app knows":
/// an app that cancels the task of a read in flight and reads again shows the refusal of the
/// second read and drops the result of the first.
struct DeviceChangeLedger {
    /// Attach and detach events so far.
    private(set) var eventCount: UInt64 = 0
    /// Events the app already knows about, through `onChange` or through a delivered read.
    private(set) var announcedEvents: UInt64 = 0
    private(set) var timerArmed = false
    private(set) var readsInFlight = 0
    /// Reads begun so far; the ordinal of the latest one.
    private(set) var readsBegun: UInt64 = 0
    /// Non-nil when a retry is owed: the highest ordinal that can have been the refused read.
    /// The gate reports its release without saying which read it had refused, and the refused
    /// read may not even have been settled here yet, so every read begun so far is assumed to
    /// be the one. Only a later read can pay the debt.
    private(set) var retryOwedThrough: UInt64?

    private var announcementDue: Bool { eventCount > announcedEvents || retryOwedThrough != nil }

    /// True when the caller must arm the timer: something is due, nothing is in flight that
    /// would report it, and no timer is running yet.
    private mutating func armIfDue() -> Bool {
        guard !timerArmed, readsInFlight == 0, announcementDue else { return false }
        timerArmed = true
        return true
    }

    /// An attach or detach changed the set. True when the caller must arm the coalescing timer.
    mutating func recordEvent() -> Bool {
        eventCount += 1
        return armIfDue()
    }

    /// The coalescing timer fired. True when `onChange` must be delivered now.
    mutating func timerFired() -> Bool {
        timerArmed = false
        guard announcementDue, readsInFlight == 0 else { return false }
        announcedEvents = eventCount
        retryOwedThrough = nil
        return true
    }

    /// A read was issued. Returns its ordinal, for `readEnded`.
    @discardableResult
    mutating func readBegan() -> UInt64 {
        readsInFlight += 1
        readsBegun += 1
        return readsBegun
    }

    /// The gate was released after it had refused a read of this session as busy.
    /// True when the caller must arm the timer.
    mutating func gateReleasedAfterRefusal() -> Bool {
        retryOwedThrough = readsBegun
        return armIfDue()
    }

    /// A read is over. `observedEvents` is the event count at the moment it copied the set of
    /// devices, or nil when it never did or its result did not reach the caller (deadline,
    /// busy gate). True when the caller must arm the coalescing timer for what is left.
    mutating func readEnded(ordinal: UInt64, observedEvents: UInt64?) -> Bool {
        readsInFlight = max(0, readsInFlight - 1)
        if let observedEvents {
            announcedEvents = max(announcedEvents, observedEvents)
            // An answer to a read issued after the refusal is the retry.
            if let owed = retryOwedThrough, ordinal > owed { retryOwedThrough = nil }
        }
        return armIfDue()
    }
}

/// How soon after the previous `onChange` the next one may be delivered. Pure.
///
/// The usual handler reads, and a read opens a lockdown session and a diagnostics connection
/// on every attached device. Coalescing alone leaves the rate to the device: a cable with a
/// bad contact, or a phone that keeps re-enumerating at the trust prompt, attaches and
/// detaches about once a second for as long as it lasts. So the gap grows while announcements
/// keep coming, and shrinks back only after a quiet period. Announcements are delayed, never
/// dropped: the last change of a burst is always delivered.
struct DeviceChangePacing {
    /// 2 s keeps what normally follows a plug-in (a second handle, a new enumeration after
    /// the trust prompt) close behind the first announcement; 10 s is the interval the app's
    /// own refresh timer never goes below.
    static let standardFloors: [TimeInterval] = [2, 5, 10]
    static let standardQuietReset: TimeInterval = 30

    /// The shortest gap after the first announcement of a run, after the second, and so on;
    /// the last entry repeats. Empty: no floor.
    var floors: [TimeInterval] = DeviceChangePacing.standardFloors
    /// A run ends when this long has passed since its last announcement. It has to be longer
    /// than the largest floor, or a run would end by waiting out its own floor.
    var quietReset: TimeInterval = DeviceChangePacing.standardQuietReset

    private(set) var lastAnnouncedAt: TimeInterval?
    /// Announcements in the current run.
    private(set) var run = 0

    init(floors: [TimeInterval] = DeviceChangePacing.standardFloors,
         quietReset: TimeInterval = DeviceChangePacing.standardQuietReset) {
        self.floors = floors
        self.quietReset = quietReset
    }

    /// How long to wait from `now` before delivering an announcement that became due at `now`.
    /// Never shorter than `coalescing`.
    func delay(now: TimeInterval, coalescing: TimeInterval) -> TimeInterval {
        guard let last = lastAnnouncedAt, run > 0, !floors.isEmpty,
              now >= last, now - last < quietReset else { return coalescing }
        let floor = floors[min(run, floors.count) - 1]
        return max(coalescing, last + floor - now)
    }

    /// An announcement was delivered at `now`.
    mutating func announced(now: TimeInterval) {
        if let last = lastAnnouncedAt, now >= last, now - last < quietReset {
            run += 1
        } else {
            // The first ever, the first after a quiet period, or a clock that went backwards.
            run = 1
        }
        lastAnnouncedAt = now
    }
}
