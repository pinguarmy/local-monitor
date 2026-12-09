import Foundation
import Combine
import BatteryCore

// Reads that left the main thread: the Mac battery after its first read, and every call to the
// login item service. A refresh must return at once and publish its result later, in order.

private struct RefusedError: Error {}

/// The fake login item service's state: the registration, a log of calls and a failure switch.
private struct FakeLoginItem {
    var enabled = false
    var refusesChanges = false
    var calls: [String] = []
    var calledOnMainThread = false
}

@MainActor
func runBackgroundReadChecks(_ check: (Bool, String) -> Void) {
    // Battery: the first read is synchronous, later reads happen off the main thread.
    let reads = Locked(0)
    let readOnMainThread = Locked<[Bool]>([])
    let model = BatteryModel(read: {
        readOnMainThread.update { $0.append(Thread.isMainThread) }
        let count = reads.update { value -> Int in value += 1; return value }
        return BatterySnapshot(isPresent: true, percentage: count, powerSource: "AC Power", isCharging: false)
    }, readsInBackground: true)
    check(reads.get() == 1 && model.snapshot.percentage == 1 && model.readCount == 1 && !model.isRefreshing,
          "the first battery read is available at once")
    model.refresh()
    check(model.readCount == 2 && model.snapshot.percentage == 1 && model.isRefreshing,
          "a background refresh is counted when requested and does not block for the result")
    model.refresh()
    model.refresh()
    check(model.readCount == 2, "refreshes during a read are folded into one follow-up read")
    check(pumpMainRunLoop { !model.isRefreshing }, "background battery reads finish")
    check(reads.get() == 3 && model.readCount == 3 && model.snapshot.percentage == 3,
          "one read plus one follow-up, and the newest result is published")
    check(readOnMainThread.get() == [true, false, false], "only the initial read runs on the main thread")
    var published = 0
    let observer = model.$snapshot.dropFirst().sink { _ in published += 1 }
    model.refresh()
    check(pumpMainRunLoop { !model.isRefreshing } && published == 1 && model.snapshot.percentage == 4,
          "each background read publishes once")
    observer.cancel()

    // Without background reads (previews, tests) a refresh is synchronous.
    var synchronousReads = 0
    let synchronous = BatteryModel(read: {
        synchronousReads += 1
        return BatterySnapshot(isPresent: true, percentage: synchronousReads)
    })
    synchronous.refresh()
    check(synchronousReads == 2 && synchronous.snapshot.percentage == 2 && synchronous.readCount == 2 && !synchronous.isRefreshing,
          "a model without a queue refreshes synchronously")

    // Launch at Login: every service call happens off the main thread, in order.
    let fake = Locked(FakeLoginItem())
    let service = LoginItemService(
        isEnabled: {
            fake.update { state in
                state.calls.append("status")
                if Thread.isMainThread { state.calledOnMainThread = true }
                return state.enabled
            }
        },
        setEnabled: { enabled in
            let refused = fake.update { state -> Bool in
                state.calls.append(enabled ? "register" : "unregister")
                if Thread.isMainThread { state.calledOnMainThread = true }
                if !state.refusesChanges { state.enabled = enabled }
                return state.refusesChanges
            }
            if refused { throw RefusedError() }
        })
    let login = LaunchAtLogin(bundleIdentifier: "local.monitor.tests", service: service)
    check(login.isSupported && !login.isEnabled && login.pendingOperations == 1,
          "the launch status query is issued without waiting for it")
    check(pumpMainRunLoop { login.pendingOperations == 0 } && !login.isEnabled && fake.get().calls == ["status"],
          "initial status arrives")
    login.setEnabled(true)
    check(!login.isEnabled, "the toggle returns before the service answers")
    check(pumpMainRunLoop { login.pendingOperations == 0 } && login.isEnabled, "registration is published")
    check(fake.get().calls == ["status", "register", "status"], "a change is followed by a status read")
    var enabledChanges = 0
    let loginObserver = login.$isEnabled.dropFirst().sink { _ in enabledChanges += 1 }
    login.reload()
    check(pumpMainRunLoop { login.pendingOperations == 0 } && enabledChanges == 0,
          "an unchanged status is not published again")
    // Changed behind the app's back (System Settings): reload picks it up.
    fake.update { $0.enabled = false }
    login.reload()
    check(pumpMainRunLoop { login.pendingOperations == 0 } && !login.isEnabled && enabledChanges == 1,
          "reload follows a change made elsewhere")
    // A refused change leaves the real status showing.
    fake.update { $0.refusesChanges = true }
    login.wantsEnabled = true
    check(pumpMainRunLoop { login.pendingOperations == 0 } && !login.isEnabled && !login.wantsEnabled,
          "a refused registration keeps the real status")
    // Requests keep their order.
    fake.update { $0.refusesChanges = false; $0.calls = [] }
    login.setEnabled(true)
    login.setEnabled(false)
    login.setEnabled(true)
    check(pumpMainRunLoop { login.pendingOperations == 0 } && login.isEnabled
            && fake.get().calls == ["register", "status", "unregister", "status", "register", "status"],
          "queued changes run in the order they were requested")
    check(!fake.get().calledOnMainThread, "the login item service is never called on the main thread")
    loginObserver.cancel()

    // Unsupported (no bundle identifier): the service is never called.
    let untouched = Locked(0)
    let unsupported = LaunchAtLogin(bundleIdentifier: nil, service: LoginItemService(
        isEnabled: { untouched.update { $0 += 1 }; return true },
        setEnabled: { _ in untouched.update { $0 += 1 } }))
    unsupported.reload()
    unsupported.setEnabled(true)
    check(unsupported.pendingOperations == 0 && !unsupported.isEnabled && untouched.get() == 0,
          "without a bundle identifier nothing is queued or called")
}
