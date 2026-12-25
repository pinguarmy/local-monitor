import Foundation
import CoreFoundation

/// One run of the monitor, from `start` to `stop`: a dedicated thread that owns one notification
/// subscription, the set of attached handles it learns from it, and what is cached per handle.
///
/// Life cycle, as measured with a probe against the real framework on macOS 27:
///   - Notifications are delivered through sources the framework installs on the run loop of
///     the thread that subscribed. So one thread subscribes, runs its run loop, receives every
///     callback and unsubscribes. No other thread ever touches the subscription.
///   - Stopping posts a block to that run loop (CFRunLoopPerformBlock + CFRunLoopWakeUp) which
///     runs, in this order: unsubscribe; only if that returned 0, release the handles and the
///     callback context; stop the run loop. The thread then exits.
///   - Unsubscribe is called at most once per subscription. A second call on the same handle
///     crashed the probe.
///   - Event code 3 ("unsubscribed") arrives synchronously inside the unsubscribe call. It and
///     every unknown code are ignored, and so is anything that arrives after a stop was
///     requested.
///   - If unsubscribe fails: no retry, the context and the handles are leaked on purpose (a
///     late callback must not find freed memory), the run loop is stopped so that nothing more
///     can be delivered on it, and the process-wide gate is quarantined exactly as a failed
///     unsubscribe in the one-shot read does. No device is read again until the app restarts.
///   - Whether the framework services the subscribing thread's run loop inside the subscribe
///     call was measured only with no device attached (it did not). The stop block therefore
///     does nothing when it finds itself inside that call; the thread tears down when the call
///     has returned and the subscription exists.
///
/// Reads do not run on this thread: a lockdown call that hangs must not hold up notifications
/// or the teardown. A read copies the handle set under the lock and retains every handle for
/// its own duration, so neither a detach nor a stop can free a handle that is in use. A stop
/// cancels the read in flight: it ends after the native call it is in, without connecting to
/// the devices it had not reached yet, and gives the gate back.
final class DeviceNotificationSession: @unchecked Sendable {
    typealias ChangeDelivery = @Sendable (_ stillWanted: @escaping @Sendable () -> Bool) -> Void

    static let threadName = "LocalMonitor.device-notifications"
    /// Reads give up this long before their deadline so that their own answer, not the
    /// deadline's, normally reaches the caller.
    private static let deadlineMargin: TimeInterval = 0.02

    enum Phase: Equatable {
        /// The thread is loading the framework or subscribing.
        case starting
        case subscribed
        /// No subscription: it could not be made, was lost, or could not be cleaned up.
        case failed(DeviceReadIssue)
        case stopped
    }

    /// One call to `read`, from before the gate is tried until its result is settled.
    final class ReadTicket {
        /// `DeviceChangeLedger.readBegan`'s number for this read.
        fileprivate let ordinal: UInt64
        fileprivate var closed = false
        /// `DeviceChangeLedger.eventCount` when the read copied the handle set.
        fileprivate var observedEvents: UInt64?
        fileprivate init(ordinal: UInt64) { self.ordinal = ordinal }
    }

    private struct Attached {
        let handle: DeviceHandle
        /// Counts attach events of this session from 1. It names the card ("device-2") and
        /// ties cached values to one attachment, so a handle address that is reused after a
        /// detach never inherits anything.
        let sequence: Int
        /// Kept once the device answered all three product keys; never asked again.
        var product: DeviceProductFacts?
        /// The product facts say it is not an iPhone or iPad; it is not connected to again.
        var unsupported = false
        /// The last successful card, for `DeviceStalePolicy`.
        var lastGood: ConnectedDeviceSnapshot?
    }

    private let backend: DeviceMonitorBackend
    private let gate: DeviceReadGate
    private let tuning: DeviceMonitorTuning
    private let deliverChange: ChangeDelivery

    /// Guards everything below up to the thread-confined section, and wakes waiting reads.
    private let condition = NSCondition()
    private var phase: Phase = .starting
    private var stopRequested = false
    /// True once a stop was requested or the teardown began: callbacks change nothing.
    private var ignoringEvents = false
    private var runLoop: CFRunLoop?
    private var frameworkLoaded = false
    private var attached: [Attached] = []
    private var nextSequence = 1
    private var subscribedAt: TimeInterval?
    private var lastEventAt: TimeInterval?
    /// True once a read has waited out the initial scan; later reads do not wait.
    private var settled = false
    private var ledger = DeviceChangeLedger()
    private var pacing: DeviceChangePacing
    /// The one pending `onChange` timer, kept so that a stop can withdraw it.
    private var changeTimer: DeviceReadTimeout?
    /// The read of this session that is running under the gate, so that a stop can cancel it.
    private var readInFlight: DeviceReadProgress?

    // Notification thread only.
    private var subscription: DeviceSubscription?
    private var tornDown = false
    /// True while the subscribe call is on this thread's stack.
    private var subscribing = false

    init(backend: DeviceMonitorBackend, gate: DeviceReadGate, tuning: DeviceMonitorTuning,
         deliverChange: @escaping ChangeDelivery) {
        self.backend = backend
        self.gate = gate
        self.tuning = tuning
        self.deliverChange = deliverChange
        pacing = DeviceChangePacing(floors: tuning.changeFloors, quietReset: tuning.changeQuietReset)
    }

    private static func uptime() -> TimeInterval { ProcessInfo.processInfo.systemUptime }

    // MARK: Life cycle

    /// True while the session is starting or subscribed and no stop was requested.
    var isAlive: Bool {
        condition.lock(); defer { condition.unlock() }
        return !stopRequested && (phase == .starting || phase == .subscribed)
    }

    /// Spawns the notification thread and returns. The 15-45 ms of the first dlopen and
    /// subscribe are spent there, never on the caller.
    func start() {
        let thread = Thread { [self] in threadMain() }
        thread.name = DeviceNotificationSession.threadName
        thread.stackSize = 512 * 1024
        thread.qualityOfService = .utility
        thread.start()
    }

    /// Asks the notification thread to unsubscribe and exit, and returns. Idempotent.
    /// From this moment callbacks are ignored, waiting reads give up, the read that is talking
    /// to a device stops after the native call it is in, and no change is delivered.
    func requestStop() {
        condition.lock()
        guard !stopRequested else {
            condition.unlock()
            return
        }
        stopRequested = true
        ignoringEvents = true
        let loop = runLoop
        let timer = changeTimer
        changeTimer = nil
        let reading = readInFlight
        condition.broadcast()
        condition.unlock()
        timer?.cancel()
        // The read's result is thrown away from here on (it answers "not running"), so it must
        // not go on to open sessions on the remaining devices, nor keep the process-wide gate
        // from the next session's first read for longer than the call it is in.
        reading?.cancel()
        // No run loop yet: the thread has not started and will see the flag before it does
        // anything. No run loop any more: the thread has already cleaned up.
        guard let loop else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { [self] in
            // A framework that services this run loop inside its subscribe call would run this
            // block before the subscription exists. Tearing down here would find nothing to
            // unsubscribe and use up the one teardown; stopping the run loop here would end the
            // framework's own wait. The thread sees `stopRequested` when the call returns.
            guard !subscribing else { return }
            teardown(loopEndedByItself: false)
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
        CFRunLoopWakeUp(loop)
    }

    private func threadMain() {
        condition.lock()
        if stopRequested {
            // Stopped before the thread even ran: nothing was loaded and nothing subscribed.
            phase = .stopped
            condition.broadcast()
            condition.unlock()
            return
        }
        runLoop = CFRunLoopGetCurrent()
        condition.unlock()

        guard !gate.isQuarantined else { return finish(.failed(.notificationCleanupFailed)) }
        let readiness = backend.prepare()
        condition.lock()
        frameworkLoaded = readiness.loaded
        let stopDuringLoad = stopRequested
        condition.unlock()
        guard readiness.ready else { return finish(.failed(.frameworkUnavailable)) }
        // A stop that arrived while the framework was loading: do not subscribe at all.
        guard !stopDuringLoad else { return finish(.stopped) }

        // The framework's sources keep the run loop alive, but this code must not depend on it:
        // a run loop without sources returns at once, and a loop around it would spin. Our own
        // source costs nothing and makes CFRunLoopRun wait until it is stopped.
        let keepAlive = DeviceNotificationSession.makeKeepAliveSource()
        CFRunLoopAddSource(CFRunLoopGetCurrent(), keepAlive, .defaultMode)
        defer { CFRunLoopSourceInvalidate(keepAlive) }

        // Attach events for devices that are already connected may be delivered inside this call.
        subscribing = true
        let subscription = DeviceNotificationRegistration.exclusively {
            backend.subscribe(deliver: { [self] handle, event in receive(handle, event) })
        }
        subscribing = false
        guard let subscription else { return finish(.failed(.subscriptionFailed)) }
        self.subscription = subscription
        condition.lock()
        phase = .subscribed
        subscribedAt = DeviceNotificationSession.uptime()
        let stopDuringSubscribe = stopRequested
        condition.broadcast()
        condition.unlock()
        if stopDuringSubscribe {
            // The stop block was queued on a run loop that will never run again (or it ran
            // inside the subscribe call and left the work to this line); tear down here.
            return teardown(loopEndedByItself: false)
        }
        CFRunLoopRun()
        // Normally the stop block has already torn everything down and this does nothing.
        // If the run loop ended by itself, the subscription is given back rather than left
        // behind without a loop to deliver on, and reads report that it was lost.
        teardown(loopEndedByItself: true)
    }

    private static func makeKeepAliveSource() -> CFRunLoopSource {
        var context = CFRunLoopSourceContext()
        context.perform = { _ in }
        return CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &context)
    }

    /// Notification thread. Unsubscribes exactly once, then gives everything back, or leaks
    /// and quarantines when the unsubscribe failed.
    private func teardown(loopEndedByItself: Bool) {
        guard !tornDown else { return }
        tornDown = true
        condition.lock()
        ignoringEvents = true
        condition.unlock()
        guard let subscription = subscription else { return finish(.stopped) }
        self.subscription = nil
        // Code 3 is delivered twice inside this call, on this thread; receive() ignores it.
        let code = DeviceNotificationRegistration.exclusively { backend.unsubscribe(subscription) }
        if code == 0 {
            finish(loopEndedByItself ? .failed(.subscriptionFailed) : .stopped)
            backend.discard(subscription)
        } else {
            // Do not retry and do not free anything the framework may still call or use.
            gate.quarantine()
            finish(.failed(.notificationCleanupFailed), releasingHandles: false)
        }
    }

    /// Publishes the final phase, wakes waiting reads and gives back the attached handles
    /// (unless they are leaked on purpose after a failed unsubscribe).
    private func finish(_ outcome: Phase, releasingHandles: Bool = true) {
        condition.lock()
        let handles = attached.map { $0.handle }
        attached.removeAll()
        phase = outcome
        ignoringEvents = true
        runLoop = nil
        let reading = readInFlight
        condition.broadcast()
        condition.unlock()
        // Without a subscription a read's result is not reported; see requestStop.
        reading?.cancel()
        if releasingHandles {
            for handle in handles { backend.release(handle) }
        }
    }

    /// Notification thread: one callback from the framework.
    private func receive(_ handle: DeviceHandle, _ event: UInt32) {
        // Code 3 (unsubscribed) and anything unknown is not about a device.
        guard event == DeviceNotificationInfo.attached || event == DeviceNotificationInfo.detached else { return }
        condition.lock()
        guard !ignoringEvents else {
            condition.unlock()
            return
        }
        var detached: DeviceHandle?
        if event == DeviceNotificationInfo.attached {
            guard !attached.contains(where: { $0.handle == handle }) else {
                condition.unlock()
                return
            }
            // Retained under the lock: a read that copies the set can never see a handle the
            // set does not own.
            backend.retain(handle)
            attached.append(Attached(handle: handle, sequence: nextSequence))
            nextSequence += 1
        } else {
            guard let index = attached.firstIndex(where: { $0.handle == handle }) else {
                condition.unlock()
                return
            }
            // Removing the entry drops its cached product facts and its last good card.
            detached = attached.remove(at: index).handle
        }
        lastEventAt = DeviceNotificationSession.uptime()
        if ledger.recordEvent() { armChangeTimer() }
        condition.broadcast()
        condition.unlock()
        // The set's own reference. A read in flight holds another one.
        if let detached { backend.release(detached) }
    }

    // MARK: Change announcements

    /// Call with the lock held, when the ledger said the timer must be armed. The ledger arms
    /// one timer at a time; `DeviceChangePacing` says how far away it is.
    private func armChangeTimer() {
        guard !stopRequested else { return }
        let delay = pacing.delay(now: DeviceNotificationSession.uptime(), coalescing: tuning.changeCoalescing)
        changeTimer = DeviceReadTimeout(after: delay) { [weak self] in self?.changeTimerFired() }
    }

    private func changeTimerFired() {
        condition.lock()
        changeTimer = nil
        let deliver = ledger.timerFired() && !stopRequested
        if deliver { pacing.announced(now: DeviceNotificationSession.uptime()) }
        condition.unlock()
        if deliver {
            deliverChange { [weak self] in self?.wantsChanges ?? false }
        }
    }

    private var wantsChanges: Bool {
        condition.lock(); defer { condition.unlock() }
        return !stopRequested
    }

    private func beginRead() -> ReadTicket {
        condition.lock(); defer { condition.unlock() }
        return ReadTicket(ordinal: ledger.readBegan())
    }

    /// Settles a read once, by whichever comes first: its own result or the deadline.
    private func endRead(_ ticket: ReadTicket, delivered: Bool) {
        condition.lock(); defer { condition.unlock() }
        guard !ticket.closed else { return }
        ticket.closed = true
        if ledger.readEnded(ordinal: ticket.ordinal, observedEvents: delivered ? ticket.observedEvents : nil) {
            armChangeTimer()
        }
    }

    // MARK: Reading

    func read(timeout: TimeInterval, staleFallback: Bool) async -> DeviceSnapshot {
        let ticket = beginRead()
        return await GatedDeviceRead.run(
            gate: gate, timeout: timeout, observer: self,
            refused: { failure in
                self.endRead(ticket, delivered: false)
                return self.staleOrFailure(failure, staleFallback: staleFallback)
            },
            timedOut: { failure in
                self.endRead(ticket, delivered: false)
                return self.staleOrFailure(failure, staleFallback: staleFallback)
            },
            operation: { duration, progress in
                self.performRead(timeout: duration, progress: progress, ticket: ticket, staleFallback: staleFallback)
            },
            finished: { delivered in self.endRead(ticket, delivered: delivered) })
    }

    /// Read queue, under the gate.
    private func performRead(timeout: TimeInterval, progress: DeviceReadProgress,
                             ticket: ReadTicket, staleFallback: Bool) -> DeviceSnapshot {
        let deadline = DeviceNotificationSession.uptime() + timeout
        let waitEnd = deadline - DeviceNotificationSession.deadlineMargin
        condition.lock()
        // 0. From here until it returns, a stop cancels this read. A stop that came earlier is
        //    seen by the checks below.
        readInFlight = progress
        defer {
            condition.lock()
            if readInFlight === progress { readInFlight = nil }
            condition.unlock()
        }
        // 1. The subscription must exist. On first use this covers the dlopen and the subscribe.
        while phase == .starting, !stopRequested, !progress.isCancelled {
            let remaining = waitEnd - DeviceNotificationSession.uptime()
            guard remaining > 0 else { break }
            condition.wait(until: Date(timeIntervalSinceNow: remaining))
        }
        if frameworkLoaded { progress.markLoaded() }
        // 2. First read after a start only: a bounded wait for the notifications about devices
        //    that were already attached. Counted from the subscription, not from this read, so
        //    a read that comes later than the window does not wait at all. Events wake the wait.
        if phase == .subscribed, !stopRequested, !settled, let subscribedAt = subscribedAt {
            let scanEnd = subscribedAt + tuning.maximumScan
            func keepWaiting(until end: TimeInterval) -> Bool {
                DeviceScanPolicy.shouldKeepWaiting(now: DeviceNotificationSession.uptime(), scanStart: subscribedAt,
                                                   hardEnd: end, lastEventAt: lastEventAt,
                                                   deviceCount: attached.count, quietPeriod: tuning.quietPeriod)
            }
            let hardEnd = min(waitEnd, scanEnd)
            while phase == .subscribed, !stopRequested, !progress.isCancelled, keepWaiting(until: hardEnd) {
                var wake = hardEnd
                if !attached.isEmpty, let lastEvent = lastEventAt {
                    wake = min(wake, max(subscribedAt, lastEvent) + tuning.quietPeriod)
                }
                condition.wait(until: Date(timeIntervalSinceNow: max(0.001, wake - DeviceNotificationSession.uptime())))
            }
            // Settled only when the policy itself is satisfied, not when this read ran out of time.
            if !keepWaiting(until: scanEnd) { settled = true }
        }
        let loaded = frameworkLoaded
        guard phase == .subscribed, !stopRequested else {
            let snapshot = unavailableSnapshot(loaded: loaded)
            condition.unlock()
            return snapshot
        }
        guard !progress.isCancelled, DeviceNotificationSession.uptime() < deadline else {
            condition.unlock()
            return staleOrFailure(DeviceSnapshot(status: .timedOut, frameworkLoaded: loaded,
                                                 message: DeviceMessage.timedOut), staleFallback: staleFallback)
        }
        // 3. A retained copy of the set: a detach or a stop during the read frees nothing in use.
        let targets = attached
        for target in targets { backend.retain(target.handle) }
        ticket.observedEvents = ledger.eventCount
        condition.unlock()
        defer { for target in targets { backend.release(target.handle) } }

        // 4. One device after the other: USB (and unknown) handles first, then Wi-Fi ones.
        var results: [(sequence: Int, outcome: DeviceReadOutcome)] = []
        var updates: [(sequence: Int, apply: (inout Attached) -> Void)] = []
        func remember(_ sequence: Int, _ apply: @escaping (inout Attached) -> Void) {
            updates.append((sequence: sequence, apply: apply))
        }
        let transports = targets.map { DeviceTransport(interfaceType: backend.interfaceType(of: $0.handle)) }
        /// Cards of this read reached over USB (or an unknown transport), for the duplicate check.
        var wiredCards: [ConnectedDeviceSnapshot] = []
        /// Devices on a cable (or an unknown transport) that this read shows nothing of.
        var unreadable: Set<Int> = []
        for index in DeviceTransportPolicy.readOrder(transports) {
            let target = targets[index]
            let transport = transports[index]
            func failed(_ status: DeviceReadStatus) {
                if staleFallback,
                   let stale = DeviceStalePolicy.staleCard(previous: target.lastGood, reason: status, now: Date(),
                                                           maximumAge: tuning.staleMaximumAge) {
                    results.append((sequence: target.sequence, outcome: .stale(stale)))
                } else {
                    // The failure is shown as it is; the old reading must not come back later.
                    results.append((sequence: target.sequence, outcome: .failure(status)))
                    if transport != .wifi { unreadable.insert(target.sequence) }
                    remember(target.sequence) { $0.lastGood = nil }
                }
            }
            let now = DeviceNotificationSession.uptime()
            guard !progress.isCancelled, now < deadline else {
                failed(.timedOut)
                continue
            }
            if target.unsupported {
                results.append((sequence: target.sequence, outcome: .unsupported))
                continue
            }
            if transport == .wifi {
                // The same phone on USB as well: its Wi-Fi handle is not connected to again.
                if let previous = target.lastGood, wiredCards.contains(where: { $0.isSameDevice(as: previous) }) {
                    results.append((sequence: target.sequence, outcome: .duplicate))
                    continue
                }
                guard DeviceTransportPolicy.startsWiFiRead(remaining: deadline - now) else {
                    failed(.timedOut)
                    continue
                }
            }
            let raw = backend.read(target.handle, knownProduct: target.product, transport: transport,
                                   deadline: deadline, progress: progress)
            let answeredProduct: DeviceProductFacts?
            if case .values(let product, _, _) = raw, product.isComplete {
                answeredProduct = product
            } else {
                answeredProduct = nil
            }
            switch MobileDeviceBackend.decode(raw, ordinal: target.sequence, readAt: Date(),
                                              productWasCached: target.product != nil, transport: transport) {
            case .fresh(let card):
                results.append((sequence: target.sequence, outcome: .fresh(card)))
                if transport != .wifi { wiredCards.append(card) }
                remember(target.sequence) {
                    $0.lastGood = card
                    if let answeredProduct { $0.product = answeredProduct }
                }
            case .unsupported:
                results.append((sequence: target.sequence, outcome: .unsupported))
                // Remembered only on a complete answer; a partial one is asked again.
                if answeredProduct != nil { remember(target.sequence) { $0.unsupported = true } }
            case .failure(let status):
                failed(status)
                if transport != .wifi, case .stale(let card)? = results.last?.outcome { wiredCards.append(card) }
            case .stale, .duplicate:
                break
            }
        }
        // Cards in the order the devices were attached, whatever order they were read in.
        results.sort { $0.sequence < $1.sequence }

        // 5. Remember what was learned, for the attachments that still exist.
        condition.lock()
        for update in updates {
            if let index = attached.firstIndex(where: { $0.sequence == update.sequence }) {
                update.apply(&attached[index])
            }
        }
        let stillAttached = Set(attached.map { $0.sequence })
        let running = phase == .subscribed && !stopRequested
        let stopped = unavailableSnapshot(loaded: loaded)
        condition.unlock()
        guard running else { return stopped }
        // A device that was detached while it was being read is not reported at all.
        let outcomes = results.filter { stillAttached.contains($0.sequence) }.map { $0.outcome }
        return DeviceSnapshotAssembly.snapshot(outcomes: outcomes, frameworkLoaded: loaded,
                                               unreadable: !unreadable.isDisjoint(with: stillAttached))
    }

    /// Why there is nothing to read. Call with the lock held.
    private func unavailableSnapshot(loaded: Bool) -> DeviceSnapshot {
        if !stopRequested {
            switch phase {
            case .starting:
                return DeviceSnapshot(status: .timedOut, frameworkLoaded: loaded, message: DeviceMessage.timedOut)
            case .failed(let issue):
                let message: String
                switch issue {
                case .frameworkUnavailable: message = DeviceMessage.frameworkUnavailable
                case .notificationCleanupFailed: message = DeviceMessage.notificationCleanupFailed
                default: message = DeviceMessage.subscriptionFailed
                }
                return DeviceSnapshot(status: .unavailable, frameworkLoaded: loaded, message: message, issue: issue)
            case .subscribed, .stopped:
                break
            }
        }
        return DeviceSnapshot(status: .unavailable, frameworkLoaded: loaded, message: DeviceMessage.monitorNotRunning)
    }

    /// A read that failed as a whole (deadline, busy gate): the previous good cards of the
    /// devices that are still attached, marked as stale, or the failure when there are none.
    private func staleOrFailure(_ failure: DeviceSnapshot, staleFallback: Bool) -> DeviceSnapshot {
        guard staleFallback, failure.issue != .notificationCleanupFailed else { return failure }
        let now = Date()
        condition.lock()
        let running = phase == .subscribed && !stopRequested
        // A phone on USB and Wi-Fi has a previous card for each handle: shown once, as in a read.
        let cards = !running ? [] : DeviceSnapshotAssembly.removingDuplicates(attached.compactMap {
            DeviceStalePolicy.staleCard(previous: $0.lastGood, reason: failure.status, now: now,
                                        maximumAge: tuning.staleMaximumAge)
        })
        condition.unlock()
        guard !cards.isEmpty else { return failure }
        return DeviceSnapshot(capturedAt: now, status: .available, devices: cards,
                              frameworkLoaded: failure.frameworkLoaded, message: DeviceMessage.staleShown)
    }
}

extension DeviceNotificationSession: DeviceReadGateObserver {
    /// On the thread of the read that held the gate (this session's own, an older session's
    /// or a one-shot `DeviceReader`'s), after it refused a read of this session as busy.
    func gateWasReleased() {
        condition.lock(); defer { condition.unlock() }
        if ledger.gateReleasedAfterRefusal() { armChangeTimer() }
    }
}
