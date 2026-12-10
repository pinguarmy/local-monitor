import Foundation
import Combine
import SystemCore

// The menu bar sampler reads on its own queue and wakes the main thread only for the first
// read of a session and for a read that changes the displayed (quantised) reading.

@MainActor
func runLoadSamplerDeliveryChecks(_ check: (Bool, String) -> Void) {
    // Memory percentages the fake reader returns, one per read; the last one repeats.
    let feed: [Double] = [60.2, 60.4, 60.4, 61.0, 61.3, 59.6]
    let index = Locked(0)
    let readOnMainThread = Locked(false)
    let sampler = LoadSampler(read: {
        if Thread.isMainThread { readOnMainThread.update { $0 = true } }
        let position = index.update { value -> Int in value += 1; return value - 1 }
        let percent = feed[min(position, feed.count - 1)]
        return SystemLoadSample(timestamp: Date(), cpuUsagePercent: nil,
                                memoryUsedBytes: UInt64((percent * 10).rounded()), memoryTotalBytes: 1000)
    })
    var delivered: [Int?] = []
    // Deliveries only: a cleared reading (metric change, stop) is not a read.
    let observer = sampler.$reading.dropFirst().compactMap { $0 }.sink { reading in
        delivered.append(reading.memoryPercent)
    }
    sampler.update(metric: .memory)
    check(sampler.isRunning && sampler.reading == nil, "sampling starts without blocking for the first read")
    check(pumpMainRunLoop { sampler.reading != nil } && delivered == [60], "the first read of a session is delivered")
    // Step through the rest of the feed (the warm-up read takes one step by itself).
    for _ in feed { sampler.readNow() }
    check(pumpMainRunLoop { sampler.readCount >= feed.count + 1 && delivered.count >= 3 }, "all reads were taken")
    pumpMainRunLoop(timeout: 0.1) { false }
    check(delivered == [60, 61, 60], "only a change of the displayed percent reaches the main thread")
    check(sampler.readCount > delivered.count, "reads that change nothing are counted but not published")
    check(sampler.reading == MenuBarReading(memoryPercent: 60), "the published reading is the latest displayed value")
    check(!readOnMainThread.get(), "the reader is never called on the main thread")

    // A metric change starts a new plan: its first read is delivered even if the number is unchanged.
    let before = delivered.count
    sampler.update(metric: .cpu)
    check(pumpMainRunLoop { delivered.count > before }, "the first read after a metric change is delivered")
    let readsAfterSwitch = sampler.readCount
    sampler.readNow()
    sampler.readNow()
    check(pumpMainRunLoop { sampler.readCount >= readsAfterSwitch + 2 }, "reads continue in the new mode")
    pumpMainRunLoop(timeout: 0.1) { false }
    check(delivered.count == before + 1, "an unchanged placeholder is not delivered again")

    // Leaving a sampling metric clears the value at once; nothing arrives afterwards.
    sampler.update(metric: .battery)
    check(!sampler.isRunning && sampler.reading == nil, "battery mode stops sampling and clears the sample")
    let readsWhenStopped = sampler.readCount
    sampler.readNow()
    pumpMainRunLoop(timeout: 0.15) { false }
    check(sampler.reading == nil && sampler.readCount == readsWhenStopped, "no reads while sampling is off")
    sampler.stop()
    observer.cancel()
}

/// Each style reads with its own reader and no other: the load reader for CPU and memory, the
/// per-core reader for the core bars, the interface rate reader for network, and nothing at
/// all for battery and icon only.
@MainActor
func runLoadSamplerReaderRoutingChecks(_ check: (Bool, String) -> Void) {
    let loads = Locked(0)
    let coreReads = Locked(0)
    let rateReads = Locked(0)
    let sampler = LoadSampler(read: {
        loads.update { $0 += 1 }
        return SystemLoadSample(timestamp: Date(), cpuUsagePercent: 12, memoryUsedBytes: 500, memoryTotalBytes: 1000)
    }, readCores: {
        coreReads.update { $0 += 1 }
        return PerCoreLoadSample(timestamp: Date(), usagePercent: 40,
                                 cores: [CPUCoreStats(index: 0, kind: .performance, usagePercent: 40)],
                                 performanceCoreCount: 1, efficiencyCoreCount: 0)
    }, readRates: {
        rateReads.update { $0 += 1 }
        return InterfaceRateSample(timestamp: Date(), downloadBytesPerSecond: 2048, uploadBytesPerSecond: 1024,
                                   intervalSeconds: 3, interfaces: [])
    })
    func counts() -> [Int] { [loads.get(), coreReads.get(), rateReads.get()] }
    for metric in [MenuBarMetric.battery, .iconOnly] {
        sampler.update(metric: metric)
        sampler.readNow()
        pumpMainRunLoop(timeout: 0.1) { false }
        check(!sampler.isRunning && counts() == [0, 0, 0], "\(metric.rawValue) reads nothing")
    }
    sampler.update(metric: .cores)
    check(pumpMainRunLoop { sampler.reading?.graphic != nil }, "core bars are delivered from the per-core reader")
    check(loads.get() == 0 && rateReads.get() == 0 && coreReads.get() > 0, "core bars read only the per-core reader")
    if case .cores? = sampler.reading?.graphic {} else { check(false, "the core style shows core bars") }
    let coresDone = counts()
    sampler.update(metric: .network)
    check(pumpMainRunLoop { sampler.reading?.network != nil }, "network is delivered from the interface rate reader")
    check(sampler.reading?.network?.download?.text == "2.0 K", "network shows the reader's rates")
    check(loads.get() == 0 && coreReads.get() == coresDone[1] && rateReads.get() > 0, "network reads only the rate reader")
    sampler.update(metric: .iconOnly)
    let stopped = counts()
    sampler.readNow()
    pumpMainRunLoop(timeout: 0.1) { false }
    check(counts() == stopped && sampler.reading == nil, "icon only after network reads nothing more")
    sampler.stop()
}
