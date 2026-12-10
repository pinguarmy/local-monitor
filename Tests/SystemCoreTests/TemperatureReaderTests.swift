import Foundation
import Darwin
@testable import SystemCore
#if !SYSTEM_STANDALONE
import XCTest
#endif

final class TemperatureReaderTests: XCTestCase {
    func testSensorNamesAreSortedIntoThreeGroups() {
        // The names an M2 MacBook Air lists.
        for name in ["PMU tdie1", "PMU tdie8", "PMU2 tdie3"] { XCTAssertEqual(TemperatureMetrics.kind(productName: name), .socDie) }
        XCTAssertEqual(TemperatureMetrics.kind(productName: "NAND CH0 temp"), .storage)
        XCTAssertEqual(TemperatureMetrics.kind(productName: "gas gauge battery"), .battery)
        // A constant calibration channel, board sensors that can read below zero, and a
        // sensor that never answers: none of them is a temperature to show.
        for name in ["PMU tcal", "PMU2 tcal", "PMU tdev1", "PMU2 tdev7", "als-temp"] { XCTAssertNil(TemperatureMetrics.kind(productName: name)) }
        // The names of the M1 generation, as the open-source Stats project lists them.
        for name in ["pACC MTR Temp Sensor0", "eACC MTR Temp Sensor3", "SOC MTR Temp Sensor1", "GPU MTR Temp Sensor4"] {
            XCTAssertEqual(TemperatureMetrics.kind(productName: name), .socDie)
        }
        XCTAssertNil(TemperatureMetrics.kind(productName: "ISP MTR Temp Sensor5"))
        XCTAssertNil(TemperatureMetrics.kind(productName: nil))
        XCTAssertNil(TemperatureMetrics.kind(productName: ""))
        XCTAssertNil(TemperatureMetrics.kind(productName: "Keyboard"))
        XCTAssertNil(TemperatureMetrics.kind(productName: String(repeating: "tdie", count: 17)))
    }

    func testOnlyPlausibleTemperaturesAreBelieved() {
        XCTAssertEqual(TemperatureMetrics.plausible(38.1), 38.1)
        XCTAssertEqual(TemperatureMetrics.plausible(0.1), 0.1)
        XCTAssertEqual(TemperatureMetrics.plausible(129.9), 129.9)
        // Unpopulated sensors answer just below zero; zero itself is what a failed read looks like.
        for value in [0, -1.6, -1.8, 130, 250, Double.nan, Double.infinity, -Double.infinity] {
            XCTAssertNil(TemperatureMetrics.plausible(value))
        }
    }

    func testDieSelectionKeepsTheHottestAndRotatesTheRest() {
        XCTAssertTrue(TemperatureMetrics.dieSelection(count: 0, lastValues: [], cursor: 0, budget: 4).indices.isEmpty)
        XCTAssertTrue(TemperatureMetrics.dieSelection(count: 8, lastValues: [], cursor: 0, budget: 0).indices.isEmpty)
        // No more sensors than the budget: all of them, every time.
        let few = TemperatureMetrics.dieSelection(count: 3, lastValues: [40, nil, 41], cursor: 2, budget: 4)
        XCTAssertEqual(few.indices, [0, 1, 2])
        XCTAssertEqual(few.nextCursor, 0)
        // The first sweep has a budget above the sensor count for the same reason.
        XCTAssertEqual(TemperatureMetrics.dieSelection(count: 16, lastValues: [], cursor: 0, budget: 32).indices, Array(0..<16))
        // Hottest two first, then two taking turns from the cursor, skipping the ones already chosen.
        let values: [Double?] = [40, 45, nil, 50, 41, nil, nil, 39]
        let mixed = TemperatureMetrics.dieSelection(count: 8, lastValues: values, cursor: 2, budget: 4)
        XCTAssertEqual(mixed.indices, [3, 1, 2, 4])
        XCTAssertEqual(mixed.nextCursor, 5)
        // Nothing known yet: a plain turn, wrapping at the end.
        let unknown = TemperatureMetrics.dieSelection(count: 8, lastValues: [Double?](repeating: nil, count: 8), cursor: 6, budget: 4)
        XCTAssertEqual(unknown.indices, [6, 7, 0, 1])
        XCTAssertEqual(unknown.nextCursor, 2)
        // Equal values: the lower index wins, so the choice never flips between two reads.
        let tied = TemperatureMetrics.dieSelection(count: 4, lastValues: [40, 40, 40, nil], cursor: 0, budget: 2)
        XCTAssertEqual(tied.indices, [0, 1])
        XCTAssertEqual(tied.nextCursor, 2)
        // A cursor outside the range is brought back into it.
        XCTAssertEqual(TemperatureMetrics.dieSelection(count: 8, lastValues: [], cursor: 9, budget: 4).indices, [1, 2, 3, 4])
        XCTAssertEqual(TemperatureMetrics.dieSelection(count: 8, lastValues: [], cursor: -1, budget: 4).indices, [7, 0, 1, 2])
        // Never an index twice, never one outside the sensors.
        XCTAssertEqual(Set(mixed.indices).count, 4)
        XCTAssertTrue(mixed.indices.allSatisfy { (0..<8).contains($0) })
    }

    func testRotationFindsANewHotSpotWithinAFewReads() {
        // Sixteen sensors at 40 °C; number 13 heats up to 70 °C after the first sweep.
        var temperatures = [Double](repeating: 40, count: 16)
        var last = [Double?](repeating: nil, count: 16)
        var cursor = 0
        func read(budget: Int) -> Double? {
            let selection = TemperatureMetrics.dieSelection(count: 16, lastValues: last, cursor: cursor, budget: budget)
            cursor = selection.nextCursor
            for index in selection.indices { last[index] = temperatures[index] }
            return selection.indices.map { temperatures[$0] }.max()
        }
        XCTAssertEqual(read(budget: 32), 40)
        temperatures[13] = 70
        var readsUntilFound = 0
        var maximum: Double?
        repeat {
            maximum = read(budget: TemperatureReader.dieSensorsPerRead)
            readsUntilFound += 1
        } while maximum != 70 && readsUntilFound < 20
        XCTAssertEqual(maximum, 70)
        XCTAssertTrue(readsUntilFound <= 8)
        // Once found it stays in every reading, so the maximum does not fall back.
        for _ in 0..<10 { XCTAssertEqual(read(budget: TemperatureReader.dieSensorsPerRead), 70) }
    }

    func testMissingSymbolMakesTheLibraryUnavailable() {
        let somewhere = UnsafeMutableRawPointer(bitPattern: 0x1000)
        XCTAssertEqual(HIDSensorLibrary.symbolNames.count, 6)
        // Every function found: the library exists (its functions are not called here).
        XCTAssertTrue(HIDSensorLibrary(resolve: { _, _ in somewhere }) != nil)
        // Any single one missing: no library, so nothing can be called.
        for missing in HIDSensorLibrary.symbolNames {
            XCTAssertTrue(HIDSensorLibrary(resolve: { _, name in name == missing ? nil : somewhere }) == nil)
        }
        XCTAssertTrue(HIDSensorLibrary(path: "/nonexistent/IOKit", resolve: { _, _ in somewhere }) == nil)
        XCTAssertEqual(HIDSensorLibrary.temperatureField, 983_040)
    }

    func testTemperatureSnapshotRoundTripsAndOmitsUnknowns() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let snapshot = TemperatureSnapshot(timestamp: date, status: .available, socCelsius: 45.9, storageCelsius: 30, batteryCelsius: nil,
                                           limitations: TemperatureReader.limitations)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(TemperatureSnapshot.self, from: SnapshotJSON.line(snapshot)), snapshot)
        let unavailable = TemperatureSnapshot(timestamp: date, status: .unavailable)
        XCTAssertEqual(String(decoding: try SnapshotJSON.line(unavailable), as: UTF8.self),
                       "{\"limitations\":[],\"status\":\"unavailable\",\"timestamp\":\"2023-11-14T22:13:20Z\"}\n")
        XCTAssertEqual(TemperatureStatus.unsupported.rawValue, "unsupported")
        XCTAssertTrue(TemperatureReader.limitations.contains { $0.contains("undocumented") })
        XCTAssertEqual(TemperatureReader.dieSensorsPerRead, 4)
    }

    /// Reads the real sensors. Called by the standalone runner's --live mode only.
    static func verifyLive() throws {
        let reader = TemperatureReader()
        var costs: [Double] = []
        var snapshots: [TemperatureSnapshot] = []
        for _ in 0..<6 {
            let start = ProcessInfo.processInfo.systemUptime
            snapshots.append(reader.read())
            costs.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        }
        for snapshot in snapshots {
            for value in [snapshot.socCelsius, snapshot.storageCelsius, snapshot.batteryCelsius] {
                if let value { XCTAssertTrue(value > 0 && value < 130) }
            }
            let hasValue = snapshot.socCelsius != nil || snapshot.storageCelsius != nil || snapshot.batteryCelsius != nil
            XCTAssertEqual(hasValue, snapshot.status == .available)
        }
        #if arch(arm64)
        XCTAssertTrue(snapshots.allSatisfy { $0.status != .unsupported })
        #else
        XCTAssertTrue(snapshots.allSatisfy { $0.status == .unsupported })
        #endif
        reader.reset()
        XCTAssertEqual(reader.read().status, snapshots[0].status)
        print("LIVE sensor_read_ms=\(costs.map { String(format: "%.2f", $0) }.joined(separator: " "))")
        print(String(decoding: try SnapshotJSON.pretty(snapshots[snapshots.count - 1]), as: UTF8.self))
    }
}
