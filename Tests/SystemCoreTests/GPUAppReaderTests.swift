import Foundation
@testable import SystemCore
#if !SYSTEM_STANDALONE
import XCTest
#endif

/// GPU time per app with made-up GPU connections; `verifyLive` reads this Mac. Every name below
/// is invented.
final class GPUAppReaderTests: XCTestCase {
    /// A connection of the current user's process (in `group`, "app:Editor" or "exe:tool"), or of
    /// another user's when `group` is nil.
    private func client(_ id: UInt64, pid: Int32, nanoseconds: UInt64, group: String? = "app:Editor") -> GPUClient {
        GPUClient(entryID: id, pid: pid, gpuTimeNs: nanoseconds, isCurrentUser: group != nil, groupID: group,
                  groupName: group.map { String($0.dropFirst(4)) })
    }

    func testCreatorAndUsageValuesAreDecoded() {
        XCTAssertEqual(GPUAppMetrics.creatorPID("pid 412, WindowServer"), 412)
        XCTAssertEqual(GPUAppMetrics.creatorPID("pid 7, Name, With Commas"), 7)
        XCTAssertNil(GPUAppMetrics.creatorPID("pid x, Editor"))
        XCTAssertNil(GPUAppMetrics.creatorPID("pid 0, kernel"))
        XCTAssertNil(GPUAppMetrics.creatorPID("412, Editor"))
        XCTAssertNil(GPUAppMetrics.creatorPID(412))
        XCTAssertNil(GPUAppMetrics.creatorPID(nil))
        let first: [String: Any] = ["API": "Metal", "accumulatedGPUTime": NSNumber(value: UInt64(1_500)), "lastSubmittedTime": NSNumber(value: 9)]
        let second: [String: Any] = ["API": "Metal", "accumulatedGPUTime": NSNumber(value: UInt64(500))]
        XCTAssertEqual(GPUAppMetrics.gpuTime(appUsage: [first, second]), 2_000)
        XCTAssertEqual(GPUAppMetrics.gpuTime(appUsage: [[String: Any]]()), 0)
        // Values that are not counters add nothing; a value that is not a list publishes no time.
        let odd: [Any] = [["accumulatedGPUTime": NSNumber(value: true)], ["accumulatedGPUTime": NSNumber(value: -3)], "text"]
        XCTAssertEqual(GPUAppMetrics.gpuTime(appUsage: odd), 0)
        XCTAssertNil(GPUAppMetrics.gpuTime(appUsage: ["accumulatedGPUTime": 5]))
        XCTAssertNil(GPUAppMetrics.gpuTime(appUsage: nil))
    }

    func testFirstSweepIsTheBaselineAndOtherUsersAreOnlyCounted() {
        let clients: [GPUClient] = [client(5, pid: 100, nanoseconds: 1_000), client(6, pid: 50, nanoseconds: 9_000, group: nil),
                                    client(7, pid: 50, nanoseconds: 1, group: nil)]
        let first = GPUAppMetrics.snapshot(timestamp: Date(timeIntervalSince1970: 0), current: GPUClientSweep(uptime: 10, clients: clients),
                                           baseline: nil, limit: 5)
        XCTAssertTrue(first.isSupported)
        XCTAssertEqual(first.apps, [])
        XCTAssertEqual(first.appCount, 0)
        XCTAssertNil(first.intervalSeconds)
        XCTAssertEqual(first.otherUserProcessCount, 1)
    }

    func testSharesComeFromDifferencesAndConnectionsOpenedSince() {
        let earlier: [GPUClient] = [client(5, pid: 100, nanoseconds: 1_000_000_000), client(6, pid: 101, nanoseconds: 0),
                                    client(8, pid: 200, nanoseconds: 500, group: "exe:render"), client(9, pid: 50, nanoseconds: 7, group: nil)]
        let later: [GPUClient] = [
            client(5, pid: 100, nanoseconds: 1_400_000_000),
            client(6, pid: 101, nanoseconds: 100_000_000),
            // Went backwards: nothing.
            client(8, pid: 200, nanoseconds: 400, group: "exe:render"),
            // Opened after the baseline (a larger registry number): all of its time.
            client(12, pid: 300, nanoseconds: 200_000_000, group: "exe:tool"),
            // Not in the baseline yet older than it: its share of the window is unknown.
            client(7, pid: 301, nanoseconds: 300_000_000, group: "exe:missed"),
            client(13, pid: 50, nanoseconds: 999, group: nil)
        ]
        let baseline = GPUClientSweep(uptime: 10, clients: earlier)
        let current = GPUClientSweep(uptime: 12, clients: later)
        let snapshot = GPUAppMetrics.snapshot(timestamp: Date(timeIntervalSince1970: 0), current: current, baseline: baseline, limit: 5)
        XCTAssertEqual(snapshot.intervalSeconds ?? -1, 2, accuracy: 1e-9)
        XCTAssertEqual(snapshot.apps.map { $0.id }, ["app:Editor", "exe:tool"])
        XCTAssertEqual(snapshot.apps.map { $0.name }, ["Editor", "tool"])
        // Editor: 0.4 s + 0.1 s from two processes in 2 s; the tool: 0.2 s.
        XCTAssertEqual(snapshot.apps[0].gpuPercent, 25, accuracy: 1e-9)
        XCTAssertEqual(snapshot.apps[0].processCount, 2)
        XCTAssertEqual(snapshot.apps[1].gpuPercent, 10, accuracy: 1e-9)
        XCTAssertEqual(snapshot.appCount, 2)
        XCTAssertEqual(snapshot.otherUserProcessCount, 1)
        let cut = GPUAppMetrics.snapshot(timestamp: Date(timeIntervalSince1970: 0), current: current, baseline: baseline, limit: 1)
        XCTAssertEqual(cut.apps.map { $0.id }, ["app:Editor"])
        XCTAssertEqual(cut.appCount, 2)
        // A baseline without connections makes none of them new.
        let empty = GPUClientSweep(uptime: 10, clients: [])
        XCTAssertEqual(GPUAppMetrics.snapshot(timestamp: Date(), current: current, baseline: empty, limit: 5).apps, [])
    }

    func testGPUAppJSONCarriesNamesAndNoProcessDetails() throws {
        let usage = GPUAppUsage(id: "app:Editor", name: "Editor", processCount: 2, gpuPercent: 12.5)
        let snapshot = GPUAppSnapshot(timestamp: Date(timeIntervalSince1970: 0), isSupported: true, apps: [usage], appCount: 1,
                                      otherUserProcessCount: 3, intervalSeconds: 1, limitations: [])
        let line = String(decoding: try SnapshotJSON.line(snapshot), as: UTF8.self)
        let expected = #"{"appCount":1,"apps":[{"gpuPercent":12.5,"id":"app:Editor","name":"Editor","processCount":2}],"intervalSeconds":1,"isSupported":true,"limitations":[],"otherUserProcessCount":3,"timestamp":"1970-01-01T00:00:00Z"}"#
        XCTAssertEqual(line, expected + "\n")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(GPUAppSnapshot.self, from: Data(line.utf8)), snapshot)
    }

    /// Reads this Mac. Called by the standalone runner's --live mode only. Prints counts, not names.
    static func verifyLive() throws {
        let reader = GPUAppReader()
        _ = reader.read()
        Thread.sleep(forTimeInterval: 1)
        let start = ProcessInfo.processInfo.systemUptime
        let snapshot = reader.read(limit: 5)
        let cost = ProcessInfo.processInfo.systemUptime - start
        let warmStart = ProcessInfo.processInfo.systemUptime
        _ = reader.read(limit: 5)
        let warmCost = ProcessInfo.processInfo.systemUptime - warmStart
        if snapshot.isSupported {
            XCTAssertTrue((snapshot.intervalSeconds ?? 0) >= 1)
            XCTAssertTrue(snapshot.apps.count <= 5 && snapshot.appCount >= snapshot.apps.count)
            XCTAssertTrue(snapshot.apps.allSatisfy { $0.gpuPercent > 0 && !$0.name.contains("/") && !$0.id.contains("/") })
            XCTAssertEqual(snapshot.apps.map { $0.gpuPercent }, snapshot.apps.map { $0.gpuPercent }.sorted(by: >))
        }
        let total = snapshot.apps.reduce(0.0) { $0 + $1.gpuPercent }
        print("LIVE gpu_apps supported=\(snapshot.isSupported) apps=\(snapshot.appCount) others=\(snapshot.otherUserProcessCount) listed_percent=\(String(format: "%.1f", total)) read_us=\(Int(cost * 1_000_000)) warm_read_us=\(Int(warmCost * 1_000_000))")
    }
}
