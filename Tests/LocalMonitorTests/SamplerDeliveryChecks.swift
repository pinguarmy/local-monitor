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
