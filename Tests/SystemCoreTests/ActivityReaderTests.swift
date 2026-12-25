import Foundation
@testable import SystemCore
#if !SYSTEM_STANDALONE
import XCTest
#endif

/// The activity decoders (sleep and wake, input idle time, thermal pressure, counts) and the
/// volumes' usage capacity with fixed values; `verifyLive` reads this Mac.
final class ActivityReaderTests: XCTestCase {
    private let boot = Date(timeIntervalSince1970: 1_797_000_000)

    func testSleepAndWakeAreKeptOnlySinceTheStart() {
        let sleep: Date = boot.addingTimeInterval(3_600)
        let wake: Date = boot.addingTimeInterval(7_200)
        let slept = ActivityMetrics.sleepWake(boot: boot, sleep: sleep, wake: wake)
        XCTAssertEqual(slept.lastSleep, sleep)
        XCTAssertEqual(slept.lastWake, wake)
        XCTAssertEqual(slept.awakeSince, wake)
        // The kernel keeps zero until the first sleep (read as nil): awake since the start.
        let never = ActivityMetrics.sleepWake(boot: boot, sleep: nil, wake: nil)
        XCTAssertNil(never.lastSleep)
        XCTAssertNil(never.lastWake)
        XCTAssertEqual(never.awakeSince, boot)
        // Times from before the start belong to no sleep of this run.
        let stale = ActivityMetrics.sleepWake(boot: boot, sleep: boot.addingTimeInterval(-60), wake: boot.addingTimeInterval(-30))
        XCTAssertNil(stale.lastSleep)
        XCTAssertNil(stale.lastWake)
        XCTAssertEqual(stale.awakeSince, boot)
        // A sleep after the last wake: the wake is still being written, so no awake period yet.
        XCTAssertNil(ActivityMetrics.sleepWake(boot: boot, sleep: wake, wake: sleep).awakeSince)
        XCTAssertNil(ActivityMetrics.sleepWake(boot: boot, sleep: sleep, wake: nil).awakeSince)
        XCTAssertEqual(ActivityMetrics.sleepWake(boot: nil, sleep: sleep, wake: wake).awakeSince, wake)
    }

    func testIdleTimeIsNanosecondsAsANumberOrEightBytes() {
        XCTAssertEqual(ActivityMetrics.idleSeconds(NSNumber(value: UInt64(4_786_372_333))) ?? -1, 4.786372333, accuracy: 1e-9)
        XCTAssertEqual(ActivityMetrics.idleSeconds(NSNumber(value: 0)) ?? -1, 0, accuracy: 0)
        var raw: UInt64 = UInt64(2_500_000_000).littleEndian
        let bytes = Data(bytes: &raw, count: 8)
        XCTAssertEqual(ActivityMetrics.idleSeconds(bytes) ?? -1, 2.5, accuracy: 1e-9)
        XCTAssertNil(ActivityMetrics.idleSeconds(Data([1, 2, 3])))
        XCTAssertNil(ActivityMetrics.idleSeconds(NSNumber(value: -5)))
        XCTAssertNil(ActivityMetrics.idleSeconds(NSNumber(value: true)))
        XCTAssertNil(ActivityMetrics.idleSeconds("12"))
        XCTAssertNil(ActivityMetrics.idleSeconds(nil))
        // Ten years and more is a counter that never started, not an idle Mac.
        XCTAssertNil(ActivityMetrics.idleSeconds(NSNumber(value: UInt64.max)))
    }

    func testThermalPressureIsOneOfTheFiveMacLevelsAndCountsArePositive() {
        let levels: [ThermalPressure?] = (0...4).map { ActivityMetrics.thermalPressure(UInt64($0)) }
        XCTAssertEqual(levels, [.nominal, .moderate, .heavy, .trapping, .sleeping])
        // Other platforms number their levels in tens; on a Mac such a value is not a level.
        XCTAssertNil(ActivityMetrics.thermalPressure(5))
        XCTAssertNil(ActivityMetrics.thermalPressure(10))
        XCTAssertEqual(ActivityMetrics.count(617), 617)
        XCTAssertNil(ActivityMetrics.count(0))
        XCTAssertNil(ActivityMetrics.count(-1))
    }

    func testActivityJSONIsStableAndOmitsUnknowns() throws {
        let activity = SystemActivity(timestamp: Date(timeIntervalSince1970: 0), bootTime: boot, lastSleep: boot.addingTimeInterval(3_600),
                                      lastWake: boot.addingTimeInterval(7_200), awakeSince: boot.addingTimeInterval(7_200),
                                      inputIdleSeconds: 4.5, thermalPressure: .moderate, processCount: 617, userProcessCount: 399)
        let line = String(decoding: try SnapshotJSON.line(activity), as: UTF8.self)
        let expected = #"{"awakeSince":"2026-12-11T16:40:00Z","bootTime":"2026-12-11T14:40:00Z","inputIdleSeconds":4.5,"lastSleep":"2026-12-11T15:40:00Z","lastWake":"2026-12-11T16:40:00Z","processCount":617,"thermalPressure":"moderate","timestamp":"1970-01-01T00:00:00Z","userProcessCount":399}"#
        XCTAssertEqual(line, expected + "\n")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(SystemActivity.self, from: Data(line.utf8)), activity)
        XCTAssertEqual(String(decoding: try SnapshotJSON.line(SystemActivity(timestamp: Date(timeIntervalSince1970: 0))), as: UTF8.self),
                       #"{"timestamp":"1970-01-01T00:00:00Z"}"# + "\n")
    }

    func testVolumeUsageCapacityIsAdditive() throws {
        let plain = VolumeStats(name: "Macintosh HD", fileSystem: "apfs", totalBytes: 10, freeBytes: 5, availableBytes: 4, isRoot: true, isRemovable: false)
        XCTAssertNil(plain.importantUsageAvailableBytes)
        XCTAssertFalse(String(decoding: try SnapshotJSON.line(plain), as: UTF8.self).contains("Usage"))
        // Between two queries the capacity follows the space available, so the purgeable part stays.
        XCTAssertEqual(SystemMetrics.shifted(140, from: 100, to: 70), 110)
        XCTAssertEqual(SystemMetrics.shifted(140, from: 100, to: 130), 170)
        XCTAssertEqual(SystemMetrics.shifted(10, from: 100, to: 70), 0)
        XCTAssertEqual(SystemMetrics.shifted(.max, from: 0, to: 1), .max)
        let rich = plain.withUsageCapacity(important: 6, opportunistic: 3)
        XCTAssertEqual(rich.importantUsageAvailableBytes, 6)
        XCTAssertEqual(rich.opportunisticUsageAvailableBytes, 3)
        XCTAssertEqual(rich.id, plain.id)
        XCTAssertEqual(rich.withUsageCapacity(important: nil, opportunistic: nil), plain)
        XCTAssertEqual(try JSONDecoder().decode(VolumeStats.self, from: try JSONEncoder().encode(rich)), rich)
        // JSON written before the fields existed still decodes.
        let old = #"{"name":"Backup","fileSystem":"apfs","totalBytes":10,"freeBytes":5,"availableBytes":4,"isRoot":false,"isRemovable":true}"#
        XCTAssertNil(try JSONDecoder().decode(VolumeStats.self, from: Data(old.utf8)).opportunisticUsageAvailableBytes)
    }

    /// Reads this Mac. Called by the standalone runner's --live mode only.
    static func verifyLive() throws {
        let reader = SystemActivityReader()
        _ = reader.read()
        let start = ProcessInfo.processInfo.systemUptime
        let activity = reader.read()
        let cost = ProcessInfo.processInfo.systemUptime - start
        XCTAssertTrue(activity.bootTime.map { $0 < Date() } ?? false)
        if let since = activity.awakeSince, let boot = activity.bootTime { XCTAssertTrue(since >= boot) }
        XCTAssertTrue(activity.awakeSince != nil)
        XCTAssertTrue(activity.inputIdleSeconds != nil)
        XCTAssertTrue(activity.thermalPressure != nil)
        XCTAssertTrue((activity.userProcessCount ?? 0) > 0)
        XCTAssertTrue((activity.processCount ?? 0) >= (activity.userProcessCount ?? 0))
        XCTAssertTrue((activity.threadCount ?? 0) >= (activity.processCount ?? 0))
        let system = SystemReader(volumeUsageCapacity: true)
        let capacityStart = ProcessInfo.processInfo.systemUptime
        let root = system.read(parts: .volumes).volumes?.first
        let capacityCost = ProcessInfo.processInfo.systemUptime - capacityStart
        XCTAssertTrue(root?.isRoot ?? false)
        XCTAssertTrue((root?.importantUsageAvailableBytes ?? 0) > 0)
        print("LIVE activity_read_us=\(Int(cost * 1_000_000)) volumes_with_usage_capacity_ms=\(Int(capacityCost * 1000))")
        print(String(decoding: try SnapshotJSON.pretty(activity), as: UTF8.self))
    }
}
