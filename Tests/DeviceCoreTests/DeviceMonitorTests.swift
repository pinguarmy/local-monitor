import Foundation
import CoreFoundation
#if !DEVICE_STANDALONE
import XCTest
#endif
@testable import DeviceCore

/// The monitor against a fake backend: no framework, no hardware. The fake delivers events the
/// way the real framework does, on the run loop of the thread that subscribed, and counts every
/// native call the monitor makes.
final class DeviceMonitorTests: XCTestCase {
    private let phoneA = DeviceHandle(raw: UnsafeMutableRawPointer(bitPattern: 0x1000)!)
    private let phoneB = DeviceHandle(raw: UnsafeMutableRawPointer(bitPattern: 0x2000)!)
    private let other = DeviceHandle(raw: UnsafeMutableRawPointer(bitPattern: 0x3000)!)

    /// Short waits, so that tests which are not about waiting do not wait.
    private func quickTuning() -> DeviceMonitorTuning {
        var tuning = DeviceMonitorTuning()
        tuning.maximumScan = 0.02
        tuning.quietPeriod = 0.01
        tuning.changeCoalescing = 0.1
        return tuning
    }

    private func makeMonitor(_ backend: FakeDeviceBackend, gate: DeviceReadGate = DeviceReadGate(),
                             tuning: DeviceMonitorTuning? = nil) -> DeviceMonitor {
        DeviceMonitor(backend: backend, gate: gate, tuning: tuning ?? quickTuning())
    }

    // MARK: Life cycle

    func testMonitorStartStopIdempotent() {
        let backend = FakeDeviceBackend()
        let monitor = makeMonitor(backend)
        XCTAssertFalse(monitor.isRunning)
        monitor.stop()
        monitor.start(deliver: { _ in })
        monitor.start(deliver: { _ in })
        XCTAssertTrue(monitor.isRunning)
        XCTAssertTrue(waitUntil { backend.isSubscribed })
        monitor.start(deliver: { _ in })
        XCTAssertEqual(backend.prepareCount, 1)
        XCTAssertEqual(backend.subscribeCount, 1)
        XCTAssertEqual(backend.subscribeThreadName, DeviceNotificationSession.threadName)
        monitor.stop()
        monitor.stop()
        XCTAssertFalse(monitor.isRunning)
        XCTAssertTrue(waitUntil { backend.discardCount == 1 })
        XCTAssertEqual(backend.unsubscribeCount, 1)
        XCTAssertTrue(backend.unsubscribedOnSubscribingThread)
        monitor.stop()
        XCTAssertEqual(backend.unsubscribeCount, 1)
    }

    /// A stop that arrives while the framework is loading, while the subscribe call is running,
    /// or before the thread has started at all.
    func testMonitorStopDuringStart() {
        // While the framework is loading: never subscribes.
        let loading = FakeDeviceBackend()
        loading.prepareGate = DispatchSemaphore(value: 0)
        let first = makeMonitor(loading)
        first.start(deliver: { _ in })
        XCTAssertTrue(waitUntil { loading.prepareCount == 1 })
        first.stop()
        XCTAssertFalse(first.isRunning)
        loading.prepareGate?.signal()
        XCTAssertTrue(waitUntil { loading.prepareFinished })
        pause(0.05)
        XCTAssertEqual(loading.subscribeCount, 0)
        XCTAssertEqual(loading.unsubscribeCount, 0)

        // While the subscribe call is running: unsubscribes exactly once afterwards, and the
        // attach events the call delivers after the stop are ignored.
        let subscribing = FakeDeviceBackend()
        subscribing.subscribeGate = DispatchSemaphore(value: 0)
        subscribing.initialDevices = [phoneA]
        let second = makeMonitor(subscribing)
        second.start(deliver: { _ in })
        XCTAssertTrue(waitUntil { subscribing.subscribeEntered })
        second.stop()
        subscribing.subscribeGate?.signal()
        XCTAssertTrue(waitUntil { subscribing.discardCount == 1 })
        XCTAssertEqual(subscribing.subscribeCount, 1)
        XCTAssertEqual(subscribing.unsubscribeCount, 1)
        XCTAssertEqual(subscribing.retainCount(phoneA), 0)
        XCTAssertEqual(subscribing.releaseCount(phoneA), 0)

        // Stop right after start, many times: every subscription that was made is given back.
        let racing = FakeDeviceBackend()
        racing.initialDevices = [phoneA]
        let third = makeMonitor(racing)
        for _ in 0..<40 {
            third.start(deliver: { _ in })
            third.stop()
        }
        // Threads that were past their checks when the stop arrived still subscribe and then
        // tear down; wait until nothing has moved for a while.
        var settledCounts = -1
        XCTAssertTrue(waitUntil(10) {
            let counts = racing.subscribeCount + racing.discardCount + racing.prepareCount
            defer { settledCounts = counts }
            guard counts == settledCounts, racing.subscribeCount == racing.discardCount else {
                pause(0.25)
                return false
            }
            return true
        })
        XCTAssertEqual(racing.subscribeCount, racing.unsubscribeCount)
        XCTAssertEqual(racing.subscribeCount, racing.discardCount)
        XCTAssertEqual(racing.retainCount(phoneA), racing.releaseCount(phoneA))
        XCTAssertFalse(third.isRunning)
    }

    func testMonitorRestartsAfterStop() {
        let backend = FakeDeviceBackend()
        let monitor = makeMonitor(backend)
        monitor.start(deliver: { _ in })
        XCTAssertTrue(waitUntil { backend.isSubscribed })
        monitor.stop()
        monitor.start(deliver: { _ in })
        XCTAssertTrue(monitor.isRunning)
        XCTAssertTrue(waitUntil { backend.subscribeCount == 2 && backend.discardCount == 1 })
        XCTAssertEqual(backend.unsubscribeCount, 1)
        XCTAssertTrue(monitor.isRunning)
        monitor.stop()
        XCTAssertTrue(waitUntil { backend.discardCount == 2 })
        XCTAssertEqual(backend.unsubscribeCount, 2)
    }

    /// Every handle the monitor retains is released exactly once: on detach, or at stop.
    func testMonitorHandleRetainReleaseBalance() {
        let backend = FakeDeviceBackend()
        let monitor = makeMonitor(backend)
        monitor.start(deliver: { _ in })
        XCTAssertTrue(waitUntil { backend.isSubscribed })
        XCTAssertTrue(backend.emit(phoneA, 1))
        XCTAssertTrue(backend.emit(phoneB, 1))
        XCTAssertTrue(backend.emit(phoneA, 1))
        XCTAssertEqual(backend.retainCount(phoneA), 1)
        XCTAssertEqual(backend.retainCount(phoneB), 1)
        XCTAssertTrue(backend.emit(phoneA, 2))
        XCTAssertEqual(backend.releaseCount(phoneA), 1)
        // A detach for a handle that was never attached changes nothing.
        XCTAssertTrue(backend.emit(other, 2))
        XCTAssertEqual(backend.releaseCount(other), 0)
        XCTAssertEqual(backend.releaseCount(phoneB), 0)
        // The same address attached again is a new attachment.
        XCTAssertTrue(backend.emit(phoneA, 1))
        XCTAssertEqual(backend.retainCount(phoneA), 2)
        monitor.stop()
        XCTAssertTrue(waitUntil { backend.discardCount == 1 })
        XCTAssertEqual(backend.releaseCount(phoneA), 2)
        XCTAssertEqual(backend.releaseCount(phoneB), 1)
        XCTAssertEqual(backend.totalRetains, backend.totalReleases)
    }

    /// Code 3 arrives inside the unsubscribe call; it and unknown codes are not about a device.
    func testMonitorIgnoresCode3AndUnknownEvents() {
        let backend = FakeDeviceBackend()
        let changes = Counter()
        let monitor = makeMonitor(backend)
        monitor.start(deliver: { _ in changes.increment() })
        XCTAssertTrue(waitUntil { backend.isSubscribed })
        for code: UInt32 in [3, 0, 4, 99, UInt32.max] {
            XCTAssertTrue(backend.emit(phoneA, code))
        }
        pause(0.3)
        XCTAssertEqual(backend.totalRetains, 0)
        XCTAssertEqual(changes.value, 0)
        monitor.stop()
        XCTAssertTrue(waitUntil { backend.discardCount == 1 })
        // The fake, like the framework, delivered code 3 twice inside unsubscribe.
        XCTAssertEqual(backend.code3Deliveries, 2)
        XCTAssertEqual(backend.totalRetains, 0)
        XCTAssertEqual(backend.totalReleases, 0)
    }

    func testMonitorIgnoresEventsAfterStop() {
        let backend = FakeDeviceBackend()
        let changes = Counter()
        let monitor = makeMonitor(backend)
        monitor.start(deliver: { stillWanted in if stillWanted() { changes.increment() } })
        XCTAssertTrue(waitUntil { backend.isSubscribed })
        XCTAssertTrue(backend.emit(phoneA, 1))
        monitor.stop()
        XCTAssertTrue(waitUntil { backend.discardCount == 1 })
        XCTAssertEqual(backend.releaseCount(phoneA), 1)
        // Stray callbacks after the teardown: nothing is retained, released or announced.
        backend.emitDirectly(phoneB, 1)
        backend.emitDirectly(phoneA, 2)
        pause(0.3)
        XCTAssertEqual(backend.retainCount(phoneB), 0)
        XCTAssertEqual(backend.releaseCount(phoneA), 1)
        XCTAssertEqual(changes.value, 0)
    }

    /// A failed unsubscribe: no second attempt, nothing freed, and no native use afterwards.
    func testMonitorUnsubscribeFailureQuarantines() async {
        let backend = FakeDeviceBackend()
        backend.unsubscribeCode = -1
        backend.initialDevices = [phoneA]
        let gate = DeviceReadGate()
        let monitor = makeMonitor(backend, gate: gate)
        monitor.start(deliver: { _ in })
        XCTAssertTrue(waitUntil { backend.isSubscribed })
        XCTAssertFalse(gate.isQuarantined)
        monitor.stop()
        XCTAssertTrue(waitUntil { gate.isQuarantined })
        pause(0.05)
        XCTAssertEqual(backend.unsubscribeCount, 1)
        XCTAssertEqual(backend.discardCount, 0)
        XCTAssertEqual(backend.retainCount(phoneA), 1)
        XCTAssertEqual(backend.releaseCount(phoneA), 0)
        // No new subscription, no second unsubscribe, and reads say why.
        monitor.start(deliver: { _ in })
        XCTAssertFalse(monitor.isRunning)
        monitor.stop()
        pause(0.05)
        XCTAssertEqual(backend.subscribeCount, 1)
        XCTAssertEqual(backend.unsubscribeCount, 1)
        let fromMonitor = await monitor.read(timeout: 0.2)
        XCTAssertEqual(fromMonitor.status, .unavailable)
        XCTAssertEqual(fromMonitor.issue, .notificationCleanupFailed)
        XCTAssertEqual(backend.readCount(phoneA), 0)
        // The one-shot reader on the same gate is stopped by the same quarantine.
        let oneShot = DeviceReader(gate: gate) { _, _ in DeviceSnapshot(status: .noDevice, message: "fixture") }
        let fromReader = await oneShot.read(timeout: 0.2)
        XCTAssertEqual(fromReader.issue, .notificationCleanupFailed)
        var quarantined = false
        if case .quarantined = gate.attempt() { quarantined = true }
        XCTAssertTrue(quarantined)
    }

    func testMonitorDeinitWhileRunningTearsDown() {
        let backend = FakeDeviceBackend()
        do {
            let monitor = makeMonitor(backend)
            withExtendedLifetime(monitor) {
                monitor.start(deliver: { _ in })
                XCTAssertTrue(waitUntil { backend.isSubscribed })
                XCTAssertTrue(backend.emit(phoneA, 1))
            }
        }
        XCTAssertTrue(waitUntil { backend.discardCount == 1 })
        XCTAssertEqual(backend.unsubscribeCount, 1)
        XCTAssertEqual(backend.totalRetains, backend.totalReleases)
    }

    func testMonitorReportsMissingFrameworkAndRefusedSubscription() async {
        let missing = FakeDeviceBackend()
        missing.readiness = DeviceBackendReadiness(loaded: true, ready: false)
        let first = makeMonitor(missing)
        first.start(deliver: { _ in })
        let unavailable = await first.read(timeout: 1)
        XCTAssertEqual(unavailable.status, .unavailable)
        XCTAssertEqual(unavailable.issue, .frameworkUnavailable)
        XCTAssertTrue(unavailable.frameworkLoaded)
        XCTAssertFalse(first.isRunning)
        XCTAssertEqual(missing.subscribeCount, 0)

        // A refused subscription gives back the handles it announced before failing.
        let refused = FakeDeviceBackend()
        refused.refuseSubscription = true
        refused.initialDevices = [phoneA]
        let second = makeMonitor(refused)
        second.start(deliver: { _ in })
        let failed = await second.read(timeout: 1)
        XCTAssertEqual(failed.status, .unavailable)
        XCTAssertEqual(failed.issue, .subscriptionFailed)
        XCTAssertFalse(second.isRunning)
        XCTAssertEqual(refused.retainCount(phoneA), 1)
        XCTAssertEqual(refused.releaseCount(phoneA), 1)
        XCTAssertEqual(refused.unsubscribeCount, 0)
        // Another start tries again.
        refused.refuseSubscription = false
        second.start(deliver: { _ in })
        XCTAssertTrue(second.isRunning)
        let recovered = await second.read(timeout: 1)
        XCTAssertEqual(recovered.status, .available)
        XCTAssertEqual(refused.subscribeCount, 2)
        second.stop()
        XCTAssertTrue(waitUntil { refused.discardCount == 1 })
        XCTAssertEqual(refused.totalRetains, refused.totalReleases)
    }

    func testMonitorReadWhenNotRunning() async {
        let backend = FakeDeviceBackend()
        let monitor = makeMonitor(backend)
        let before = await monitor.read(timeout: 0.2)
        XCTAssertEqual(before.status, .unavailable)
        XCTAssertNil(before.issue)
        XCTAssertEqual(before.message, DeviceMessage.monitorNotRunning)
        monitor.start(deliver: { _ in })
        XCTAssertTrue(waitUntil { backend.isSubscribed })
        monitor.stop()
        let after = await monitor.read(timeout: 0.2)
        XCTAssertEqual(after.status, .unavailable)
        XCTAssertNil(after.issue)
        XCTAssertEqual(backend.prepareCount, 1)
    }

    // MARK: Change announcements

    /// The pure bookkeeping behind onChange.
    func testChangeLedgerCoalescesAndDefersToReads() {
        // A burst arms one timer and yields one announcement.
        var burst = DeviceChangeLedger()
        XCTAssertTrue(burst.recordEvent())
        XCTAssertFalse(burst.recordEvent())
        XCTAssertFalse(burst.recordEvent())
        XCTAssertTrue(burst.timerFired())
        XCTAssertFalse(burst.timerFired())
        XCTAssertTrue(burst.recordEvent())
        XCTAssertTrue(burst.timerFired())

        // A read in flight reports the change itself: no timer, no announcement.
        var covered = DeviceChangeLedger()
        covered.readBegan()
        XCTAssertFalse(covered.recordEvent())
        XCTAssertFalse(covered.readEnded(observedEvents: covered.eventCount))
        XCTAssertFalse(covered.timerFired())

        // An event after the read copied the set still has to be announced.
        var late = DeviceChangeLedger()
        late.readBegan()
        XCTAssertFalse(late.recordEvent())
        let copiedAt = late.eventCount
        XCTAssertFalse(late.recordEvent())
        XCTAssertTrue(late.readEnded(observedEvents: copiedAt))
        XCTAssertTrue(late.timerFired())

        // A read whose result never reached the caller covers nothing.
        var lost = DeviceChangeLedger()
        lost.readBegan()
        XCTAssertFalse(lost.recordEvent())
        XCTAssertTrue(lost.readEnded(observedEvents: nil))
        XCTAssertTrue(lost.timerFired())

        // A timer armed before a read began stays quiet while the read runs.
        var overlapping = DeviceChangeLedger()
        XCTAssertTrue(overlapping.recordEvent())
        overlapping.readBegan()
        XCTAssertFalse(overlapping.timerFired())
        XCTAssertFalse(overlapping.readEnded(observedEvents: overlapping.eventCount))
        // ... and is re-armed at the end of a read that did not cover the event.
        var uncovered = DeviceChangeLedger()
        XCTAssertTrue(uncovered.recordEvent())
        uncovered.readBegan()
        XCTAssertFalse(uncovered.timerFired())
        XCTAssertTrue(uncovered.readEnded(observedEvents: nil))
        XCTAssertFalse(uncovered.readEnded(observedEvents: nil))
        XCTAssertTrue(uncovered.timerFired())

        // No events: nothing to announce.
        var idle = DeviceChangeLedger()
        idle.readBegan()
        XCTAssertFalse(idle.readEnded(observedEvents: 0))
        XCTAssertFalse(idle.timerFired())
    }

    func testMonitorCoalescesOnChange() {
        let backend = FakeDeviceBackend()
        let changes = Counter()
        var tuning = quickTuning()
        tuning.changeCoalescing = 0.3
        let monitor = makeMonitor(backend, tuning: tuning)
        monitor.start(deliver: { stillWanted in if stillWanted() { changes.increment() } })
        XCTAssertTrue(waitUntil { backend.isSubscribed })
        // A phone that shows up over USB and Wi-Fi, and a second one right behind it.
        XCTAssertTrue(backend.emit(phoneA, 1))
        XCTAssertTrue(backend.emit(other, 1))
        XCTAssertTrue(backend.emit(phoneB, 1))
        XCTAssertTrue(waitUntil { changes.value == 1 })
        pause(0.5)
        XCTAssertEqual(changes.value, 1)
        // A later change is announced on its own; a duplicate attach is not a change.
        XCTAssertTrue(backend.emit(phoneA, 1))
        pause(0.5)
        XCTAssertEqual(changes.value, 1)
        XCTAssertTrue(backend.emit(phoneA, 2))
        XCTAssertTrue(waitUntil { changes.value == 2 })
        // A change that is still waiting for its timer when the monitor stops is dropped.
        XCTAssertTrue(backend.emit(phoneB, 2))
        monitor.stop()
        pause(0.5)
        XCTAssertEqual(changes.value, 2)
    }

    func testMonitorDeliversOnChangeOnMainActor() async {
        let backend = FakeDeviceBackend()
        let onMain = Counter()
        let offMain = Counter()
        let monitor = makeMonitor(backend)
        monitor.start(onChange: {
            if Thread.isMainThread { onMain.increment() } else { offMain.increment() }
        })
        XCTAssertTrue(waitUntil { backend.isSubscribed })
        XCTAssertTrue(backend.emit(phoneA, 1))
        for _ in 0..<60 where onMain.value + offMain.value == 0 {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        XCTAssertEqual(onMain.value, 1)
        XCTAssertEqual(offMain.value, 0)
        monitor.stop()
    }

    // MARK: Reading

    /// The first read after a start waits for the initial notifications as DeviceScanPolicy
    /// says; later reads go straight to the devices.
    func testMonitorFirstReadWaitsLaterReadsDoNot() async {
        // No device: the first read waits out the scan window, the second does not wait.
        let empty = FakeDeviceBackend()
        var slow = quickTuning()
        slow.maximumScan = 0.8
        slow.quietPeriod = 0.1
        let first = makeMonitor(empty, tuning: slow)
        var started = ProcessInfo.processInfo.systemUptime
        first.start(deliver: { _ in })
        let waited = await first.read(timeout: 5)
        let firstElapsed = ProcessInfo.processInfo.systemUptime - started
        XCTAssertEqual(waited.status, .noDevice)
        XCTAssertTrue(firstElapsed >= 0.7)
        started = ProcessInfo.processInfo.systemUptime
        let immediate = await first.read(timeout: 5)
        XCTAssertEqual(immediate.status, .noDevice)
        XCTAssertTrue(ProcessInfo.processInfo.systemUptime - started < 0.4)
        first.stop()

        // A device announced during the subscribe: the wait ends after the quiet period, far
        // before the cap, and the change the read already reports is not announced again.
        let attached = FakeDeviceBackend()
        attached.initialDevices = [phoneA]
        let changes = Counter()
        var capped = quickTuning()
        capped.maximumScan = 4
        capped.quietPeriod = 0.1
        capped.changeCoalescing = 0.2
        let second = makeMonitor(attached, tuning: capped)
        started = ProcessInfo.processInfo.systemUptime
        second.start(deliver: { stillWanted in if stillWanted() { changes.increment() } })
        let found = await second.read(timeout: 5)
        let foundElapsed = ProcessInfo.processInfo.systemUptime - started
        XCTAssertEqual(found.status, .available)
        XCTAssertEqual(found.devices.count, 1)
        XCTAssertTrue(foundElapsed >= 0.09)
        XCTAssertTrue(foundElapsed < 3)
        started = ProcessInfo.processInfo.systemUptime
        let again = await second.read(timeout: 5)
        XCTAssertEqual(again.devices.count, 1)
        XCTAssertTrue(ProcessInfo.processInfo.systemUptime - started < 0.4)
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(changes.value, 0)
        // A device that arrives later is announced, and the read that follows does not wait.
        XCTAssertTrue(attached.emit(phoneB, 1))
        XCTAssertTrue(waitUntil { changes.value == 1 })
        started = ProcessInfo.processInfo.systemUptime
        let both = await second.read(timeout: 5)
        XCTAssertEqual(both.devices.count, 2)
        XCTAssertTrue(ProcessInfo.processInfo.systemUptime - started < 0.4)
        second.stop()

        // A first read that comes after the scan window has passed does not wait either.
        let late = FakeDeviceBackend()
        var window = quickTuning()
        window.maximumScan = 0.3
        let third = makeMonitor(late, tuning: window)
        third.start(deliver: { _ in })
        try? await Task.sleep(nanoseconds: 600_000_000)
        started = ProcessInfo.processInfo.systemUptime
        let afterWindow = await third.read(timeout: 5)
        XCTAssertEqual(afterWindow.status, .noDevice)
        XCTAssertTrue(ProcessInfo.processInfo.systemUptime - started < 0.25)
        third.stop()
    }

    /// Product facts are asked once per attachment; a refresh repeats only the battery part.
    func testMonitorCachesProductFactsUntilDetach() async {
        let backend = FakeDeviceBackend()
        backend.initialDevices = [phoneA]
        let monitor = makeMonitor(backend)
        monitor.start(deliver: { _ in })
        let first = await monitor.read(timeout: 2)
        let second = await monitor.read(timeout: 2)
        XCTAssertEqual(backend.readCount(phoneA), 2)
        XCTAssertEqual(backend.productRequests(phoneA), 1)
        XCTAssertEqual(first.devices.first?.id, "device-1")
        XCTAssertEqual(first.devices.first?.productType, "iPhone16,1")
        XCTAssertEqual(second.devices.first?.id, "device-1")
        XCTAssertEqual(second.devices.first?.productType, "iPhone16,1")
        XCTAssertEqual(second.devices.first?.productVersion, "18.3")
        // Detach and attach again, at the same address: a new attachment, asked again.
        XCTAssertTrue(backend.emit(phoneA, 2))
        XCTAssertTrue(backend.emit(phoneA, 1))
        let third = await monitor.read(timeout: 2)
        XCTAssertEqual(backend.productRequests(phoneA), 2)
        XCTAssertEqual(third.devices.first?.id, "device-2")

        // An incomplete answer is not kept: the next read asks again.
        backend.setReader { _, known in
            .values(product: known ?? DeviceProductFacts(values: ["ProductType": "iPhone16,1", "DeviceClass": "iPhone"]),
                    battery: ["BatteryCurrentCapacity": 50], diagnostics: .notAttempted)
        }
        XCTAssertTrue(backend.emit(phoneA, 2))
        XCTAssertTrue(backend.emit(phoneA, 1))
        _ = await monitor.read(timeout: 2)
        _ = await monitor.read(timeout: 2)
        XCTAssertEqual(backend.productRequests(phoneA), 4)

        // Something that is not an iPhone or iPad is recognised once and not connected to again;
        // a handle visible only over Wi-Fi is never read at all.
        backend.setReader { handle, known in
            let facts: [String: Any] = handle == self.other
                ? ["ProductType": "AppleTV6,2", "ProductVersion": "18.3", "DeviceClass": "AppleTV"]
                : ["ProductType": "iPhone16,1", "ProductVersion": "18.3", "DeviceClass": "iPhone"]
            return .values(product: known ?? DeviceProductFacts(values: facts),
                           battery: ["BatteryCurrentCapacity": 50], diagnostics: .notAttempted)
        }
        backend.setInterfaceType(2, for: phoneB)
        XCTAssertTrue(backend.emit(other, 1))
        XCTAssertTrue(backend.emit(phoneB, 1))
        let mixed = await monitor.read(timeout: 2)
        let mixedAgain = await monitor.read(timeout: 2)
        XCTAssertEqual(mixed.devices.count, 1)
        XCTAssertEqual(mixedAgain.devices.count, 1)
        XCTAssertEqual(backend.readCount(other), 1)
        XCTAssertEqual(backend.readCount(phoneB), 0)
        XCTAssertTrue(backend.emit(phoneA, 2))
        XCTAssertTrue(backend.emit(other, 2))
        let wifiOnly = await monitor.read(timeout: 2)
        XCTAssertEqual(wifiOnly.status, .noDevice)
        XCTAssertEqual(wifiOnly.message, DeviceMessage.noUSBDevice)
        monitor.stop()
        XCTAssertTrue(waitUntil { backend.discardCount == 1 })
        XCTAssertEqual(backend.totalRetains, backend.totalReleases)
    }

    /// A good card survives a failed re-read as a stale card; a detached device never does.
    func testMonitorKeepsLastGoodCardAsStale() async {
        let backend = FakeDeviceBackend()
        backend.initialDevices = [phoneA]
        let monitor = makeMonitor(backend)
        monitor.start(deliver: { _ in })
        let good = await monitor.read(timeout: 2)
        XCTAssertEqual(good.status, .available)
        XCTAssertFalse(good.hasStaleDevices)
        let goodCard = good.devices.first
        XCTAssertNotNil(goodCard?.lastReadAt)
        XCTAssertNil(goodCard?.staleReason)
        XCTAssertEqual(goodCard?.batteryPercentage, 80)

        // Locked: the previous card comes back, marked, with the time of the good read.
        backend.setReader { _, _ in .failure(.requiresUnlockAndTrust) }
        let locked = await monitor.read(timeout: 2)
        XCTAssertEqual(locked.status, .available)
        XCTAssertNil(locked.issue)
        XCTAssertEqual(locked.message, DeviceMessage.staleShown)
        XCTAssertTrue(locked.hasStaleDevices)
        XCTAssertEqual(locked.devices.count, 1)
        XCTAssertEqual(locked.devices.first?.isStale, true)
        XCTAssertEqual(locked.devices.first?.staleReason, .requiresUnlockAndTrust)
        XCTAssertEqual(locked.devices.first?.lastReadAt, goodCard?.lastReadAt)
        XCTAssertEqual(locked.devices.first?.batteryPercentage, 80)
        XCTAssertEqual(locked.devices.first?.id, goodCard?.id)
        XCTAssertEqual(locked.devices.first, goodCard?.markedStale(reason: .requiresUnlockAndTrust))

        // A refresh the user asked for shows the truth, and the old reading does not come back.
        let truthful = await monitor.read(timeout: 2, staleFallback: false)
        XCTAssertEqual(truthful.status, .requiresUnlockAndTrust)
        XCTAssertTrue(truthful.devices.isEmpty)
        let afterTruth = await monitor.read(timeout: 2)
        XCTAssertEqual(afterTruth.status, .requiresUnlockAndTrust)
        XCTAssertTrue(afterTruth.devices.isEmpty)

        // Readable again: a fresh card with a newer time. Then a timeout keeps it, marked.
        backend.setReader(FakeDeviceBackend.goodRead(percentage: 81))
        let fresh = await monitor.read(timeout: 2)
        XCTAssertEqual(fresh.devices.first?.batteryPercentage, 81)
        XCTAssertFalse(fresh.hasStaleDevices)
        backend.setReader { _, _ in .failure(.timedOut) }
        let timedOut = await monitor.read(timeout: 2)
        XCTAssertEqual(timedOut.status, .available)
        XCTAssertEqual(timedOut.devices.first?.staleReason, .timedOut)
        XCTAssertEqual(timedOut.devices.first?.batteryPercentage, 81)
        XCTAssertEqual(timedOut.devices.first?.lastReadAt, fresh.devices.first?.lastReadAt)

        // Detached: removed, never shown stale.
        XCTAssertTrue(backend.emit(phoneA, 2))
        let gone = await monitor.read(timeout: 2)
        XCTAssertEqual(gone.status, .noDevice)
        XCTAssertTrue(gone.devices.isEmpty)
        // Attached again while still unreadable: there is no card to keep.
        XCTAssertTrue(backend.emit(phoneA, 1))
        let back = await monitor.read(timeout: 2)
        XCTAssertEqual(back.status, .timedOut)
        XCTAssertTrue(back.devices.isEmpty)
        monitor.stop()

        // A stale card expires.
        let aging = FakeDeviceBackend()
        aging.initialDevices = [phoneA]
        var tuning = quickTuning()
        tuning.staleMaximumAge = 0.1
        let shortLived = makeMonitor(aging, tuning: tuning)
        shortLived.start(deliver: { _ in })
        let before = await shortLived.read(timeout: 2)
        XCTAssertEqual(before.status, .available)
        aging.setReader { _, _ in .failure(.unavailable) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        let expired = await shortLived.read(timeout: 2)
        XCTAssertEqual(expired.status, .unavailable)
        XCTAssertEqual(expired.issue, .deviceUnreadable)
        XCTAssertTrue(expired.devices.isEmpty)
        shortLived.stop()
    }

    /// A read that hits its deadline, or finds the gate busy, answers with the stale cards.
    func testMonitorDeadlineAndBusyGateReturnStaleCards() async {
        let backend = FakeDeviceBackend()
        backend.initialDevices = [phoneA]
        let gate = DeviceReadGate()
        let monitor = makeMonitor(backend, gate: gate)
        monitor.start(deliver: { _ in })
        let good = await monitor.read(timeout: 2)
        XCTAssertEqual(good.status, .available)

        let release = DispatchSemaphore(value: 0)
        backend.setReader { handle, known in
            _ = release.wait(timeout: .now() + 5)
            return FakeDeviceBackend.goodRead(percentage: 82)(handle, known)
        }
        var started = ProcessInfo.processInfo.systemUptime
        let late = await monitor.read(timeout: 0.2)
        XCTAssertTrue(ProcessInfo.processInfo.systemUptime - started < 1.5)
        XCTAssertEqual(late.status, .available)
        XCTAssertEqual(late.devices.first?.staleReason, .timedOut)
        XCTAssertEqual(late.devices.first?.lastReadAt, good.devices.first?.lastReadAt)
        // The hung read still holds the gate: answered at once, with the same stale card ...
        started = ProcessInfo.processInfo.systemUptime
        let busy = await monitor.read(timeout: 2)
        XCTAssertTrue(ProcessInfo.processInfo.systemUptime - started < 0.5)
        XCTAssertEqual(busy.status, .available)
        XCTAssertEqual(busy.devices.first?.staleReason, .timedOut)
        // ... or, when asked for the truth, with the reason.
        let truthful = await monitor.read(timeout: 2, staleFallback: false)
        XCTAssertEqual(truthful.status, .timedOut)
        XCTAssertEqual(truthful.issue, .readInProgress)
        // The one-shot reader shares the gate: it cannot start native work either.
        let ran = Counter()
        let oneShot = DeviceReader(gate: gate) { _, _ in
            ran.increment()
            return DeviceSnapshot(status: .noDevice, message: "fixture")
        }
        let refused = await oneShot.read(timeout: 0.2)
        XCTAssertEqual(refused.issue, .readInProgress)
        XCTAssertEqual(ran.value, 0)

        release.signal()
        XCTAssertTrue(waitUntil {
            guard let progress = gate.acquire() else { return false }
            gate.release(progress)
            return true
        })
        // The slow read finished after its deadline; its values were still remembered.
        backend.setReader { _, _ in .failure(.timedOut) }
        let remembered = await monitor.read(timeout: 2)
        XCTAssertEqual(remembered.devices.first?.batteryPercentage, 82)
        XCTAssertEqual(remembered.devices.first?.staleReason, .timedOut)
        monitor.stop()
    }

    /// A read holds its own reference to every handle, so a detach during the read frees
    /// nothing that is in use, and the detached device is not reported.
    func testMonitorReadRetainsHandlesAcrossDetach() async {
        let backend = FakeDeviceBackend()
        backend.initialDevices = [phoneA]
        let changes = Counter()
        let monitor = makeMonitor(backend)
        monitor.start(deliver: { stillWanted in if stillWanted() { changes.increment() } })
        _ = await monitor.read(timeout: 2)
        XCTAssertEqual(backend.retainCount(phoneA) - backend.releaseCount(phoneA), 1)

        let entered = Counter()
        let release = DispatchSemaphore(value: 0)
        backend.setReader { handle, known in
            entered.increment()
            _ = release.wait(timeout: .now() + 5)
            return FakeDeviceBackend.goodRead(percentage: 80)(handle, known)
        }
        let reading = Task { await monitor.read(timeout: 4) }
        XCTAssertTrue(waitUntil { entered.value == 1 })
        XCTAssertEqual(backend.retainCount(phoneA) - backend.releaseCount(phoneA), 2)
        XCTAssertTrue(backend.emit(phoneA, 2))
        // The set gave its reference back; the read still holds one.
        XCTAssertEqual(backend.retainCount(phoneA) - backend.releaseCount(phoneA), 1)
        release.signal()
        let result = await reading.value
        XCTAssertEqual(result.status, .noDevice)
        XCTAssertTrue(result.devices.isEmpty)
        XCTAssertTrue(waitUntil { backend.retainCount(phoneA) == backend.releaseCount(phoneA) })
        // The detach happened after the read had copied the set, so it is announced afterwards.
        XCTAssertTrue(waitUntil { changes.value == 1 })
        monitor.stop()
        XCTAssertTrue(waitUntil { backend.discardCount == 1 })
        XCTAssertEqual(backend.totalRetains, backend.totalReleases)
    }

    // MARK: Pure rules

    func testStalePolicyRules() {
        let readAt = Date(timeIntervalSinceReferenceDate: 1_000)
        let card = ConnectedDeviceSnapshot(id: "device-1", kind: .iPhone, batteryPercentage: 70, lastReadAt: readAt)
        let soon = readAt.addingTimeInterval(30)
        let stale = DeviceStalePolicy.staleCard(previous: card, reason: .timedOut, now: soon)
        XCTAssertEqual(stale?.staleReason, .timedOut)
        XCTAssertEqual(stale?.isStale, true)
        XCTAssertEqual(stale?.lastReadAt, readAt)
        XCTAssertEqual(stale?.batteryPercentage, 70)
        XCTAssertFalse(card.isStale)
        for reason: DeviceReadStatus in [.timedOut, .requiresUnlockAndTrust, .unavailable] {
            XCTAssertNotNil(DeviceStalePolicy.staleCard(previous: card, reason: reason, now: soon))
        }
        // Not failures of a read.
        XCTAssertNil(DeviceStalePolicy.staleCard(previous: card, reason: .available, now: soon))
        XCTAssertNil(DeviceStalePolicy.staleCard(previous: card, reason: .noDevice, now: soon))
        // Nothing to keep, no read time, too old, or a clock that moved backwards.
        XCTAssertNil(DeviceStalePolicy.staleCard(previous: nil, reason: .timedOut, now: soon))
        let untimed = ConnectedDeviceSnapshot(id: "device-1", kind: .iPhone)
        XCTAssertNil(DeviceStalePolicy.staleCard(previous: untimed, reason: .timedOut, now: soon))
        let limit = DeviceStalePolicy.maximumAge
        XCTAssertTrue(limit >= 60 && limit <= 900)
        XCTAssertNotNil(DeviceStalePolicy.staleCard(previous: card, reason: .timedOut, now: readAt.addingTimeInterval(limit)))
        XCTAssertNil(DeviceStalePolicy.staleCard(previous: card, reason: .timedOut, now: readAt.addingTimeInterval(limit + 1)))
        XCTAssertNil(DeviceStalePolicy.staleCard(previous: card, reason: .timedOut, now: readAt.addingTimeInterval(-1)))
        XCTAssertNotNil(DeviceStalePolicy.staleCard(previous: card, reason: .timedOut, now: readAt.addingTimeInterval(5), maximumAge: 5))
        XCTAssertNil(DeviceStalePolicy.staleCard(previous: card, reason: .timedOut, now: readAt.addingTimeInterval(6), maximumAge: 5))
    }

    /// Status and message of a read, from what happened to each attached handle.
    func testSnapshotAssemblyRules() {
        let fresh = ConnectedDeviceSnapshot(id: "device-1", kind: .iPhone)
        let stale = ConnectedDeviceSnapshot(id: "device-2", kind: .iPad, staleReason: .timedOut)
        func assemble(_ outcomes: [DeviceReadOutcome]) -> DeviceSnapshot {
            DeviceSnapshotAssembly.snapshot(outcomes: outcomes, frameworkLoaded: true)
        }
        let none = assemble([])
        XCTAssertEqual(none.status, .noDevice)
        XCTAssertEqual(none.message, DeviceMessage.noDevice)
        XCTAssertTrue(none.frameworkLoaded)
        let allGood = assemble([.fresh(fresh)])
        XCTAssertEqual(allGood.status, .available)
        XCTAssertEqual(allGood.message, DeviceMessage.available)
        let partial = assemble([.fresh(fresh), .failure(.requiresUnlockAndTrust), .skippedNonUSB, .unsupported])
        XCTAssertEqual(partial.status, .available)
        XCTAssertEqual(partial.message, DeviceMessage.partiallyAvailable)
        XCTAssertEqual(partial.devices, [fresh])
        let withStale = assemble([.fresh(fresh), .stale(stale)])
        XCTAssertEqual(withStale.status, .available)
        XCTAssertEqual(withStale.message, DeviceMessage.staleShown)
        XCTAssertEqual(withStale.devices, [fresh, stale])
        XCTAssertNil(withStale.issue)
        XCTAssertEqual(assemble([.stale(stale)]).status, .available)
        let locked = assemble([.failure(.timedOut), .failure(.requiresUnlockAndTrust), .failure(.unavailable)])
        XCTAssertEqual(locked.status, .requiresUnlockAndTrust)
        let slow = assemble([.failure(.unavailable), .failure(.timedOut)])
        XCTAssertEqual(slow.status, .timedOut)
        XCTAssertEqual(slow.message, DeviceMessage.communicationTimedOut)
        XCTAssertNil(slow.issue)
        let unreadable = assemble([.failure(.unavailable), .skippedNonUSB])
        XCTAssertEqual(unreadable.status, .unavailable)
        XCTAssertEqual(unreadable.issue, .deviceUnreadable)
        let wifi = assemble([.skippedNonUSB, .skippedNonUSB])
        XCTAssertEqual(wifi.status, .noDevice)
        XCTAssertEqual(wifi.message, DeviceMessage.noUSBDevice)
        let unsupported = assemble([.unsupported, .skippedNonUSB])
        XCTAssertEqual(unsupported.status, .noDevice)
        XCTAssertEqual(unsupported.message, DeviceMessage.noReadableDevice)
    }

    /// The facts that are cached per attachment: strings only, and kept only when complete.
    func testProductFactsKeepOnlyShortStrings() {
        let complete = DeviceProductFacts(values: ["ProductType": "iPhone16,1", "ProductVersion": "18.3", "DeviceClass": "iPhone"])
        XCTAssertTrue(complete.isComplete)
        XCTAssertFalse(complete.isEmpty)
        XCTAssertEqual(complete.strings.count, 3)
        let partial = DeviceProductFacts(values: ["ProductType": "iPhone16,1", "ProductVersion": 18,
                                                  "DeviceClass": String(repeating: "x", count: 41)])
        XCTAssertFalse(partial.isComplete)
        XCTAssertFalse(partial.isEmpty)
        XCTAssertEqual(partial.strings, ["ProductType": "iPhone16,1"])
        let empty = DeviceProductFacts(values: [:])
        XCTAssertTrue(empty.isEmpty)
        XCTAssertFalse(empty.isComplete)
        // A device that answered nothing could not be read; one that is not a phone is unsupported.
        var unavailable = false
        if case .failure(.unavailable) = MobileDeviceBackend.decode(.values(product: empty, battery: [:], diagnostics: .notAttempted),
                                                                    ordinal: 1, readAt: nil) { unavailable = true }
        XCTAssertTrue(unavailable)
        let tv = DeviceProductFacts(values: ["ProductType": "AppleTV6,2", "DeviceClass": "AppleTV"])
        var unsupported = false
        if case .unsupported = MobileDeviceBackend.decode(.values(product: tv, battery: [:], diagnostics: .notAttempted),
                                                          ordinal: 1, readAt: nil) { unsupported = true }
        XCTAssertTrue(unsupported)
    }
}

/// Polls a condition; the monitor's thread does its work asynchronously.
private func waitUntil(_ timeout: TimeInterval = 5, _ condition: () -> Bool) -> Bool {
    let end = ProcessInfo.processInfo.systemUptime + timeout
    while !condition() {
        if ProcessInfo.processInfo.systemUptime > end { return false }
        pause(0.002)
    }
    return true
}

/// A plain blocking pause, callable from the async tests as well.
private func pause(_ seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func increment() { lock.lock(); count += 1; lock.unlock() }
}

/// Stands in for the MobileDevice framework. Handles are never dereferenced.
final class FakeDeviceBackend: DeviceMonitorBackend, @unchecked Sendable {
    typealias Reader = (DeviceHandle, DeviceProductFacts?) -> DeviceRawRead

    // Configuration; set before `start`.
    var readiness = DeviceBackendReadiness(loaded: true, ready: true)
    var refuseSubscription = false
    var unsubscribeCode: Int32 = 0
    /// Announced as attached inside the subscribe call, as the framework does for devices
    /// that are already connected.
    var initialDevices: [DeviceHandle] = []
    /// When set, `prepare` / `subscribe` block until it is signalled.
    var prepareGate: DispatchSemaphore?
    var subscribeGate: DispatchSemaphore?

    private let lock = NSLock()
    private var prepares = 0
    private var preparesFinished = 0
    private var subscribesEntered = 0
    private var subscribes = 0
    private var unsubscribes = 0
    private var discards = 0
    private var code3 = 0
    private var retains: [DeviceHandle: Int] = [:]
    private var releases: [DeviceHandle: Int] = [:]
    private var reads: [DeviceHandle: Int] = [:]
    private var productAsks: [DeviceHandle: Int] = [:]
    private var interfaceTypes: [DeviceHandle: Int32] = [:]
    private var reader: Reader = FakeDeviceBackend.goodRead(percentage: 80)
    private var deliver: ((DeviceHandle, UInt32) -> Void)?
    private var runLoop: CFRunLoop?
    private var subscribingThread: Thread?
    private var subscribingThreadName: String?
    private var unsubscribedThere = false

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    var prepareCount: Int { locked { prepares } }
    var prepareFinished: Bool { locked { preparesFinished > 0 } }
    var subscribeEntered: Bool { locked { subscribesEntered > 0 } }
    var subscribeCount: Int { locked { subscribes } }
    var unsubscribeCount: Int { locked { unsubscribes } }
    var discardCount: Int { locked { discards } }
    var code3Deliveries: Int { locked { code3 } }
    var isSubscribed: Bool { locked { runLoop != nil } }
    var subscribeThreadName: String? { locked { subscribingThreadName } }
    var unsubscribedOnSubscribingThread: Bool { locked { unsubscribedThere } }
    var totalRetains: Int { locked { retains.values.reduce(0, +) } }
    var totalReleases: Int { locked { releases.values.reduce(0, +) } }
    func retainCount(_ handle: DeviceHandle) -> Int { locked { retains[handle] ?? 0 } }
    func releaseCount(_ handle: DeviceHandle) -> Int { locked { releases[handle] ?? 0 } }
    func readCount(_ handle: DeviceHandle) -> Int { locked { reads[handle] ?? 0 } }
    func productRequests(_ handle: DeviceHandle) -> Int { locked { productAsks[handle] ?? 0 } }
    func setReader(_ reader: @escaping Reader) { locked { self.reader = reader } }
    func setInterfaceType(_ type: Int32, for handle: DeviceHandle) { locked { interfaceTypes[handle] = type } }

    /// A trusted, unlocked iPhone that answers every key.
    static func goodRead(percentage: Int) -> Reader {
        return { _, known in
            let facts: [String: Any] = ["ProductType": "iPhone16,1", "ProductVersion": "18.3", "DeviceClass": "iPhone"]
            let battery: [String: Any] = ["BatteryCurrentCapacity": percentage, "BatteryIsCharging": true,
                                          "ExternalConnected": true]
            return .values(product: known ?? DeviceProductFacts(values: facts), battery: battery,
                           diagnostics: .notAttempted)
        }
    }

    /// Delivers one event on the subscribing thread's run loop, as the framework does, and
    /// waits until the monitor has handled it. False when there is no subscription.
    func emit(_ handle: DeviceHandle, _ event: UInt32) -> Bool {
        let (loop, deliver) = locked { (runLoop, self.deliver) }
        guard let loop, let deliver else { return false }
        let done = DispatchSemaphore(value: 0)
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) {
            deliver(handle, event)
            done.signal()
        }
        CFRunLoopWakeUp(loop)
        return done.wait(timeout: .now() + 5) == .success
    }

    /// Calls the callback on the calling thread, the way a stray callback after a teardown would.
    func emitDirectly(_ handle: DeviceHandle, _ event: UInt32) {
        let deliver = locked { self.deliver }
        deliver?(handle, event)
    }

    func prepare() -> DeviceBackendReadiness {
        locked { prepares += 1 }
        if let prepareGate { _ = prepareGate.wait(timeout: .now() + 5) }
        locked { preparesFinished += 1 }
        return readiness
    }

    func subscribe(deliver: @escaping (DeviceHandle, UInt32) -> Void) -> DeviceSubscription? {
        locked { subscribesEntered += 1 }
        if let subscribeGate { _ = subscribeGate.wait(timeout: .now() + 5) }
        locked {
            subscribes += 1
            subscribingThread = Thread.current
            subscribingThreadName = Thread.current.name
            // Kept even after a teardown, to be able to send stray callbacks.
            self.deliver = deliver
        }
        for handle in initialDevices { deliver(handle, 1) }
        guard !refuseSubscription else { return nil }
        locked { runLoop = CFRunLoopGetCurrent() }
        return DeviceSubscription(native: nil, context: nil)
    }

    func unsubscribe(_ subscription: DeviceSubscription) -> Int32 {
        let deliver: ((DeviceHandle, UInt32) -> Void)? = locked {
            unsubscribes += 1
            unsubscribedThere = Thread.current === subscribingThread
            runLoop = nil
            return self.deliver
        }
        // The framework reports "unsubscribed" twice, synchronously, inside this call.
        for _ in 0..<2 {
            locked { code3 += 1 }
            if let handle = initialDevices.first ?? UnsafeMutableRawPointer(bitPattern: 0x9000).map(DeviceHandle.init(raw:)) {
                deliver?(handle, 3)
            }
        }
        return unsubscribeCode
    }

    func discard(_ subscription: DeviceSubscription) { locked { discards += 1 } }
    func retain(_ handle: DeviceHandle) { locked { retains[handle, default: 0] += 1 } }
    func release(_ handle: DeviceHandle) { locked { releases[handle, default: 0] += 1 } }
    func interfaceType(of handle: DeviceHandle) -> Int32? { locked { interfaceTypes[handle] } }

    func read(_ handle: DeviceHandle, knownProduct: DeviceProductFacts?,
              deadline: TimeInterval, progress: DeviceReadProgress) -> DeviceRawRead {
        let reader: Reader = locked {
            reads[handle, default: 0] += 1
            if knownProduct == nil { productAsks[handle, default: 0] += 1 }
            return self.reader
        }
        return reader(handle, knownProduct)
    }
}
