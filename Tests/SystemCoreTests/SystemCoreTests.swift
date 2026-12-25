import Foundation
import Darwin
@testable import SystemCore
#if !SYSTEM_STANDALONE
import XCTest
#endif

final class SystemCoreTests: XCTestCase {
    // MARK: CPU

    func testCPUNeedsTwoSamplesAndCountsNiceAsBusy() {
        let first = CPUTicks(user: 10, system: 20, idle: 30, nice: 40)
        let second = CPUTicks(user: 20, system: 30, idle: 100, nice: 50)
        XCTAssertNil(first.utilization(since: nil))
        XCTAssertEqual(second.utilization(since: first)!, 30, accuracy: 0.0001)
        XCTAssertNil(first.utilization(since: first))
    }

    func testCPUTickWrapIsExactAndImplausibleDeltasAreRejected() {
        // 32-bit counters wrap: UInt32.max -> 4 is five ticks, not a reset.
        let previous = CPUTicks(user: UInt32.max, system: 100, idle: 100, nice: 0)
        let wrapped = CPUTicks(user: 4, system: 110, idle: 110, nice: 0)
        XCTAssertEqual(wrapped.utilization(since: previous)!, 60, accuracy: 0.0001)
        XCTAssertEqual(wrapped.utilization(since: previous, maximumTotalTicks: 25)!, 60, accuracy: 0.0001)
        let idle = CPUTicks(user: 4, system: 110, idle: 210, nice: 0)
        XCTAssertEqual(idle.utilization(since: wrapped)!, 0, accuracy: 0)
        let busy = CPUTicks(user: 104, system: 110, idle: 210, nice: 0)
        XCTAssertEqual(busy.utilization(since: idle)!, 100, accuracy: 0)
        // A counter that really stepped back reads as about four billion ticks: over the bound, no value.
        let steppedBack = CPUTicks(user: 104, system: 110, idle: 200, nice: 0)
        XCTAssertNil(steppedBack.utilization(since: busy, maximumTotalTicks: 1_000))
        XCTAssertNil(wrapped.utilization(since: previous, maximumTotalTicks: 24))
        // Per-core counters add up with the same wrap as the kernel's host-wide counters.
        let sum = CPUTicks.aggregate([CPUTicks(user: UInt32.max, system: 1, idle: 2, nice: 3), CPUTicks(user: 2, system: 1, idle: 2, nice: 3)])
        XCTAssertEqual(sum, CPUTicks(user: 1, system: 2, idle: 4, nice: 6))
    }

    func testMaximumTicksBoundScalesWithIntervalAndCores() {
        // Nominal 100 ticks per second and core; the bound is twice that plus a second of slack.
        XCTAssertEqual(SystemMetrics.maximumTicks(elapsed: 2, cores: 8), 4_000)
        XCTAssertEqual(SystemMetrics.maximumTicks(elapsed: 0.1, cores: 1), 120)
        XCTAssertEqual(SystemMetrics.maximumTicks(elapsed: -5, cores: 0), 100)
        XCTAssertEqual(SystemMetrics.maximumTicks(elapsed: 1e12, cores: 64), UInt64(UInt32.max))
    }

    func testMinimumIntervalHoldsTheBaseline() {
        XCTAssertEqual(SystemReader.minimumDeltaInterval, 0.1, accuracy: 0)
        XCTAssertEqual(SystemMetrics.deltaWindow(now: 5, baseline: nil), .establish)
        XCTAssertEqual(SystemMetrics.deltaWindow(now: 0.05, baseline: 0), .hold)
        XCTAssertEqual(SystemMetrics.deltaWindow(now: 7, baseline: 7), .hold)
        XCTAssertEqual(SystemMetrics.deltaWindow(now: 0.1, baseline: 0), .measure(0.1))
        XCTAssertEqual(SystemMetrics.deltaWindow(now: 12, baseline: 10), .measure(2))
        // A clock that went backwards or is not a number starts over.
        for now in [9, Double.nan, Double.infinity] {
            XCTAssertEqual(SystemMetrics.deltaWindow(now: now, baseline: 10), .establish)
        }
        XCTAssertEqual(SystemMetrics.deltaWindow(now: 10, baseline: Double.nan), .establish)
        XCTAssertFalse(DeltaWindow.hold.replacesBaseline)
        XCTAssertTrue(DeltaWindow.establish.replacesBaseline)
        XCTAssertTrue(DeltaWindow.measure(1).replacesBaseline)
        XCTAssertNil(DeltaWindow.hold.elapsed)
        XCTAssertNil(DeltaWindow.establish.elapsed)
        XCTAssertEqual(DeltaWindow.measure(1.5).elapsed, 1.5)
    }

    func testPerCoreRowsCarryKindsAndUsage() {
        let before = [CPUTicks(user: 0, system: 0, idle: 0, nice: 0), CPUTicks(user: 10, system: 0, idle: 10, nice: 0)]
        let after = [CPUTicks(user: 10, system: 0, idle: 30, nice: 0), CPUTicks(user: 10, system: 0, idle: 10, nice: 0)]
        let rows = SystemMetrics.cores(current: after, previous: before, kinds: [.efficiency, .performance], maximumTicksPerCore: 1_000)
        XCTAssertEqual(rows.map { $0.index }, [0, 1])
        XCTAssertEqual(rows.map { $0.kind }, [.efficiency, .performance])
        XCTAssertEqual(rows[0].usagePercent!, 25, accuracy: 0.0001)
        // A core whose counters did not move has no percentage of its own.
        XCTAssertNil(rows[1].usagePercent)
        // No baseline, a baseline of another length, or kinds of another length: still one row per core.
        let first = SystemMetrics.cores(current: after, previous: nil, kinds: nil, maximumTicksPerCore: nil)
        XCTAssertEqual(first.map { $0.kind }, [.unknown, .unknown])
        XCTAssertNil(first[0].usagePercent)
        let mismatched = SystemMetrics.cores(current: after, previous: [before[0]], kinds: [.performance], maximumTicksPerCore: nil)
        XCTAssertEqual(mismatched.count, 2)
        XCTAssertEqual(mismatched[0].kind, .unknown)
        XCTAssertNil(mismatched[0].usagePercent)
    }

    func testCoreKindsComeFromDeviceTreeValuesOrPerformanceLevels() {
        let (p, m, e) = (UInt8(ascii: "P"), UInt8(ascii: "M"), UInt8(ascii: "E"))
        XCTAssertEqual(SystemMetrics.clusterLetter(Data([0x50, 0])), p)
        XCTAssertEqual(SystemMetrics.clusterLetter("M"), m)
        XCTAssertNil(SystemMetrics.clusterLetter(Data()))
        XCTAssertNil(SystemMetrics.clusterLetter("1"))
        XCTAssertNil(SystemMetrics.clusterLetter(1))
        XCTAssertNil(SystemMetrics.clusterLetter(nil))
        // The levels' names decide the kinds; without two known names they are P and E.
        XCTAssertEqual(CPUCoreKind.ofLevels(names: ["Super", "Performance"]), [.superCore, .performance])
        XCTAssertEqual(CPUCoreKind.ofLevels(names: ["Super", "Efficiency"]), [.superCore, .efficiency])
        XCTAssertEqual(CPUCoreKind.ofLevels(names: ["Performance", "Efficiency"]), [.performance, .efficiency])
        XCTAssertEqual(CPUCoreKind.ofLevels(names: [nil, "Performance"]), [.performance, .efficiency])
        XCTAssertEqual(CPUCoreKind.ofLevels(names: ["Performance", "Performance"]), [.performance, .efficiency])
        func clusters(_ letters: [UInt8]) -> [(index: Int, cluster: UInt8)] { letters.enumerated().map { ($0.offset, $0.element) } }
        // M5 Pro: five "P" CPUs are the super cores, ten "M" ones the performance cores.
        let m5Pro = SystemMetrics.coreKinds(clusters: clusters([m, m, m, m, m, m, m, m, m, m, p, p, p, p, p]), performanceLevelCPUs: [5, 10],
                                            levelKinds: [.superCore, .performance], logicalCount: 15)
        XCTAssertEqual(m5Pro?.filter { $0 == .superCore }.count, 5)
        XCTAssertEqual(m5Pro?.first, .performance)
        XCTAssertEqual(m5Pro?.last, .superCore)
        XCTAssertEqual(SystemMetrics.superCoreCount(m5Pro), 5)
        XCTAssertNil(SystemMetrics.superCoreCount([.performance, .efficiency]))
        // As many of each: from fast to slow. An M2, and an M5 with as many of both.
        XCTAssertEqual(SystemMetrics.coreKinds(clusters: clusters([e, p]), performanceLevelCPUs: [1, 1],
                                               levelKinds: [.performance, .efficiency], logicalCount: 2), [.efficiency, .performance])
        XCTAssertEqual(SystemMetrics.coreKinds(clusters: clusters([m, p]), performanceLevelCPUs: [1, 1],
                                               levelKinds: [.superCore, .performance], logicalCount: 2), [.performance, .superCore])
        // No levels: P and E stand for themselves, any other letter is unknown.
        XCTAssertEqual(SystemMetrics.coreKinds(clusters: clusters([e, p]), performanceLevelCPUs: [],
                                               levelKinds: [.performance, .efficiency], logicalCount: 2), [.efficiency, .performance])
        XCTAssertNil(SystemMetrics.coreKinds(clusters: clusters([m, p]), performanceLevelCPUs: [],
                                             levelKinds: [.performance, .efficiency], logicalCount: 2))
        XCTAssertNil(SystemMetrics.coreKinds(clusters: clusters([m, p, p]), performanceLevelCPUs: [2, 2],
                                             levelKinds: [.superCore, .performance], logicalCount: 3))
        XCTAssertEqual(SystemMetrics.cpuIndex(5), 5)
        XCTAssertEqual(SystemMetrics.cpuIndex(Data([7, 0, 0, 0])), 7)
        XCTAssertNil(SystemMetrics.cpuIndex(true))
        XCTAssertNil(SystemMetrics.cpuIndex(-1))
        XCTAssertNil(SystemMetrics.cpuIndex("3"))
        // Entries may arrive in any order but must name every CPU number exactly once.
        let entries: [(index: Int, kind: CPUCoreKind)] = [(2, .performance), (0, .efficiency), (1, .efficiency), (3, .performance)]
        XCTAssertEqual(SystemMetrics.coreKinds(entries: entries, logicalCount: 4), [.efficiency, .efficiency, .performance, .performance])
        XCTAssertNil(SystemMetrics.coreKinds(entries: Array(entries.dropLast()), logicalCount: 4))
        XCTAssertNil(SystemMetrics.coreKinds(entries: entries, logicalCount: 8))
        XCTAssertNil(SystemMetrics.coreKinds(entries: [(0, .efficiency), (0, .performance)], logicalCount: 2))
        XCTAssertNil(SystemMetrics.coreKinds(entries: [(0, .efficiency), (2, .performance)], logicalCount: 2))
        XCTAssertNil(SystemMetrics.coreKinds(entries: [], logicalCount: 0))
        // Fallback: level 0 is the fast one and owns the highest CPU numbers.
        XCTAssertEqual(SystemMetrics.coreKinds(performanceLevelCPUs: [2, 1], logicalCount: 3), [.efficiency, .performance, .performance])
        // Intel (no levels, or one level), three levels, or counts that do not add up: unknown.
        for levels in [[], [8], [4, 4, 2], [4, 3]] {
            XCTAssertNil(SystemMetrics.coreKinds(performanceLevelCPUs: levels, logicalCount: 8))
        }
    }

    // MARK: Memory

    func testMemoryFormulaDoesNotDoubleCountFileCacheOrSpeculativePages() {
        let memory = SystemMetrics.memory(totalBytes: 1_000_000, pageSize: 1000, internalPages: 200, purgeablePages: 20, wiredPages: 100, compressorPages: 50, swapUsedBytes: 0, pressure: .warning)
        XCTAssertEqual(memory.usedBytes, 330_000)
        XCTAssertEqual(memory.availableBytes, 670_000)
        XCTAssertEqual(memory.compressedBytes, 50_000)
        XCTAssertEqual(memory.swapUsedBytes, 0)
        XCTAssertEqual(memory.pressure, .warning)
    }

    func testMemoryCountersAreClampedWithoutOverflow() {
        let memory = SystemMetrics.memory(totalBytes: 100, pageSize: UInt64.max, internalPages: 0, purgeablePages: 10, wiredPages: UInt64.max, compressorPages: UInt64.max, swapUsedBytes: nil, pressure: .unknown)
        XCTAssertEqual(memory.usedBytes, 100)
        XCTAssertEqual(memory.availableBytes, 0)
        XCTAssertEqual(memory.compressedBytes, 100)
        XCTAssertNil(memory.swapUsedBytes)
        let empty = SystemMetrics.memory(totalBytes: 100, pageSize: 1, internalPages: 10, purgeablePages: 20, wiredPages: 0, compressorPages: 0, swapUsedBytes: nil, pressure: .normal)
        XCTAssertEqual(empty.usedBytes, 0)
        XCTAssertEqual(empty.availableBytes, 100)
    }

    func testMemoryCompositionAddsUpToEveryManagedPage() {
        let pages = VMPageCounts(internalPages: 200, externalPages: 300, purgeablePages: 20, wiredPages: 100, compressorPages: 50,
                                 freePages: 80, speculativePages: 30, uncompressedPagesInCompressor: 120)
        let composition = SystemMetrics.composition(usableBytes: 700_000, pageSize: 1000, pages: pages)
        XCTAssertEqual(composition.appBytes, 180_000)
        XCTAssertEqual(composition.wiredBytes, 100_000)
        XCTAssertEqual(composition.compressedBytes, 50_000)
        // Purgeable pages move from "app" to "cached files"; speculative pages are file-backed, not free.
        XCTAssertEqual(composition.cachedFilesBytes, 320_000)
        XCTAssertEqual(composition.freeBytes, 50_000)
        // internal + external + wired + compressor + free - speculative: every page once.
        XCTAssertEqual(composition.sumBytes, 700_000)
        XCTAssertEqual(composition.sumBytes, composition.usableBytes)

        let activity = MemoryActivity(pageInsPerSecond: 1, pageOutsPerSecond: 2, swapInsPerSecond: 3, swapOutsPerSecond: 4, compressionsPerSecond: 5, decompressionsPerSecond: 6, intervalSeconds: 2)
        let memory = SystemMetrics.memory(totalBytes: 1_000_000, usableBytes: 700_000, pageSize: 1000, pages: pages,
                                          swapTotalBytes: 4_000, swapUsedBytes: 1_000, pressure: .normal, activity: activity)
        // The original fields keep their meaning: used = app + wired + compressed.
        XCTAssertEqual(memory.usedBytes, 330_000)
        XCTAssertEqual(memory.usedBytes, composition.appBytes + composition.wiredBytes + composition.compressedBytes)
        XCTAssertEqual(memory.availableBytes, 670_000)
        XCTAssertEqual(memory.compressedBytes, 50_000)
        XCTAssertEqual(memory.composition, composition)
        XCTAssertEqual(memory.swapTotalBytes, 4_000)
        XCTAssertEqual(memory.swapUsedBytes, 1_000)
        XCTAssertEqual(memory.compressorLogicalBytes, 120_000)
        // 120,000 bytes in 50,000 of RAM and 1,000 of swap.
        XCTAssertEqual(memory.compressionRatio!, 120.0 / 51.0, accuracy: 0.0001)
        XCTAssertEqual(memory.pageSizeBytes, 1000)
        XCTAssertEqual(memory.activity, activity)
    }

    func testMemoryCompositionSaturatesInsteadOfTrapping() {
        // More purgeable than anonymous pages, more speculative than free pages: zero, not a wrap.
        let odd = SystemMetrics.composition(usableBytes: nil, pageSize: 10, pages: VMPageCounts(internalPages: 5, externalPages: 1, purgeablePages: 9, freePages: 2, speculativePages: 7))
        XCTAssertEqual(odd.appBytes, 0)
        XCTAssertEqual(odd.freeBytes, 0)
        XCTAssertEqual(odd.cachedFilesBytes, 100)
        XCTAssertNil(odd.usableBytes)
        XCTAssertEqual(odd.sumBytes, 100)
        let huge = SystemMetrics.composition(usableBytes: 1, pageSize: UInt64.max, pages: VMPageCounts(internalPages: 2, externalPages: UInt64.max, purgeablePages: 1, wiredPages: 3, compressorPages: 4, freePages: 5, speculativePages: 0, uncompressedPagesInCompressor: UInt64.max))
        XCTAssertEqual(huge.appBytes, UInt64.max)
        XCTAssertEqual(huge.cachedFilesBytes, UInt64.max)
        XCTAssertEqual(huge.sumBytes, UInt64.max)
        let memory = SystemMetrics.memory(totalBytes: 100, usableBytes: 1, pageSize: UInt64.max, pages: VMPageCounts(internalPages: 2, wiredPages: 3, compressorPages: 0, uncompressedPagesInCompressor: 9),
                                          swapTotalBytes: nil, swapUsedBytes: nil, pressure: .unknown, activity: nil)
        XCTAssertEqual(memory.usedBytes, 100)
        XCTAssertEqual(memory.availableBytes, 0)
        XCTAssertEqual(memory.compressorLogicalBytes, UInt64.max)
        // Nothing in the compressor: no ratio rather than a division by zero.
        XCTAssertNil(memory.compressionRatio)
    }

    func testMemoryActivityRatesNeedMonotonicCountersAndAPositiveInterval() {
        let before = VMActivityCounters(pageIns: 100, pageOuts: 10, swapIns: 5, swapOuts: 5, compressions: 1_000, decompressions: 2_000)
        let after = VMActivityCounters(pageIns: 300, pageOuts: 10, swapIns: 9, swapOuts: 6, compressions: 1_500, decompressions: 2_050)
        let activity = SystemMetrics.activity(current: after, previous: before, elapsed: 2)!
        XCTAssertEqual(activity.pageInsPerSecond, 100, accuracy: 0)
        XCTAssertEqual(activity.pageOutsPerSecond, 0, accuracy: 0)
        XCTAssertEqual(activity.swapInsPerSecond, 2, accuracy: 0)
        XCTAssertEqual(activity.swapOutsPerSecond, 0.5, accuracy: 0)
        XCTAssertEqual(activity.compressionsPerSecond, 250, accuracy: 0)
        XCTAssertEqual(activity.decompressionsPerSecond, 25, accuracy: 0)
        XCTAssertEqual(activity.intervalSeconds, 2, accuracy: 0)
        XCTAssertNil(SystemMetrics.activity(current: before, previous: after, elapsed: 2))
        for elapsed in [0, -1, Double.nan, Double.infinity] {
            XCTAssertNil(SystemMetrics.activity(current: after, previous: before, elapsed: elapsed))
        }
        XCTAssertNil(SystemMetrics.rate(current: 1, previous: 2, elapsed: 1))
        XCTAssertEqual(SystemMetrics.rate(current: 7, previous: 2, elapsed: 0.5)!, 10, accuracy: 0)
    }

    func testPressureUsesKernelLevelsNotUsedPercentage() {
        XCTAssertEqual(SystemMetrics.pressure(raw: 1), .normal)
        XCTAssertEqual(SystemMetrics.pressure(raw: 2), .warning)
        XCTAssertEqual(SystemMetrics.pressure(raw: 4), .critical)
        XCTAssertEqual(SystemMetrics.pressure(raw: 3), .unknown)
        XCTAssertEqual(SystemMetrics.pressure(raw: nil), .unknown)
    }

    // MARK: Network

    func testNetworkNeedsBaselineAndUsesInterval() {
        let first = [InterfaceCounters(index: 3, received: 1000, sent: 500)]
        let second = [InterfaceCounters(index: 3, received: 3000, sent: 1000)]
        let initial = SystemMetrics.network(interfaces: first, uptime: 10, previous: nil)
        XCTAssertNil(initial.downloadBytesPerSecond)
        XCTAssertNil(initial.uploadBytesPerSecond)
        XCTAssertNil(initial.intervalSeconds)
        let sample = SystemMetrics.network(interfaces: second, uptime: 12, previous: NetworkBaseline(uptime: 10, interfaces: first))
        XCTAssertEqual(sample.downloadBytesPerSecond!, 1000, accuracy: 0)
        XCTAssertEqual(sample.uploadBytesPerSecond!, 250, accuracy: 0)
        XCTAssertEqual(sample.intervalSeconds!, 2, accuracy: 0)
    }

    func testNetworkCounterResetBlanksOnlyThatDirection() {
        let first = [InterfaceCounters(index: 1, received: 100, sent: 100), InterfaceCounters(index: 2, received: 100, sent: 100)]
        let second = [InterfaceCounters(index: 1, received: 10, sent: 10, name: "en0", kind: .wifi), InterfaceCounters(index: 2, received: 1000, sent: 500, name: "en5", kind: .ethernet)]
        let sample = SystemMetrics.network(interfaces: second, uptime: 12, previous: NetworkBaseline(uptime: 10, interfaces: first))
        // Interface 1 was reset (64-bit counters went backwards). Summing interface 2 alone would
        // understate the total, so the totals have no rate in this sample; interface 2 has its own.
        XCTAssertNil(sample.downloadBytesPerSecond)
        XCTAssertNil(sample.uploadBytesPerSecond)
        XCTAssertEqual(sample.intervalSeconds!, 2, accuracy: 0)
        XCTAssertEqual(sample.receivedBytes, 1010)
        XCTAssertEqual(sample.sentBytes, 510)
        let entries = sample.interfaces ?? []
        XCTAssertEqual(entries.map { $0.name }, ["en0", "en5"])
        XCTAssertEqual(entries.map { $0.kind }, [.wifi, .ethernet])
        XCTAssertNil(entries[0].downloadBytesPerSecond)
        XCTAssertNil(entries[0].uploadBytesPerSecond)
        XCTAssertEqual(entries[0].receivedBytes, 10)
        XCTAssertEqual(entries[1].downloadBytesPerSecond!, 450, accuracy: 0)
        XCTAssertEqual(entries[1].uploadBytesPerSecond!, 200, accuracy: 0)
        // Entries are listed by name in numeric order, whatever the kernel's index order is.
        let listed = SystemMetrics.network(interfaces: [InterfaceCounters(index: 4, received: 1, sent: 1, name: "en10"), InterfaceCounters(index: 9, received: 1, sent: 1, name: "en0"),
                                                        InterfaceCounters(index: 6, received: 1, sent: 1, name: "en2")], uptime: 1, previous: nil)
        XCTAssertEqual((listed.interfaces ?? []).map { $0.name }, ["en0", "en2", "en10"])
        // The directions are independent: only the one that went backwards loses its rate.
        let half = SystemMetrics.network(interfaces: [InterfaceCounters(index: 1, received: 200, sent: 50)], uptime: 12, previous: NetworkBaseline(uptime: 10, interfaces: first))
        XCTAssertEqual(half.downloadBytesPerSecond!, 50, accuracy: 0)
        XCTAssertNil(half.uploadBytesPerSecond)
        XCTAssertEqual(half.intervalSeconds!, 2, accuracy: 0)
        XCTAssertEqual((half.interfaces ?? [])[0].downloadBytesPerSecond!, 50, accuracy: 0)
        XCTAssertNil((half.interfaces ?? [])[0].uploadBytesPerSecond)
        // The reviewed failure: the busy interface steps back while idle ports stay at zero.
        // That must never read as 0 B/s.
        let idle = (2...4).map { InterfaceCounters(index: UInt32($0), received: 0, sent: 0) }
        let busyBefore = InterfaceCounters(index: 1, received: 5_000_000_000, sent: 2_000)
        let busyReset = InterfaceCounters(index: 1, received: 1_000, sent: 3_000)
        let reset = SystemMetrics.network(interfaces: [busyReset] + idle, uptime: 12, previous: NetworkBaseline(uptime: 10, interfaces: [busyBefore] + idle))
        XCTAssertNil(reset.downloadBytesPerSecond)
        XCTAssertEqual(reset.uploadBytesPerSecond!, 500, accuracy: 0)
    }

    func testNetworkThirtyTwoBitCountersWrapBetweenSamples() {
        let limit = UInt64(UInt32.max)
        // A counter that holds only its low 32 bits and passed 2^32 between two samples.
        XCTAssertEqual(SystemMetrics.counterDelta(now: 1_000, before: limit - 999, wrapsAt32Bits: true), 2_000)
        XCTAssertEqual(SystemMetrics.counterDelta(now: 0, before: limit, wrapsAt32Bits: true), 1)
        XCTAssertEqual(SystemMetrics.counterDelta(now: 7, before: 7, wrapsAt32Bits: true), 0)
        // Full 64-bit counters do not wrap: a step back is a reset. Nor do values above 2^32.
        XCTAssertNil(SystemMetrics.counterDelta(now: 1_000, before: limit - 999, wrapsAt32Bits: false))
        XCTAssertNil(SystemMetrics.counterDelta(now: 1_000, before: limit + 5, wrapsAt32Bits: true))
        XCTAssertEqual(SystemMetrics.counterDelta(now: limit + 10, before: limit - 10, wrapsAt32Bits: false), 20)
        // Through `network`: received wraps, sent does not; both are measured.
        let before = [InterfaceCounters(index: 1, received: limit - 999, sent: 500, name: "en0", wrapsAt32Bits: true),
                      InterfaceCounters(index: 2, received: 0, sent: 0, name: "en1", wrapsAt32Bits: true)]
        let after = [InterfaceCounters(index: 1, received: 3_000, sent: 900, name: "en0", wrapsAt32Bits: true),
                     InterfaceCounters(index: 2, received: 0, sent: 0, name: "en1", wrapsAt32Bits: true)]
        let sample = SystemMetrics.network(interfaces: after, uptime: 12, previous: NetworkBaseline(uptime: 10, interfaces: before))
        XCTAssertEqual(sample.downloadBytesPerSecond!, 2_000, accuracy: 0)
        XCTAssertEqual(sample.uploadBytesPerSecond!, 200, accuracy: 0)
        XCTAssertEqual((sample.interfaces ?? [])[0].downloadBytesPerSecond!, 2_000, accuracy: 0)
        // Counters from different sources in the two samples cannot be compared.
        let switched = [InterfaceCounters(index: 1, received: limit + 9_000, sent: 900, name: "en0"),
                        InterfaceCounters(index: 2, received: 0, sent: 0, name: "en1", wrapsAt32Bits: true)]
        let mixed = SystemMetrics.network(interfaces: switched, uptime: 12, previous: NetworkBaseline(uptime: 10, interfaces: before))
        XCTAssertNil(mixed.downloadBytesPerSecond)
        XCTAssertNil(mixed.uploadBytesPerSecond)
        XCTAssertNil((mixed.interfaces ?? [])[0].downloadBytesPerSecond)
        XCTAssertEqual((mixed.interfaces ?? [])[1].downloadBytesPerSecond!, 0, accuracy: 0)
    }

    func testNetworkPrefersTheInterfaceMIBsFullCounters() {
        let record = NetworkReader.Record(index: 11, name: "en0", flags: UInt32(IFF_UP), received: 1_030_175_570, sent: 1_899_025_923)
        XCTAssertTrue(record.wrapsAt32Bits)
        // As on the test Mac (macOS 27): the routing table's counters are the MIB's modulo 2^32.
        let full = NetworkReader.withFullCounters(record, (name: "en0", received: 22_505_012_050, sent: 6_193_993_219))
        XCTAssertEqual(full.received, 22_505_012_050)
        XCTAssertEqual(full.sent, 6_193_993_219)
        XCTAssertFalse(full.wrapsAt32Bits)
        XCTAssertEqual(full.received % (UInt64(UInt32.max) + 1), record.received)
        XCTAssertEqual(full.sent % (UInt64(UInt32.max) + 1), record.sent)
        // No answer, or an answer for another interface (the index was reused): keep the
        // routing-table counters, marked as possibly 32-bit.
        XCTAssertEqual(NetworkReader.withFullCounters(record, nil), record)
        XCTAssertEqual(NetworkReader.withFullCounters(record, (name: "en7", received: 1, sent: 1)), record)
        let unnamed = NetworkReader.Record(index: 3, name: "", flags: 0, received: 5, sent: 5)
        XCTAssertEqual(NetworkReader.withFullCounters(unnamed, (name: "", received: 9, sent: 9)), unnamed)
        // An interface whose routing-table counters did not move reuses the last full counters
        // instead of asking the MIB again; any change, or another name, asks again.
        let cached = NetworkReader.FullCounters(name: "en0", listedReceived: record.received, listedSent: record.sent,
                                                received: full.received, sent: full.sent)
        XCTAssertEqual(NetworkReader.reusable(cached, for: record), cached)
        XCTAssertNil(NetworkReader.reusable(nil, for: record))
        XCTAssertNil(NetworkReader.reusable(cached, for: NetworkReader.Record(index: 11, name: "en0", flags: 0, received: record.received + 1, sent: record.sent)))
        XCTAssertNil(NetworkReader.reusable(cached, for: NetworkReader.Record(index: 11, name: "en0", flags: 0, received: record.received, sent: record.sent + 1)))
        XCTAssertNil(NetworkReader.reusable(cached, for: NetworkReader.Record(index: 11, name: "en9", flags: 0, received: record.received, sent: record.sent)))
    }

    func testNetworkRatesSurviveInterfacesAppearingAndDisappearing() {
        let wifi = InterfaceCounters(index: 1, received: 100, sent: 100)
        let old = NetworkBaseline(uptime: 10, interfaces: [wifi, InterfaceCounters(index: 4, received: 5_000, sent: 5_000)])
        // Interface 4 is gone (unplugged) and interface 7 is new (a phone, a dock): the rate
        // continues from interface 1 alone, and the newcomer starts counting from the next sample.
        let current = [InterfaceCounters(index: 7, received: 9_000, sent: 9_000), InterfaceCounters(index: 1, received: 300, sent: 150)]
        let sample = SystemMetrics.network(interfaces: current, uptime: 12, previous: old)
        XCTAssertEqual(sample.downloadBytesPerSecond!, 100, accuracy: 0)
        XCTAssertEqual(sample.uploadBytesPerSecond!, 25, accuracy: 0)
        XCTAssertEqual(sample.receivedBytes, 9_300)
        let entries = sample.interfaces ?? []
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].receivedBytes, 300)
        XCTAssertEqual(entries[0].downloadBytesPerSecond!, 100, accuracy: 0)
        XCTAssertNil(entries[1].downloadBytesPerSecond)
        // No interface in both samples, or no interface at all: totals without rates.
        for interfaces in [[], [InterfaceCounters(index: 2, received: 200, sent: 200)]] {
            let none = SystemMetrics.network(interfaces: interfaces, uptime: 12, previous: old)
            XCTAssertNil(none.intervalSeconds)
            XCTAssertNil(none.downloadBytesPerSecond)
            XCTAssertNil(none.uploadBytesPerSecond)
            XCTAssertEqual((none.interfaces ?? []).count, interfaces.count)
        }
    }

    func testNetworkRatesNeedTheMinimumIntervalAndAValidClock() {
        let first = [InterfaceCounters(index: 1, received: 100, sent: 100)]
        let later = [InterfaceCounters(index: 1, received: 1_600, sent: 100)]
        let old = NetworkBaseline(uptime: 10, interfaces: first)
        // One 1500-byte packet 1 ms after the baseline would read as 1.5 MB/s.
        for now in [10, 10.001, 10.05, 9, Double.nan, Double.infinity] {
            let sample = SystemMetrics.network(interfaces: later, uptime: now, previous: old)
            XCTAssertNil(sample.intervalSeconds)
            XCTAssertNil(sample.downloadBytesPerSecond)
            XCTAssertNil((sample.interfaces ?? []).first?.downloadBytesPerSecond)
            XCTAssertEqual(sample.receivedBytes, 1_600)
        }
        XCTAssertEqual(SystemMetrics.network(interfaces: later, uptime: 10.5, previous: old).downloadBytesPerSecond!, 3_000, accuracy: 0.001)
    }

    func testNetworkDeduplicatesAndRetains64BitCounters() {
        let big = UInt64(UInt32.max) + 1_000
        let first = InterfaceCounters(index: 2, received: big, sent: big)
        let sample = SystemMetrics.network(interfaces: [first, first], uptime: 20, previous: nil)
        XCTAssertEqual(sample.receivedBytes, big)
        XCTAssertEqual(sample.sentBytes, big)
        XCTAssertEqual((sample.interfaces ?? []).count, 1)
        let second = InterfaceCounters(index: 2, received: big + 100, sent: big + 200)
        let rate = SystemMetrics.network(interfaces: [second], uptime: 22, previous: NetworkBaseline(uptime: 20, interfaces: [first]))
        XCTAssertEqual(rate.downloadBytesPerSecond!, 50, accuracy: 0)
        XCTAssertEqual(rate.uploadBytesPerSecond!, 100, accuracy: 0)
    }

    func testNetworkFilterExcludesLoopbackAndOverlayDuplicates() {
        XCTAssertTrue(SystemMetrics.isEligibleInterface(name: "en0", flags: UInt32(IFF_UP), family: UInt8(AF_LINK)))
        XCTAssertTrue(SystemMetrics.isEligibleInterface(name: "en12", flags: UInt32(IFF_UP), family: UInt8(AF_LINK)))
        XCTAssertTrue(SystemMetrics.isEligibleInterface(name: "en12", flags: UInt32(IFF_UP)))
        for name in ["lo0", "utun0", "bridge0", "awdl0", "llw0", "en", "enx", "pdp_ip0", ""] {
            XCTAssertFalse(SystemMetrics.isEligibleInterface(name: name, flags: UInt32(IFF_UP), family: UInt8(AF_LINK)))
            XCTAssertFalse(SystemMetrics.isEligibleInterface(name: name, flags: UInt32(IFF_UP)))
        }
        XCTAssertFalse(SystemMetrics.isEligibleInterface(name: "en0", flags: 0, family: UInt8(AF_LINK)))
        XCTAssertFalse(SystemMetrics.isEligibleInterface(name: "en0", flags: UInt32(IFF_UP | IFF_LOOPBACK), family: UInt8(AF_LINK)))
        XCTAssertFalse(SystemMetrics.isEligibleInterface(name: "en0", flags: UInt32(IFF_UP), family: UInt8(AF_INET)))
    }

    func testInterfaceKindComesFromTheMediaTypeBits() {
        // Values observed on a MacBook Air: Wi-Fi, a Thunderbolt Ethernet port, the Thunderbolt bridge.
        XCTAssertEqual(SystemMetrics.interfaceKind(mediaWord: 0x80), .wifi)
        XCTAssertEqual(SystemMetrics.interfaceKind(mediaWord: 0x10_0020), .ethernet)
        XCTAssertEqual(SystemMetrics.interfaceKind(mediaWord: 0x2), .other)
        XCTAssertEqual(SystemMetrics.interfaceKind(mediaWord: 0), .other)
    }

    // MARK: Disk

    func testCounterDeltasUseOnlyKeysPresentInBothSamples() {
        let previous = ["a": CounterPair(first: 10, second: 10), "b": CounterPair(first: 50, second: 50), "gone": CounterPair(first: 1, second: 1)]
        let current = ["a": CounterPair(first: 15, second: 30), "b": CounterPair(first: 40, second: 60), "new": CounterPair(first: 99, second: 99)]
        let deltas = SystemMetrics.counterDeltas(current: current, previous: previous)
        XCTAssertEqual(deltas, ["a": CounterPair(first: 5, second: 20)])
        XCTAssertTrue(SystemMetrics.counterDeltas(current: current, previous: [String: CounterPair]()).isEmpty)
    }

    func testDiskIOSumsDrivesAndSurvivesDriveChanges() {
        let before = DiskIOBaseline(uptime: 100, drives: [DriveCounters(id: 1, bytesRead: 1_000, bytesWritten: 2_000), DriveCounters(id: 2, bytesRead: 500, bytesWritten: 500)])
        XCTAssertNil(SystemMetrics.diskIO(drives: [], uptime: 102, previous: before))
        let first = SystemMetrics.diskIO(drives: before.drives, uptime: 100, previous: nil)!
        XCTAssertEqual(first.readBytes, 1_500)
        XCTAssertEqual(first.writtenBytes, 2_500)
        XCTAssertNil(first.readBytesPerSecond)
        XCTAssertNil(first.writeBytesPerSecond)
        XCTAssertNil(first.intervalSeconds)
        // Drive 2 was unplugged, drive 3 attached: the rate continues from drive 1.
        let current = [DriveCounters(id: 1, bytesRead: 5_000, bytesWritten: 2_400), DriveCounters(id: 3, bytesRead: 7, bytesWritten: 7)]
        let sample = SystemMetrics.diskIO(drives: current, uptime: 102, previous: before)!
        XCTAssertEqual(sample.readBytes, 5_007)
        XCTAssertEqual(sample.writtenBytes, 2_407)
        XCTAssertEqual(sample.readBytesPerSecond!, 2_000, accuracy: 0)
        XCTAssertEqual(sample.writeBytesPerSecond!, 200, accuracy: 0)
        XCTAssertEqual(sample.intervalSeconds!, 2, accuracy: 0)
        // Too soon, a counter that went backwards, or no drive in both samples: totals only.
        XCTAssertNil(SystemMetrics.diskIO(drives: current, uptime: 100.01, previous: before)!.readBytesPerSecond)
        XCTAssertNil(SystemMetrics.diskIO(drives: [DriveCounters(id: 1, bytesRead: 10, bytesWritten: 9_000)], uptime: 102, previous: before)!.intervalSeconds)
        XCTAssertNil(SystemMetrics.diskIO(drives: [DriveCounters(id: 9, bytesRead: 10, bytesWritten: 10)], uptime: 102, previous: before)!.writeBytesPerSecond)
    }

    func testDriveStatisticsAcceptOnlyTheAllowlistedByteCounters() {
        let statistics: [String: Any] = ["Bytes (Read)": 4096, "Bytes (Write)": 8192, "Operations (Read)": 3, "Total Time (Read)": 99]
        XCTAssertEqual(SystemMetrics.driveByteCounters(statistics: statistics), CounterPair(first: 4096, second: 8192))
        XCTAssertNil(SystemMetrics.driveByteCounters(statistics: ["Bytes (Read)": 4096]))
        XCTAssertNil(SystemMetrics.driveByteCounters(statistics: ["Bytes (Read)": true, "Bytes (Write)": 1]))
        XCTAssertNil(SystemMetrics.driveByteCounters(statistics: ["Bytes (Read)": -1, "Bytes (Write)": 1]))
        XCTAssertNil(SystemMetrics.driveByteCounters(statistics: ["Bytes (Read)": "1", "Bytes (Write)": 1]))
        XCTAssertNil(SystemMetrics.driveByteCounters(statistics: [:]))
    }

    func testVolumeFilterKeepsRootAndBrowsableLocalVolumesUnderVolumes() {
        let local = UInt32(MNT_LOCAL)
        let hidden = UInt32(MNT_LOCAL | MNT_DONTBROWSE)
        XCTAssertTrue(SystemMetrics.isUserVisibleVolume(mountPoint: "/", flags: UInt32(MNT_LOCAL | MNT_RDONLY), totalBlocks: 100))
        XCTAssertTrue(SystemMetrics.isUserVisibleVolume(mountPoint: "/Volumes/Backup Disk", flags: local, totalBlocks: 100))
        XCTAssertTrue(SystemMetrics.isUserVisibleVolume(mountPoint: "/Volumes/USB", flags: UInt32(MNT_LOCAL | MNT_REMOVABLE), totalBlocks: 1))
        // Hidden system volumes, pseudo filesystems, network shares and empty devices are not listed.
        XCTAssertFalse(SystemMetrics.isUserVisibleVolume(mountPoint: "/System/Volumes/Data", flags: hidden, totalBlocks: 100))
        XCTAssertFalse(SystemMetrics.isUserVisibleVolume(mountPoint: "/Volumes/Recovery", flags: hidden, totalBlocks: 100))
        XCTAssertFalse(SystemMetrics.isUserVisibleVolume(mountPoint: "/dev", flags: hidden, totalBlocks: 400))
        XCTAssertFalse(SystemMetrics.isUserVisibleVolume(mountPoint: "/Volumes/Share", flags: 0, totalBlocks: 100))
        XCTAssertFalse(SystemMetrics.isUserVisibleVolume(mountPoint: "/Volumes/Empty", flags: local, totalBlocks: 0))
        // Mounts outside /Volumes, or deeper inside it, are left out: such a path can contain a home folder name.
        XCTAssertFalse(SystemMetrics.isUserVisibleVolume(mountPoint: "/private/tmp/image", flags: local, totalBlocks: 100))
        XCTAssertFalse(SystemMetrics.isUserVisibleVolume(mountPoint: "/Volumes/Disk/nested", flags: local, totalBlocks: 100))
        XCTAssertFalse(SystemMetrics.isUserVisibleVolume(mountPoint: "/Volumes/", flags: local, totalBlocks: 100))
        XCTAssertFalse(SystemMetrics.isUserVisibleVolume(mountPoint: "", flags: local, totalBlocks: 100))
        XCTAssertEqual(SystemMetrics.volumeName(mountPoint: "/Volumes/Backup Disk"), "Backup Disk")
        XCTAssertNil(SystemMetrics.volumeName(mountPoint: "/"))
        XCTAssertNil(SystemMetrics.volumeName(mountPoint: "/Volumes"))
        let root = VolumeStats(name: "Macintosh HD", fileSystem: "apfs", totalBytes: 10, freeBytes: 5, availableBytes: 4, isRoot: true, isRemovable: false)
        let other = VolumeStats(name: "Macintosh HD", fileSystem: "apfs", totalBytes: 10, freeBytes: 5, availableBytes: 4, isRoot: false, isRemovable: true)
        // A second volume may carry the startup volume's name; their ids still differ.
        XCTAssertEqual(root.id, "/")
        XCTAssertEqual(other.id, "Macintosh HD")
    }

    // MARK: GPU

    func testGPUAcceptsOnlyWhitelistedFinitePercentages() {
        XCTAssertEqual(SystemMetrics.gpuUtilization(statistics: ["Device Utilization %": 0]), 0)
        XCTAssertEqual(SystemMetrics.gpuUtilization(statistics: ["GPU Activity(%)": 100]), 100)
        XCTAssertEqual(SystemMetrics.gpuUtilization(statistics: ["Device Utilization %": 42.5]), 42.5)
        XCTAssertNil(SystemMetrics.gpuUtilization(statistics: ["GPU Busy": 90]))
        XCTAssertNil(SystemMetrics.gpuUtilization(statistics: ["Device Utilization %": true]))
        XCTAssertNil(SystemMetrics.gpuUtilization(statistics: ["Device Utilization %": "50"]))
        for invalid in [-1, 101, Double.nan, Double.infinity] {
            XCTAssertNil(SystemMetrics.gpuUtilization(statistics: ["Device Utilization %": invalid]))
        }
        XCTAssertNil(SystemMetrics.gpuUtilization(statistics: [:]))
    }

    func testGPUNameCoreCountAndMemoryComeFromAllowlistedRegistryValues() {
        XCTAssertEqual(SystemMetrics.gpuModelName("Apple M2"), "Apple M2")
        // PCI graphics devices publish the name as NUL-terminated bytes.
        XCTAssertEqual(SystemMetrics.gpuModelName(Data("Intel Iris Plus Graphics 655".utf8) + Data([0, 0x41])), "Intel Iris Plus Graphics 655")
        XCTAssertEqual(SystemMetrics.gpuModelName("  AMD Radeon Pro 5500M \n"), "AMD Radeon Pro 5500M")
        XCTAssertNil(SystemMetrics.gpuModelName(""))
        XCTAssertNil(SystemMetrics.gpuModelName(Data([0])))
        XCTAssertNil(SystemMetrics.gpuModelName(String(repeating: "x", count: 129)))
        XCTAssertNil(SystemMetrics.gpuModelName(8))
        XCTAssertNil(SystemMetrics.gpuModelName(nil))
        XCTAssertEqual(SystemMetrics.gpuCoreCount(8), 8)
        XCTAssertNil(SystemMetrics.gpuCoreCount(0))
        XCTAssertNil(SystemMetrics.gpuCoreCount(-4))
        XCTAssertNil(SystemMetrics.gpuCoreCount(true))
        XCTAssertNil(SystemMetrics.gpuCoreCount("8"))
        XCTAssertNil(SystemMetrics.gpuCoreCount(nil))
        let appleSilicon = SystemMetrics.gpuMemory(statistics: ["In use system memory": 33_128_448, "Alloc system memory": 963_198_976, "In use system memory (driver)": 0])
        XCTAssertEqual(appleSilicon.inUse, 33_128_448)
        XCTAssertEqual(appleSilicon.allocated, 963_198_976)
        let discrete = SystemMetrics.gpuMemory(statistics: ["vramUsedBytes": 1_000, "vramFreeBytes": 3_000])
        XCTAssertEqual(discrete.inUse, 1_000)
        XCTAssertNil(discrete.allocated)
        let none = SystemMetrics.gpuMemory(statistics: ["In use system memory": true, "Alloc system memory": "many"])
        XCTAssertNil(none.inUse)
        XCTAssertNil(none.allocated)
    }

    func testAcceleratorChoiceIsDeterministic() {
        XCTAssertNil(SystemMetrics.preferredAccelerator(candidates: []))
        XCTAssertEqual(SystemMetrics.preferredAccelerator(candidates: [(true, true)]), 0)
        XCTAssertEqual(SystemMetrics.preferredAccelerator(candidates: [(false, false)]), 0)
        // The first that publishes a utilization wins, then the first with a name, then the first.
        XCTAssertEqual(SystemMetrics.preferredAccelerator(candidates: [(false, true), (true, false), (true, true)]), 1)
        XCTAssertEqual(SystemMetrics.preferredAccelerator(candidates: [(false, false), (false, true), (false, true)]), 1)
        XCTAssertEqual(SystemMetrics.preferredAccelerator(candidates: [(false, false), (false, false)]), 0)
    }

    // MARK: Arithmetic, snapshots and JSON

    func testSaturatingArithmeticNeverTraps() {
        XCTAssertEqual(SystemMetrics.saturatingAdd(UInt64.max, 1), UInt64.max)
        XCTAssertEqual(SystemMetrics.saturatingMultiply(UInt64.max, 2), UInt64.max)
        XCTAssertEqual(SystemMetrics.saturatingMultiply(UInt64.max, 0), 0)
    }

    func testSnapshotRoundTripKeepsUnknownsAndNoIdentifiers() throws {
        let snapshot = SystemSnapshot(timestamp: Date(timeIntervalSince1970: 0), cpu: CPUStats(logicalCoreCount: 10, physicalCoreCount: 10, usagePercent: nil, loadAverage1: 5, loadAverage5: 4, loadAverage15: 3), gpu: GPUStats(name: "Apple GPU", utilizationPercent: nil), memory: nil, disk: nil, network: nil, thermalState: .unknown, isLowPowerModeEnabled: true, uptimeSeconds: 100, limitations: ["Unavailable driver counter"])
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(SystemSnapshot.self, from: data)
        XCTAssertEqual(decoded.cpu?.logicalCoreCount, 10)
        XCTAssertEqual(decoded.cpu?.loadAverage1, 5)
        XCTAssertNil(decoded.cpu?.usagePercent)
        XCTAssertNil(decoded.gpu?.utilizationPercent)
        XCTAssertEqual(decoded.thermalState, .unknown)
        XCTAssertEqual(decoded.limitations, ["Unavailable driver counter"])
        let json = String(decoding: data, as: UTF8.self).lowercased()
        for key in ["serial", "uuid", "udid", "macaddress", "processname", "registryid"] { XCTAssertFalse(json.contains(key)) }
        requireSendable(snapshot)
    }

    func testNewSnapshotFieldsAreAdditiveAndRoundTrip() throws {
        // JSON written before the fields existed still decodes; the new values are simply unknown.
        let old = #"{"timestamp":0,"thermalState":"nominal","isLowPowerModeEnabled":false,"uptimeSeconds":5,"limitations":[],"cpu":{"logicalCoreCount":8},"memory":{"totalBytes":8,"usedBytes":4,"availableBytes":4,"compressedBytes":1,"pressure":"normal"},"network":{"receivedBytes":1,"sentBytes":2},"gpu":{"name":"Apple M2"}}"#
        let legacy = try JSONDecoder().decode(SystemSnapshot.self, from: Data(old.utf8))
        XCTAssertNil(legacy.secondsSinceBoot)
        XCTAssertNil(legacy.volumes)
        XCTAssertNil(legacy.diskIO)
        XCTAssertNil(legacy.cpu?.cores)
        XCTAssertNil(legacy.cpu?.performanceCoreCount)
        XCTAssertNil(legacy.memory?.composition)
        XCTAssertNil(legacy.memory?.activity)
        XCTAssertNil(legacy.network?.interfaces)
        XCTAssertNil(legacy.gpu?.coreCount)
        XCTAssertEqual(legacy.memory?.usedBytes, 4)

        let snapshot = Self.fullSnapshot()
        let decoded = try JSONDecoder().decode(SystemSnapshot.self, from: try JSONEncoder().encode(snapshot))
        XCTAssertEqual(decoded.secondsSinceBoot, 90_000)
        XCTAssertEqual(decoded.cpu?.cores, snapshot.cpu?.cores)
        XCTAssertEqual(decoded.cpu?.performanceCoreCount, 1)
        XCTAssertEqual(decoded.cpu?.efficiencyCoreCount, 1)
        XCTAssertEqual(decoded.gpu?.coreCount, 8)
        XCTAssertEqual(decoded.gpu?.memoryInUseBytes, 33)
        XCTAssertEqual(decoded.gpu?.memoryAllocatedBytes, 96)
        XCTAssertEqual(decoded.memory?.composition, snapshot.memory?.composition)
        XCTAssertEqual(decoded.memory?.activity, snapshot.memory?.activity)
        XCTAssertEqual(decoded.memory?.swapTotalBytes, 40)
        XCTAssertEqual(decoded.memory?.compressorLogicalBytes, 25)
        XCTAssertEqual(decoded.network?.interfaces, snapshot.network?.interfaces)
        XCTAssertEqual(decoded.volumes, snapshot.volumes)
        XCTAssertEqual(decoded.diskIO, snapshot.diskIO)
        requireSendable(snapshot)
    }

    func testCompactJSONIsOneStableLine() throws {
        let line = String(decoding: try SnapshotJSON.line(Self.fullSnapshot()), as: UTF8.self)
        // Exact bytes: sorted keys, ISO 8601 date, unknown values left out, one trailing newline.
        let expected = #"{"cpu":{"cores":[{"index":0,"kind":"efficiency","usagePercent":12.5},{"index":1,"kind":"performance"}],"efficiencyCoreCount":1,"logicalCoreCount":2,"performanceCoreCount":1,"physicalCoreCount":2,"usagePercent":25},"disk":{"availableBytes":3,"freeBytes":4,"totalBytes":10},"diskIO":{"intervalSeconds":2,"readBytes":1000,"readBytesPerSecond":50,"writeBytesPerSecond":25,"writtenBytes":2000},"gpu":{"coreCount":8,"memoryAllocatedBytes":96,"memoryInUseBytes":33,"name":"Apple M2","utilizationPercent":7},"isLowPowerModeEnabled":false,"limitations":["line one\nline two / still one line"],"memory":{"activity":{"compressionsPerSecond":5,"decompressionsPerSecond":6,"intervalSeconds":2,"pageInsPerSecond":1,"pageOutsPerSecond":2,"swapInsPerSecond":3,"swapOutsPerSecond":4},"availableBytes":40,"composition":{"appBytes":30,"cachedFilesBytes":25,"compressedBytes":10,"freeBytes":5,"usableBytes":90,"wiredBytes":20},"compressedBytes":10,"compressorLogicalBytes":25,"pageSizeBytes":16384,"pressure":"normal","swapTotalBytes":40,"swapUsedBytes":15,"totalBytes":100,"usedBytes":60},"network":{"downloadBytesPerSecond":100,"interfaces":[{"downloadBytesPerSecond":100,"kind":"wifi","name":"en0","receivedBytes":5000,"sentBytes":700,"uploadBytesPerSecond":10}],"intervalSeconds":2,"receivedBytes":5000,"sentBytes":700,"uploadBytesPerSecond":10},"secondsSinceBoot":90000,"thermalState":"nominal","timestamp":"1970-01-01T00:00:00Z","uptimeSeconds":3600,"volumes":[{"availableBytes":3,"fileSystem":"apfs","freeBytes":4,"isRemovable":false,"isRoot":true,"name":"Macintosh HD","totalBytes":10}]}"#
        XCTAssertEqual(line, expected + "\n")
        XCTAssertEqual(line.filter { $0 == "\n" }.count, 1)
        // Encoding the same value again gives the same bytes.
        XCTAssertEqual(try SnapshotJSON.line(Self.fullSnapshot()), Data(line.utf8))
        let pretty = String(decoding: try SnapshotJSON.pretty(Self.fullSnapshot()), as: UTF8.self)
        XCTAssertTrue(pretty.hasSuffix("}\n"))
        XCTAssertTrue(pretty.contains("\n  \"cpu\" : {"))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(SystemSnapshot.self, from: Data(pretty.utf8)).volumes, Self.fullSnapshot().volumes)
    }

    // MARK: Memory percent

    func testMemoryUsedPercentNeedsAPositiveTotal() {
        func memory(used: UInt64, total: UInt64) -> MemoryStats {
            MemoryStats(totalBytes: total, usedBytes: used, availableBytes: total &- used, compressedBytes: 0, swapUsedBytes: nil,
                        pressure: .normal)
        }
        XCTAssertNil(memory(used: 0, total: 0).usedPercent)
        XCTAssertEqual(memory(used: 0, total: 8).usedPercent ?? -1, 0, accuracy: 0)
        XCTAssertEqual(memory(used: 330_000, total: 1_000_000).usedPercent ?? -1, 33, accuracy: 0.0001)
        XCTAssertEqual(memory(used: 8, total: 8).usedPercent ?? -1, 100, accuracy: 0)
        XCTAssertEqual(memory(used: 9, total: 8).usedPercent ?? -1, 100, accuracy: 0)
    }

    // MARK: Fixtures

    /// Every field set, with values that are exact in binary so the JSON text is predictable.
    private static func fullSnapshot() -> SystemSnapshot {
        let cpu = CPUStats(logicalCoreCount: 2, physicalCoreCount: 2, usagePercent: 25, loadAverage1: nil, loadAverage5: nil, loadAverage15: nil,
                           cores: [CPUCoreStats(index: 0, kind: .efficiency, usagePercent: 12.5), CPUCoreStats(index: 1, kind: .performance, usagePercent: nil)],
                           performanceCoreCount: 1, efficiencyCoreCount: 1)
        let gpu = GPUStats(name: "Apple M2", utilizationPercent: 7, coreCount: 8, memoryInUseBytes: 33, memoryAllocatedBytes: 96)
        let memory = MemoryStats(totalBytes: 100, usedBytes: 60, availableBytes: 40, compressedBytes: 10, swapUsedBytes: 15, pressure: .normal,
                                 composition: MemoryComposition(usableBytes: 90, appBytes: 30, wiredBytes: 20, compressedBytes: 10, cachedFilesBytes: 25, freeBytes: 5),
                                 swapTotalBytes: 40, compressorLogicalBytes: 25,
                                 activity: MemoryActivity(pageInsPerSecond: 1, pageOutsPerSecond: 2, swapInsPerSecond: 3, swapOutsPerSecond: 4, compressionsPerSecond: 5, decompressionsPerSecond: 6, intervalSeconds: 2),
                                 pageSizeBytes: 16_384)
        let network = NetworkStats(receivedBytes: 5_000, sentBytes: 700, downloadBytesPerSecond: 100, uploadBytesPerSecond: 10, intervalSeconds: 2,
                                   interfaces: [NetworkInterfaceStats(name: "en0", kind: .wifi, receivedBytes: 5_000, sentBytes: 700, downloadBytesPerSecond: 100, uploadBytesPerSecond: 10)])
        return SystemSnapshot(timestamp: Date(timeIntervalSince1970: 0), cpu: cpu, gpu: gpu, memory: memory,
                              disk: DiskStats(totalBytes: 10, freeBytes: 4, availableBytes: 3), network: network,
                              thermalState: .nominal, isLowPowerModeEnabled: false, uptimeSeconds: 3_600,
                              limitations: ["line one\nline two / still one line"], secondsSinceBoot: 90_000,
                              volumes: [VolumeStats(name: "Macintosh HD", fileSystem: "apfs", totalBytes: 10, freeBytes: 4, availableBytes: 3, isRoot: true, isRemovable: false)],
                              diskIO: DiskIOStats(readBytes: 1_000, writtenBytes: 2_000, readBytesPerSecond: 50, writeBytesPerSecond: 25, intervalSeconds: 2))
    }

    private func requireSendable<T: Sendable>(_ value: T) {}
}
