import Foundation
import Combine
import SystemCore

// When delta reads are taken: the early reads after a baseline reset and the minimum distance
// between two reads of the System tab.
// The model and sampler checks run against real timers with fake readers; apart from "before
// the first regular tick" they only assert lower bounds, so a slow or busy machine cannot
// fail them.

func runReadSchedulePolicyChecks(_ check: (Bool, String) -> Void) {
    // Early reads after a baseline reset: the warm-up, then one that replaces its number.
    check(SamplingPolicy.minimumDeltaWindow == 0.25 && SamplingPolicy.settledReadDelay == 1, "early read constants")
    for interval: TimeInterval in [2, 3, 5, 6] {
        let delays = SamplingPolicy.earlyReadDelays(interval: interval)
        check(delays == [0.25, 1], "two early reads before the first tick at \(interval) s")
        check(SamplingPolicy.warmUpDelay(interval: interval) == delays.first, "the warm-up is the first early read at \(interval) s")
        // Every delta is measured over at least the minimum window, the first tick's included.
        let reads = [0] + delays + [interval]
        check(zip(reads, reads.dropFirst()).allSatisfy { $1 - $0 >= SamplingPolicy.minimumDeltaWindow },
              "consecutive reads are at least the minimum window apart at \(interval) s")
    }
    check(SamplingPolicy.earlyReadDelays(interval: 1) == [0.25], "no settled read when the first tick comes as early")
    check(SamplingPolicy.earlyReadDelays(interval: 0.25).isEmpty && SamplingPolicy.earlyReadDelays(interval: 0.1).isEmpty,
          "no early reads when the interval is already that short")
    check(SamplingPolicy.earlyReadDelays(interval: nil).isEmpty, "no early reads without sampling")

    // Distance between two reads of one baseline.
    check(SamplingPolicy.delayBeforeRead(sinceLastRead: nil) == 0, "the first read after a reset never waits")
    check(SamplingPolicy.delayBeforeRead(sinceLastRead: 0) == 0.25, "a read right after another waits the whole window")
    check(abs(SamplingPolicy.delayBeforeRead(sinceLastRead: 0.1) - 0.15) < 1e-9, "a read inside the window waits for the rest of it")
    check(SamplingPolicy.delayBeforeRead(sinceLastRead: 0.25) == 0 && SamplingPolicy.delayBeforeRead(sinceLastRead: 2) == 0,
          "a read after the window is taken at once")
    check(SamplingPolicy.delayBeforeRead(sinceLastRead: -3) == 0.25, "a clock that went backwards never waits longer than the window")
}

/// The System tab's reads against a fake reader whose first read is slow.
@MainActor
func runSystemReadScheduleChecks(_ check: (Bool, String) -> Void) {
    let window = SamplingPolicy.minimumDeltaWindow
    /// How long the next reads take; reads beyond the list return at once.
    let slowReads = Locked<[TimeInterval]>([0.3])
    /// When each read returned (system uptime).
    let returned = Locked<[TimeInterval]>([])
    let readOnMainThread = Locked(false)
    let monitor = MonitorModel(systemRead: {
        if Thread.isMainThread { readOnMainThread.update { $0 = true } }
        let delay = slowReads.update { delays -> TimeInterval in delays.isEmpty ? 0 : delays.removeFirst() }
        if delay > 0 { Thread.sleep(forTimeInterval: delay) }
        let count = returned.update { times -> Int in
            times.append(ProcessInfo.processInfo.systemUptime)
            return times.count
        }
        // The snapshot's timestamp is the read's number. Reads 1 and 6 are the first ones after
        // a baseline reset in the script below, so they have no deltas.
        return makeSystemSnapshot(at: Double(count), usage: count == 1 || count == 6 ? nil : Double(count))
    }, processRead: { emptyProcesses() }, usesDeviceMonitor: false)
    var published: [Double] = []
    let observer = monitor.systemStore.$snapshot.dropFirst().sink { snapshot in
        if let snapshot { published.append(snapshot.timestamp.timeIntervalSince1970) }
    }
    guard let interval = SamplingPolicy.systemInterval(panelVisible: true, page: .system, isSleeping: false,
                                                       lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled) else {
        check(false, "the System tab of a visible panel is sampled")
        return
    }

    // A first read that is still running when the warm-up would be due at 0.25 s after the
    // start: the warm-up must wait for it and then keep its distance.
    let started = ProcessInfo.processInfo.systemUptime
    monitor.updateVisibility(true)
    check(monitor.isSampling && monitor.systemReadCount == 0, "sampling starts without blocking for the first read")
    check(pumpMainRunLoop { monitor.systemReadCount >= 2 }, "the first read and the warm-up read arrive")
    // Manual refreshes right after a read: folded into one read, taken when the window has passed.
    monitor.refreshSystem()
    monitor.refreshSystem()
    monitor.refreshSystem()
    check(monitor.systemReadCount == 2, "a refresh inside the window is not read at once")
    check(pumpMainRunLoop { monitor.systemReadCount >= 4 }, "the deferred refresh and the settled read arrive")
    var times = returned.get()
    if times.count >= 4 {
        check(times[0] - started >= 0.3, "the first read was slow")
        check(times[1] - times[0] >= window, "the warm-up read keeps its distance from a slow first read")
        check(times[2] - times[1] >= window, "a refresh requested right after a read waits for the window")
        // The settled read is timed by a run loop timer, the others by the spacing rule itself;
        // 5 ms for the difference between the two clocks. An unfolded refresh would be 0.25 s early.
        check(times[3] - times[0] >= SamplingPolicy.settledReadDelay - 0.005,
              "three refreshes gave one read: the fourth read is the settled one, counted from the first")
        check(times[3] - started < interval, "both early reads precede the first regular tick")
    } else {
        check(false, "four reads were recorded")
    }
    check(published == [1, 2, 3, 4], "every read of the session is published, in order")
    check(monitor.system?.cpu?.usagePercent == 4 && monitor.systemStore.carried == .none, "the store holds the latest measurement")

    // Restarted twice in a row: the read of the abandoned session is discarded, the next one
    // follows without waiting for a window (its baseline was reset), and it is a first snapshot.
    slowReads.update { $0 = [0.3] }
    monitor.updateVisibility(true)
    monitor.updateVisibility(true)
    check(pumpMainRunLoop { monitor.systemReadCount >= 6 }, "the read after a restart arrives")
    check(published == [1, 2, 3, 4, 6], "a read from before the restart is not published")
    check(monitor.systemStore.carried.cpuUsagePercent == 4, "the restarted session shows the earlier value until its warm-up")

    // Closed while the new session's early reads are still due: none of them runs.
    monitor.stop()
    let readsAtStop = returned.get().count
    pumpMainRunLoop(timeout: window + 0.25) { false }
    times = returned.get()
    check(readsAtStop == 6 && times.count == readsAtStop && monitor.systemReadCount == readsAtStop && !monitor.isSampling,
          "no early, deferred or regular read after the panel closes")
    check(published.count == 5, "nothing is published after the panel closes")
    check(!readOnMainThread.get(), "the system reader is never called on the main thread")
    observer.cancel()
}

/// The menu bar sampler's early reads: the number measured over the app's own launch is
/// replaced before the first regular tick.
@MainActor
func runLoadSamplerEarlyReadChecks(_ check: (Bool, String) -> Void) {
    let returned = Locked<[TimeInterval]>([])
    let sampler = LoadSampler(read: {
        let count = returned.update { times -> Int in
            times.append(ProcessInfo.processInfo.systemUptime)
            return times.count
        }
        // No percentage on the first read, the launch burst in the warm-up window, then the real load.
        let usage: Double? = count == 1 ? nil : (count == 2 ? 19 : 2)
        return SystemLoadSample(timestamp: Date(), cpuUsagePercent: usage, memoryUsedBytes: 500, memoryTotalBytes: 1000)
    })
    var delivered: [Int?] = []
    let observer = sampler.$reading.dropFirst().compactMap { $0 }.sink { reading in
        delivered.append(reading.cpuPercent)
    }
    let started = ProcessInfo.processInfo.systemUptime
    sampler.update(metric: .cpu)
    guard let interval = sampler.interval else {
        check(false, "the CPU metric is sampled")
        return
    }
    check(pumpMainRunLoop { delivered.count >= 3 }, "the first read and both early reads are delivered")
    let times = returned.get()
    // Scheduled on the reader's queue from the first read; 5 ms for the clock read in between.
    if times.count >= 3 {
        check(times[1] - times[0] >= SamplingPolicy.minimumDeltaWindow - 0.005, "the warm-up read comes a quarter second after the first")
        check(times[2] - times[0] >= SamplingPolicy.settledReadDelay - 0.005, "a second early read is scheduled after a reset")
        check(times[2] - started < interval, "and precedes the first regular tick")
    } else {
        check(false, "three reads were recorded")
    }
    check(Array(delivered.prefix(3)) == [nil, 19, 2], "placeholder, the launch-window value, then the settled value")
    sampler.stop()
    observer.cancel()
}

/// A tick that also reads the process list publishes the processes and the system snapshot in
/// the same main-thread turn, so the panel updates once for both.
@MainActor
func runJoinedProcessPublishChecks(_ check: (Bool, String) -> Void) {
    /// Counts main-thread turns: events marked in the same turn get the same number.
    @MainActor final class TurnCounter {
        var turn = 0
        var pending = false
        func mark() -> Int {
            if !pending {
                pending = true
                DispatchQueue.main.async { MainActor.assumeIsolated { self.turn += 1; self.pending = false } }
            }
            return turn
        }
    }
    let processReadOnMainThread = Locked(false)
    let monitor = MonitorModel(systemRead: { makeSystemSnapshot(at: 1, usage: 1) }, processRead: {
        if Thread.isMainThread { processReadOnMainThread.update { $0 = true } }
        return emptyProcesses()
    }, usesDeviceMonitor: false)
    let counter = TurnCounter()
    var systemTurns: [Int] = []
    var processTurns: [Int] = []
    let systemObserver = monitor.systemStore.$snapshot.dropFirst().sink { _ in systemTurns.append(counter.mark()) }
    let processObserver = monitor.processStore.$snapshot.dropFirst().sink { _ in processTurns.append(counter.mark()) }
    monitor.select(.memory)
    monitor.updateVisibility(true)
    // The session's first sweep (memory only) and the settled early read's sweep, at 1 s.
    check(pumpMainRunLoop { processTurns.count >= 2 }, "the first and the settled process reads arrive")
    check(processTurns.count >= 2 && systemTurns.contains(processTurns[1]),
          "the settled read publishes the processes and the system snapshot in one turn")
    pumpMainRunLoop(timeout: SamplingPolicy.minimumDeltaWindow + 0.1) { false }
    let before = processTurns.count
    monitor.refreshVisiblePage()
    check(pumpMainRunLoop { processTurns.count > before }, "⌘R on the Memory tab reads the processes")
    check(processTurns.last.map { systemTurns.contains($0) } == true, "⌘R publishes both in one turn")
    check(!processReadOnMainThread.get(), "a joined sweep never runs on the main thread")
    monitor.stop()
    let published = processTurns.count
    pumpMainRunLoop(timeout: 0.2) { false }
    check(processTurns.count == published && !monitor.isSamplingProcesses, "nothing is swept after the panel closes")
    systemObserver.cancel()
    processObserver.cancel()
}

/// The Wi-Fi link and temperature read that a System tick joins to its system read: one read
/// at a time, run off the main thread, published only while its tab is wanted.
@MainActor
func runJoinedLinkChecks(_ check: (Bool, String) -> Void) {
    let onMainThread = Locked(false)
    let reads = Locked(0)
    let sources = ExtraSources(host: { PreviewFixtures.host },
                               wifi: {
                                   if Thread.isMainThread { onMainThread.update { $0 = true } }
                                   reads.update { $0 += 1 }
                                   return PreviewFixtures.wifi
                               },
                               temperatures: { PreviewFixtures.temperatures },
                               accessories: { PreviewFixtures.accessories })
    let store = ExtrasStore()
    let sampler = ExtrasSampler(store: store, sources: sources)
    guard let first = sampler.beginJoinedLink(wifi: true) else {
        check(false, "a joined link read starts when none is running")
        return
    }
    check(sampler.beginJoinedLink(wifi: true) == nil, "a second link read does not start while one runs")
    check(sampler.lastLinkReadAt != nil, "a joined read counts for the link cadence when it starts")
    let result = Locked<JoinedLinkResult?>(nil)
    DispatchQueue.global(qos: .utility).async { result.update { $0 = first.run() } }
    check(pumpMainRunLoop { result.get() != nil }, "the joined read runs on the calling queue")
    if let value = result.get() {
        sampler.finishJoinedLink(first, result: value, isWanted: false)
        check(store.readings.wifi == nil && store.readings.temperatures == nil && sampler.linkReadCount == 1,
              "a result for a hidden tab is counted and dropped")
    }
    guard let second = sampler.beginJoinedLink(wifi: true) else {
        check(false, "the next link read starts after the first finished")
        return
    }
    result.update { $0 = nil }
    DispatchQueue.global(qos: .utility).async { result.update { $0 = second.run() } }
    check(pumpMainRunLoop { result.get() != nil }, "the second joined read runs")
    if let value = result.get() {
        sampler.finishJoinedLink(second, result: value, isWanted: true)
        check(store.readings.wifi != nil && store.readings.temperatures != nil, "a wanted result is published")
    }
    check(reads.get() == 2 && !onMainThread.get(), "each joined read reads once, never on the main thread")
}
