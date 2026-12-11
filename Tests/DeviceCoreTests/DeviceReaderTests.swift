import Foundation
#if !DEVICE_STANDALONE
import XCTest
#endif
@testable import DeviceCore

final class DeviceReaderTests: XCTestCase {
    func testMissingFrameworkAndSymbolsDowngrade() {
        let missing = MobileDeviceLibrary(paths: ["/nonexistent/DeviceCore-fixture.framework/DeviceCore-fixture"])
        XCTAssertFalse(missing.loaded)
        XCTAssertFalse(missing.ready)
        let absent = MobileDeviceBackend.read(library: missing, timeout: 0.1, progress: DeviceReadProgress())
        XCTAssertEqual(absent.status, .unavailable)
        XCTAssertEqual(absent.issue, .frameworkUnavailable)
        XCTAssertFalse(absent.frameworkLoaded)
        let noSymbols = MobileDeviceLibrary(paths: ["/usr/lib/libSystem.B.dylib"], resolve: { _, _ in nil })
        XCTAssertTrue(noSymbols.loaded)
        XCTAssertFalse(noSymbols.ready)
        let result = MobileDeviceBackend.read(library: noSymbols, timeout: 0.1, progress: DeviceReadProgress())
        XCTAssertEqual(result.status, .unavailable)
        XCTAssertEqual(result.issue, .frameworkUnavailable)
        XCTAssertTrue(result.frameworkLoaded)
    }

    func testDeadlineDoesNotAccumulateNativeWork() async {
        let gate = DeviceReadGate()
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let counter = LockedCounter()
        let reader = DeviceReader(gate: gate) { _, progress in
            counter.increment()
            progress.markLoaded()
            _ = release.wait(timeout: .now() + 2)
            defer { finished.signal() }
            return DeviceSnapshot(status: .noDevice, frameworkLoaded: true, message: "fixture")
        }
        let start = ProcessInfo.processInfo.systemUptime
        let first = await reader.read(timeout: 0.05)
        XCTAssertEqual(counter.value, 1)
        XCTAssertEqual(first.status, .timedOut)
        XCTAssertNil(first.issue)
        XCTAssertTrue(first.frameworkLoaded)
        XCTAssertTrue(ProcessInfo.processInfo.systemUptime - start < 1)
        let second = await reader.read(timeout: 0.05)
        XCTAssertEqual(second.status, .timedOut)
        XCTAssertEqual(second.issue, .readInProgress)
        XCTAssertEqual(counter.value, 1)
        release.signal()
        let didFinish: DispatchTimeoutResult = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(returning: finished.wait(timeout: .now() + 1))
            }
        }
        XCTAssertEqual(didFinish, .success)
    }

    func testSuccessfulReadAndQuarantinedGate() async {
        let reader = DeviceReader(gate: DeviceReadGate()) { _, _ in
            DeviceSnapshot(status: .noDevice, frameworkLoaded: true, message: "fixture no device")
        }
        let value = await reader.read(timeout: 0.2)
        XCTAssertEqual(value.status, .noDevice)
        XCTAssertNil(value.issue)
        XCTAssertTrue(value.devices.isEmpty)
        let gate = DeviceReadGate()
        let progress = gate.acquire()!
        progress.quarantine()
        gate.release(progress)
        XCTAssertNil(gate.acquire())
    }

    /// A busy gate and a quarantined gate are told apart atomically by attempt().
    func testGateAttemptDistinguishesBusyAndQuarantined() {
        let gate = DeviceReadGate()
        var acquired: DeviceReadProgress?
        if case .acquired(let progress) = gate.attempt() { acquired = progress }
        XCTAssertNotNil(acquired)
        var busy = false
        if case .busy = gate.attempt() { busy = true }
        XCTAssertTrue(busy)
        if let acquired {
            // A normal release frees the gate again.
            gate.release(acquired)
            var reacquired: DeviceReadProgress?
            if case .acquired(let progress) = gate.attempt() { reacquired = progress }
            XCTAssertNotNil(reacquired)
            if let reacquired {
                // Quarantine is visible both while the read is still active and after its release.
                reacquired.quarantine()
                var quarantinedWhileActive = false
                if case .quarantined = gate.attempt() { quarantinedWhileActive = true }
                XCTAssertTrue(quarantinedWhileActive)
                gate.release(reacquired)
                var quarantinedAfterRelease = false
                if case .quarantined = gate.attempt() { quarantinedAfterRelease = true }
                XCTAssertTrue(quarantinedAfterRelease)
            }
        }
    }

    /// The reader maps a refused gate to the truthful status and issue code without running work.
    func testGateRefusalReasonsInSnapshots() async {
        let counter = LockedCounter()
        let busyGate = DeviceReadGate()
        let held = busyGate.acquire()
        XCTAssertNotNil(held)
        let busyReader = DeviceReader(gate: busyGate) { _, _ in
            counter.increment()
            return DeviceSnapshot(status: .noDevice, message: "fixture")
        }
        let busy = await busyReader.read(timeout: 0.2)
        XCTAssertEqual(busy.status, .timedOut)
        XCTAssertEqual(busy.issue, .readInProgress)

        let quarantinedGate = DeviceReadGate()
        if let progress = quarantinedGate.acquire() {
            progress.quarantine()
            quarantinedGate.release(progress)
        }
        let quarantinedReader = DeviceReader(gate: quarantinedGate) { _, _ in
            counter.increment()
            return DeviceSnapshot(status: .noDevice, message: "fixture")
        }
        let quarantined = await quarantinedReader.read(timeout: 0.2)
        XCTAssertEqual(quarantined.status, .unavailable)
        XCTAssertEqual(quarantined.issue, .notificationCleanupFailed)
        XCTAssertEqual(counter.value, 0)
        if let held { busyGate.release(held) }
    }

    /// The deadline of a read is withdrawn when the read answers first: it never fires, so a
    /// finished read costs no wake-up later and its progress is never cancelled afterwards.
    func testReadTimeoutIsCancellable() async {
        let fired = LockedCounter()
        let withdrawn = DeviceReadTimeout(after: 0.05) { fired.increment() }
        XCTAssertTrue(withdrawn.isPending)
        withdrawn.cancel()
        withdrawn.cancel()
        XCTAssertFalse(withdrawn.isPending)
        let kept = DeviceReadTimeout(after: 0.05) { fired.increment() }
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(fired.value, 1)
        XCTAssertFalse(kept.isPending)
        kept.cancel()
        XCTAssertEqual(fired.value, 1)

        let seen = ProgressBox()
        let reader = DeviceReader(gate: DeviceReadGate()) { _, progress in
            seen.set(progress)
            return DeviceSnapshot(status: .noDevice, frameworkLoaded: true, message: "fixture")
        }
        let quick = await reader.read(timeout: 0.1)
        XCTAssertEqual(quick.status, .noDevice)
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(seen.value?.isCancelled, false)

        // When the deadline does win, the read is told to stop and the caller is answered once.
        let release = DispatchSemaphore(value: 0)
        let slowReader = DeviceReader(gate: DeviceReadGate()) { _, progress in
            seen.set(progress)
            _ = release.wait(timeout: .now() + 2)
            return DeviceSnapshot(status: .noDevice, message: "fixture")
        }
        let late = await slowReader.read(timeout: 0.05)
        XCTAssertEqual(late.status, .timedOut)
        XCTAssertEqual(seen.value?.isCancelled, true)
        release.signal()
        XCTAssertEqual(GatedDeviceRead.clamp(.infinity), 5)
        XCTAssertEqual(GatedDeviceRead.clamp(0), 0.05)
        XCTAssertEqual(GatedDeviceRead.clamp(60), 15)
    }

    /// The gate is released, and `finished` has run, before the caller is resumed. A caller
    /// that awaits one read and issues the next at once is therefore never refused as busy;
    /// with the release after the resume, a few in every thousand were.
    func testBackToBackReadsAreNeverRefused() async {
        let gate = DeviceReadGate()
        let reader = DeviceReader(gate: gate) { _, _ in DeviceSnapshot(status: .noDevice, message: "fixture") }
        var refused = 0
        for _ in 0..<5_000 {
            let snapshot = await reader.read(timeout: 2)
            if snapshot.status != .noDevice || snapshot.issue != nil { refused += 1 }
        }
        XCTAssertEqual(refused, 0)

        let ended = LockedCounter()
        var unsettled = 0
        var busy = 0
        for round in 1...2_000 {
            _ = await GatedDeviceRead.run(
                gate: gate, timeout: 2,
                operation: { _, _ in DeviceSnapshot(status: .noDevice, message: "fixture") },
                finished: { delivered in if delivered { ended.increment() } })
            if ended.value != round { unsettled += 1 }
            if let progress = gate.acquire() { gate.release(progress) } else { busy += 1 }
        }
        XCTAssertEqual(unsettled, 0)
        XCTAssertEqual(busy, 0)
    }

    /// An observer that was refused as busy is told once when the gate is released, and only
    /// then: this is what lets the monitor follow a refused read with `onChange`.
    func testGateTellsRefusedObserverWhenReleased() {
        let gate = DeviceReadGate()
        let observer = ReleaseObserver()
        func attempt(_ observer: DeviceReadGateObserver?) -> String {
            switch gate.attempt(notifying: observer) {
            case .acquired(let progress):
                gate.release(progress)
                return "acquired"
            case .busy: return "busy"
            case .quarantined: return "quarantined"
            }
        }
        // A free gate registers nobody.
        XCTAssertEqual(attempt(observer), "acquired")
        XCTAssertEqual(observer.calls, 0)
        guard let first = gate.acquire() else {
            XCTAssertTrue(false)
            return
        }
        XCTAssertEqual(attempt(observer), "busy")
        XCTAssertEqual(attempt(observer), "busy")
        XCTAssertEqual(attempt(nil), "busy")
        XCTAssertEqual(observer.calls, 0)
        // Refused twice, told once; a second release of the same progress does nothing.
        gate.release(first)
        XCTAssertEqual(observer.calls, 1)
        gate.release(first)
        XCTAssertEqual(observer.calls, 1)
        // The next read was not in anybody's way.
        if let second = gate.acquire() { gate.release(second) }
        XCTAssertEqual(observer.calls, 1)
        // Observers are held weakly; one that is gone is skipped.
        if let third = gate.acquire() {
            do {
                let shortLived = ReleaseObserver()
                XCTAssertEqual(attempt(shortLived), "busy")
            }
            XCTAssertEqual(attempt(observer), "busy")
            gate.release(third)
        }
        XCTAssertEqual(observer.calls, 2)
        // A read that quarantined itself never gives the gate back, and a quarantined gate
        // refuses without registering: nobody is told, ever.
        if let fourth = gate.acquire() {
            XCTAssertEqual(attempt(observer), "busy")
            fourth.quarantine()
            XCTAssertEqual(attempt(observer), "quarantined")
            gate.release(fourth)
        }
        XCTAssertEqual(attempt(observer), "quarantined")
        XCTAssertEqual(observer.calls, 2)
        // Quarantined from outside while a read runs: the refused observer hears of the
        // release and its retry learns why it cannot read.
        let other = DeviceReadGate()
        if let running = other.acquire() {
            if case .busy = other.attempt(notifying: observer) {} else { XCTAssertTrue(false) }
            other.quarantine()
            other.release(running)
        }
        XCTAssertEqual(observer.calls, 3)
        if case .quarantined = other.attempt(notifying: observer) {} else { XCTAssertTrue(false) }
    }

    /// A quarantine from outside a read (the monitor's notification thread) closes the gate for
    /// good and asks a running read to stop.
    func testGateQuarantineFromOutsideARead() {
        let gate = DeviceReadGate()
        XCTAssertFalse(gate.isQuarantined)
        let running = gate.acquire()
        XCTAssertNotNil(running)
        gate.quarantine()
        XCTAssertTrue(gate.isQuarantined)
        XCTAssertEqual(running?.isCancelled, true)
        var refused = false
        if case .quarantined = gate.attempt() { refused = true }
        XCTAssertTrue(refused)
        if let running { gate.release(running) }
        XCTAssertNil(gate.acquire())
        XCTAssertTrue(gate.isQuarantined)
        // The older path, a read that quarantines itself, is reported the same way.
        let other = DeviceReadGate()
        let progress = other.acquire()
        progress?.quarantine()
        XCTAssertTrue(other.isQuarantined)
        if let progress { other.release(progress) }
        XCTAssertTrue(other.isQuarantined)
    }

    /// No device seen: wait until the hard end, exactly as before the early-stop change.
    func testScanPolicyWithoutDeviceWaitsUntilHardEnd() {
        XCTAssertTrue(DeviceScanPolicy.shouldKeepWaiting(now: 10.0, scanStart: 10.0, hardEnd: 11.5,
                                                         lastEventAt: nil, deviceCount: 0))
        XCTAssertTrue(DeviceScanPolicy.shouldKeepWaiting(now: 11.49, scanStart: 10.0, hardEnd: 11.5,
                                                         lastEventAt: nil, deviceCount: 0))
        // A device that attached and detached again leaves no device: keep waiting.
        XCTAssertTrue(DeviceScanPolicy.shouldKeepWaiting(now: 11.0, scanStart: 10.0, hardEnd: 11.5,
                                                         lastEventAt: 10.1, deviceCount: 0))
        XCTAssertFalse(DeviceScanPolicy.shouldKeepWaiting(now: 11.5, scanStart: 10.0, hardEnd: 11.5,
                                                          lastEventAt: nil, deviceCount: 0))
        XCTAssertFalse(DeviceScanPolicy.shouldKeepWaiting(now: 12.0, scanStart: 10.0, hardEnd: 11.5,
                                                          lastEventAt: nil, deviceCount: 0))
    }

    /// With a device seen, stop once the list has been quiet; the hard end still always wins.
    func testScanPolicyStopsAfterQuietPeriodWithDevice() {
        let quiet = DeviceScanPolicy.quietPeriod
        XCTAssertTrue(quiet >= 0.25 && quiet <= 0.3)
        XCTAssertTrue(DeviceScanPolicy.shouldKeepWaiting(now: 10.1, scanStart: 10.0, hardEnd: 11.5,
                                                         lastEventAt: 10.01, deviceCount: 1))
        XCTAssertFalse(DeviceScanPolicy.shouldKeepWaiting(now: 10.01 + quiet + 0.01, scanStart: 10.0, hardEnd: 11.5,
                                                          lastEventAt: 10.01, deviceCount: 1))
        // A later event (second device) restarts the quiet period.
        XCTAssertTrue(DeviceScanPolicy.shouldKeepWaiting(now: 10.5, scanStart: 10.0, hardEnd: 11.5,
                                                         lastEventAt: 10.4, deviceCount: 2))
        // An event delivered during subscribe (before scanStart) is measured from scanStart.
        XCTAssertTrue(DeviceScanPolicy.shouldKeepWaiting(now: 10.1, scanStart: 10.0, hardEnd: 11.5,
                                                         lastEventAt: 9.0, deviceCount: 1))
        XCTAssertFalse(DeviceScanPolicy.shouldKeepWaiting(now: 10.0 + quiet + 0.01, scanStart: 10.0, hardEnd: 11.5,
                                                          lastEventAt: 9.0, deviceCount: 1))
        // Hard end wins even mid-burst.
        XCTAssertFalse(DeviceScanPolicy.shouldKeepWaiting(now: 11.5, scanStart: 10.0, hardEnd: 11.5,
                                                          lastEventAt: 11.49, deviceCount: 1))
    }

    /// Wi-Fi handles are read now (the rule changed from "USB only"): interface type 1 is USB,
    /// 2 is Wi-Fi, anything else (or no symbol) is unknown and read like USB. USB comes first;
    /// Wi-Fi gets a longer diagnostics window and is not started with under 2 s left.
    func testTransportPolicyReadsWiFiAfterUSB() {
        XCTAssertEqual(DeviceTransport(interfaceType: 1), .usb)
        XCTAssertEqual(DeviceTransport(interfaceType: 2), .wifi)
        for other: Int32? in [nil, 0, 3, -1, Int32.max, Int32.min] {
            XCTAssertNil(DeviceTransport(interfaceType: other))
        }
        XCTAssertEqual(DeviceTransportPolicy.readOrder([.wifi, .usb, nil, .wifi, .usb]), [1, 2, 4, 0, 3])
        XCTAssertEqual(DeviceTransportPolicy.readOrder([.wifi]), [0])
        XCTAssertEqual(DeviceTransportPolicy.readOrder([]), [])
        XCTAssertEqual(DeviceTransportPolicy.diagnosticsWindow(transport: .usb), 1.0)
        XCTAssertEqual(DeviceTransportPolicy.diagnosticsWindow(transport: nil), 1.0)
        XCTAssertEqual(DeviceTransportPolicy.diagnosticsWindow(transport: .wifi), 2.5)
        XCTAssertTrue(DeviceTransportPolicy.startsWiFiRead(remaining: 2))
        XCTAssertTrue(DeviceTransportPolicy.startsWiFiRead(remaining: 8))
        XCTAssertFalse(DeviceTransportPolicy.startsWiFiRead(remaining: 1.9))
        XCTAssertEqual(DeviceTransportPolicy.wifiInterfaceType, 2)
    }

    /// The subscription asks for paired network devices only, and its options variant is
    /// optional: without it the plain subscription is used and readiness is unchanged.
    func testSubscriptionAsksForPairedNetworkDevicesOnly() {
        let options = MobileDeviceLibrary.subscriptionOptions as NSDictionary
        XCTAssertEqual(options.count, 1)
        XCTAssertEqual(options["NotificationOptionSearchForPairedNetworkDevices"] as? Bool, true)
        XCTAssertNil(options["NotificationOptionSearchForWiFiPairableDevices"])
        guard let fake = UnsafeMutableRawPointer(bitPattern: 0x1000) else {
            XCTAssertTrue(false)
            return
        }
        let without = MobileDeviceLibrary(paths: ["/usr/lib/libSystem.B.dylib"], resolve: { _, name in
            name == "AMDeviceNotificationSubscribeWithOptions" ? nil : fake
        })
        XCTAssertTrue(without.ready)
        XCTAssertTrue(without.subscribeWithOptions == nil)
        let with = MobileDeviceLibrary(paths: ["/usr/lib/libSystem.B.dylib"], resolve: { _, _ in fake })
        XCTAssertTrue(with.subscribeWithOptions != nil)
    }

    /// AMDeviceGetInterfaceType is optional: its absence never affects readiness.
    /// The fake addresses below are only stored, never called.
    func testInterfaceTypeSymbolIsOptional() {
        guard let fake = UnsafeMutableRawPointer(bitPattern: 0x1000) else {
            XCTAssertTrue(false)
            return
        }
        let withoutTransport = MobileDeviceLibrary(paths: ["/usr/lib/libSystem.B.dylib"], resolve: { _, name in
            name == "AMDeviceGetInterfaceType" ? nil : fake
        })
        XCTAssertTrue(withoutTransport.ready)
        XCTAssertTrue(withoutTransport.interfaceType == nil)
        let withTransport = MobileDeviceLibrary(paths: ["/usr/lib/libSystem.B.dylib"], resolve: { _, _ in fake })
        XCTAssertTrue(withTransport.ready)
        XCTAssertTrue(withTransport.interfaceType != nil)
        let onlyTransport = MobileDeviceLibrary(paths: ["/usr/lib/libSystem.B.dylib"], resolve: { _, name in
            name == "AMDeviceGetInterfaceType" ? fake : nil
        })
        XCTAssertFalse(onlyTransport.ready)
    }
}

private final class ProgressBox: @unchecked Sendable {
    private let lock = NSLock()
    private var progress: DeviceReadProgress?
    var value: DeviceReadProgress? { lock.lock(); defer { lock.unlock() }; return progress }
    func set(_ progress: DeviceReadProgress) { lock.lock(); self.progress = progress; lock.unlock() }
}

private final class ReleaseObserver: DeviceReadGateObserver, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var calls: Int { lock.lock(); defer { lock.unlock() }; return count }
    func gateWasReleased() { lock.lock(); count += 1; lock.unlock() }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    func increment() { lock.lock(); count += 1; lock.unlock() }
}
