import Foundation
import Darwin
@testable import SystemCore
#if !SYSTEM_STANDALONE
import XCTest
#endif

/// `PerCoreLoadReader` and `InterfaceRateReader` run the same samplers as `SystemReader`;
/// these check the samplers' stepping (baseline, 0.1 s rule, wraps, resets) on fixed inputs.
final class NarrowReaderTests: XCTestCase {
    private func requireSendable<T: Sendable>(_ value: T) {}

    private func ticks(_ user: UInt32, _ idle: UInt32) -> CPUTicks {
        CPUTicks(user: user, system: 0, idle: idle, nice: 0)
    }

    func testPerCoreSamplerFollowsTheSharedDeltaRule() {
        let sampler = CPUTickSampler(logicalCoreCount: 2, coreKinds: [.performance, .efficiency])
        XCTAssertEqual(sampler.performanceCoreCount, 1)
        XCTAssertEqual(sampler.efficiencyCoreCount, 1)
        let first = [ticks(0, 0), ticks(10, 10)]
        let initial = sampler.measure(perCore: first, aggregate: CPUTicks.aggregate(first), uptime: 10)
        // The first read has rows (with kinds) but no percentages, and becomes the baseline.
        XCTAssertNil(initial.usagePercent)
        XCTAssertEqual(initial.cores?.map { $0.kind } ?? [], [.performance, .efficiency])
        XCTAssertTrue(initial.cores?.allSatisfy { $0.usagePercent == nil } ?? false)
        // Sooner than 0.1 s after the baseline: nothing measured, and the baseline is kept.
        let soon = [ticks(5, 5), ticks(11, 11)]
        let held = sampler.measure(perCore: soon, aggregate: CPUTicks.aggregate(soon), uptime: 10.05)
        XCTAssertNil(held.usagePercent)
        XCTAssertTrue(held.cores?.allSatisfy { $0.usagePercent == nil } ?? false)
        XCTAssertEqual(sampler.baseline?.uptime ?? -1, 10, accuracy: 0)
        // A full window: measured against the kept baseline.
        let later = [ticks(10, 30), ticks(10, 10)]
        let measured = sampler.measure(perCore: later, aggregate: CPUTicks.aggregate(later), uptime: 12)
        XCTAssertEqual(measured.cores?[0].usagePercent ?? -1, 25, accuracy: 0.0001)
        // A core whose counters did not move has no percentage of its own.
        XCTAssertNil(measured.cores?[1].usagePercent)
        XCTAssertEqual(measured.usagePercent ?? -1, 25, accuracy: 0.0001)
        XCTAssertEqual(sampler.baseline?.uptime ?? -1, 12, accuracy: 0)
    }

    func testPerCoreSamplerWrapsTicksAndDropsTheBaselineOnAFailedRead() {
        let sampler = CPUTickSampler(logicalCoreCount: 1, coreKinds: nil)
        let before = [ticks(UInt32.max - 1, UInt32.max)]
        _ = sampler.measure(perCore: before, aggregate: CPUTicks.aggregate(before), uptime: 1)
        // 32-bit counters wrap: max-1 -> 3 is five busy ticks, max -> 4 five idle ones.
        let after = [ticks(3, 4)]
        let wrapped = sampler.measure(perCore: after, aggregate: CPUTicks.aggregate(after), uptime: 2)
        XCTAssertEqual(wrapped.cores?[0].usagePercent ?? -1, 50, accuracy: 0.0001)
        XCTAssertEqual(wrapped.cores?[0].kind, .unknown)
        XCTAssertNil(sampler.performanceCoreCount)
        // A delta far beyond what one core can count in the window is rejected, not reported.
        let implausible = [ticks(3 &+ 1_000_000, 4)]
        XCTAssertNil(sampler.measure(perCore: implausible, aggregate: CPUTicks.aggregate(implausible), uptime: 3).cores?[0].usagePercent)
        // A failed read has nothing and forgets the baseline: the next read starts over.
        let failed = sampler.measure(perCore: nil, aggregate: nil, uptime: 4)
        XCTAssertNil(failed.usagePercent)
        XCTAssertNil(failed.cores)
        XCTAssertNil(sampler.baseline)
        let restart = [ticks(100, 100)]
        XCTAssertNil(sampler.measure(perCore: restart, aggregate: CPUTicks.aggregate(restart), uptime: 5).usagePercent)
        // The host-wide fallback alone gives a percentage but no rows.
        let fallback = sampler.measure(perCore: nil, aggregate: ticks(150, 150), uptime: 6)
        XCTAssertEqual(fallback.usagePercent ?? -1, 50, accuracy: 0.0001)
        XCTAssertNil(fallback.cores)
        sampler.reset()
        XCTAssertNil(sampler.baseline)
    }

    func testPerCoreSampleCarriesTheSamplersCounts() {
        let sampler = CPUTickSampler(logicalCoreCount: 4, coreKinds: [.performance, .performance, .efficiency, .efficiency])
        let rows = [CPUCoreStats(index: 0, kind: .performance, usagePercent: 40)]
        let sample = PerCoreLoadReader.sample(timestamp: Date(timeIntervalSince1970: 0),
                                              measurement: CPUTickSampler.Measurement(usagePercent: 12, cores: rows), sampler: sampler)
        XCTAssertEqual(sample.usagePercent ?? -1, 12, accuracy: 0)
        XCTAssertEqual(sample.cores ?? [], rows)
        XCTAssertEqual(sample.performanceCoreCount, 2)
        XCTAssertEqual(sample.efficiencyCoreCount, 2)
        requireSendable(sample)
    }

    func testInterfaceRateSamplerUsesThePerInterfaceRules() {
        let sampler = NetworkRateSampler()
        let first = [InterfaceCounters(index: 4, received: 1_000, sent: 500, name: "en0", kind: .wifi),
                     InterfaceCounters(index: 7, received: 10, sent: 10, name: "en5", kind: .ethernet)]
        let initial = InterfaceRateReader.sample(timestamp: Date(), stats: sampler.measure(interfaces: first, uptime: 10))
        XCTAssertNil(initial.downloadBytesPerSecond)
        XCTAssertNil(initial.uploadBytesPerSecond)
        XCTAssertNil(initial.intervalSeconds)
        XCTAssertEqual(initial.interfaces?.map { $0.name } ?? [], ["en0", "en5"])
        // Too soon: no rates, baseline kept.
        XCTAssertNil(sampler.measure(interfaces: first, uptime: 10.05)?.downloadBytesPerSecond)
        XCTAssertEqual(sampler.baseline?.uptime ?? -1, 10, accuracy: 0)
        // 64-bit counters well past 2^32: plain deltas over a two-second window.
        let big: UInt64 = 5 << 32
        let second = [InterfaceCounters(index: 4, received: big, sent: 4_500, name: "en0", kind: .wifi),
                      InterfaceCounters(index: 7, received: 2_010, sent: 10, name: "en5", kind: .ethernet)]
        let rates = InterfaceRateReader.sample(timestamp: Date(), stats: sampler.measure(interfaces: second, uptime: 12))
        XCTAssertEqual(rates.downloadBytesPerSecond ?? -1, Double(big - 1_000 + 2_000) / 2, accuracy: 0.5)
        XCTAssertEqual(rates.uploadBytesPerSecond ?? -1, 2_000, accuracy: 0)
        XCTAssertEqual(rates.intervalSeconds ?? -1, 2, accuracy: 0)
        XCTAssertEqual(rates.interfaces?.first(where: { $0.name == "en5" })?.downloadBytesPerSecond ?? -1, 1_000, accuracy: 0)
        // en5 stepped backwards in download (it was re-created): the total download has no
        // rate, upload still has one; never a partial sum.
        let third = [InterfaceCounters(index: 4, received: big + 4_000, sent: 4_500, name: "en0", kind: .wifi),
                     InterfaceCounters(index: 7, received: 5, sent: 2_010, name: "en5", kind: .ethernet)]
        let reset = InterfaceRateReader.sample(timestamp: Date(), stats: sampler.measure(interfaces: third, uptime: 14))
        XCTAssertNil(reset.downloadBytesPerSecond)
        XCTAssertEqual(reset.uploadBytesPerSecond ?? -1, 1_000, accuracy: 0)
        XCTAssertEqual(reset.interfaces?.first(where: { $0.name == "en0" })?.downloadBytesPerSecond ?? -1, 2_000, accuracy: 0)
        // A failed listing: no interfaces, no rates, and the baseline is gone.
        let failed = InterfaceRateReader.sample(timestamp: Date(), stats: sampler.measure(interfaces: nil, uptime: 16))
        XCTAssertNil(failed.interfaces)
        XCTAssertNil(failed.downloadBytesPerSecond)
        XCTAssertNil(sampler.baseline)
        // No interface up: an empty list, not a failure, and no rates.
        let none = InterfaceRateReader.sample(timestamp: Date(), stats: sampler.measure(interfaces: [], uptime: 18))
        XCTAssertTrue(none.interfaces?.isEmpty ?? false)
        XCTAssertNil(none.downloadBytesPerSecond)
        sampler.reset()
        XCTAssertNil(sampler.baseline)
        requireSendable(none)
    }

    /// The background recorder reads `SystemReadParts.background`: every counter it charts,
    /// never the volume list, and it looks for new drives only now and then.
    func testBackgroundPartsLeaveOutVolumesAndLookForDrivesSlowly() {
        let background = SystemReadParts.background
        XCTAssertTrue(background.isSubset(of: .all))
        XCTAssertFalse(background.contains(.volumes))
        XCTAssertTrue(background.contains(.cpu) && background.contains(.memory) && background.contains(.network)
                      && background.contains(.diskIO) && background.contains(.gpu))
        XCTAssertEqual(SystemReadParts.all.subtracting(background), .volumes)
        requireSendable(background)
        let every = SystemReader.backgroundDriveRefreshInterval
        XCTAssertEqual(every, 60, accuracy: 0)
        XCTAssertFalse(SystemReader.refreshesDrives(now: 100, lastRefresh: nil))
        XCTAssertFalse(SystemReader.refreshesDrives(now: 100 + every - 1, lastRefresh: 100))
        XCTAssertTrue(SystemReader.refreshesDrives(now: 100 + every, lastRefresh: 100))
        XCTAssertTrue(SystemReader.refreshesDrives(now: 50, lastRefresh: 100))
        XCTAssertTrue(SystemReader.refreshesDrives(now: .nan, lastRefresh: 100))
    }
}
