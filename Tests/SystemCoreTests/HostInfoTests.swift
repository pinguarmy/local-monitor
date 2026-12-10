import Foundation
@testable import SystemCore
#if !SYSTEM_STANDALONE
import XCTest
#endif

final class HostInfoTests: XCTestCase {
    private func bytes(_ text: String, terminated: Bool = true) -> [UInt8] {
        Array(text.utf8) + (terminated ? [0] : [])
    }

    func testTextKeepsDisplayStringsAndRejectsGarbage() {
        XCTAssertEqual(HostFacts.text(bytes("Apple M2")), "Apple M2")
        // Intel brand strings are padded with runs of spaces.
        XCTAssertEqual(HostFacts.text(bytes("Intel(R) Core(TM) i7-9750H  CPU @ 2.60GHz   ")), "Intel(R) Core(TM) i7-9750H CPU @ 2.60GHz")
        // Whatever follows the first NUL is ignored, and a missing terminator is accepted.
        XCTAssertEqual(HostFacts.text(bytes("Mac14,2") + Array("junk".utf8)), "Mac14,2")
        XCTAssertEqual(HostFacts.text(bytes("Apple M2", terminated: false)), "Apple M2")
        XCTAssertNil(HostFacts.text(nil))
        XCTAssertNil(HostFacts.text([]))
        XCTAssertNil(HostFacts.text([0]))
        XCTAssertNil(HostFacts.text(bytes("   ")))
        XCTAssertNil(HostFacts.text(bytes("line\nbreak")))
        XCTAssertNil(HostFacts.text(bytes("tab\tinside")))
        // Not UTF-8.
        XCTAssertNil(HostFacts.text([0xff, 0xfe, 0]))
        XCTAssertEqual(HostFacts.text(bytes(String(repeating: "x", count: 128)))?.count, 128)
        XCTAssertNil(HostFacts.text(bytes(String(repeating: "x", count: 129))))
    }

    func testTokensAcceptOnlyCodeCharacters() {
        XCTAssertEqual(HostFacts.token(bytes("27.0.1")), "27.0.1")
        XCTAssertEqual(HostFacts.token(bytes("26A434")), "26A434")
        XCTAssertEqual(HostFacts.token(bytes("Mac14,2"), extra: ",-_"), "Mac14,2")
        XCTAssertEqual(HostFacts.token(bytes("MacBookPro18,3"), extra: ",-_"), "MacBookPro18,3")
        // The comma is allowed only where the caller says so.
        XCTAssertNil(HostFacts.token(bytes("Mac14,2")))
        // Anything that could be free text (a name with spaces, a path, another script) is refused.
        XCTAssertNil(HostFacts.token(bytes("some words here")))
        XCTAssertNil(HostFacts.token(bytes("a/b")))
        XCTAssertNil(HostFacts.token(bytes("version\u{00e9}")))
        XCTAssertNil(HostFacts.token(bytes("١٢٣")))
        XCTAssertNil(HostFacts.token(bytes("")))
        XCTAssertNil(HostFacts.token(nil))
        XCTAssertEqual(HostFacts.token(bytes(String(repeating: "1", count: 48)))?.count, 48)
        XCTAssertNil(HostFacts.token(bytes(String(repeating: "1", count: 49))))
    }

    func testBootDateRejectsZeroFutureAndMalformedValues() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertEqual(HostFacts.bootDate(seconds: 1_799_000_000, microseconds: 500_000, now: now),
                       Date(timeIntervalSince1970: 1_799_000_000.5))
        XCTAssertEqual(HostFacts.bootDate(seconds: 1_799_000_000, microseconds: 0, now: now),
                       Date(timeIntervalSince1970: 1_799_000_000))
        // A zeroed structure is what a failed or unsupported read leaves behind.
        XCTAssertNil(HostFacts.bootDate(seconds: 0, microseconds: 0, now: now))
        XCTAssertNil(HostFacts.bootDate(seconds: -5, microseconds: 0, now: now))
        XCTAssertNil(HostFacts.bootDate(seconds: 978_307_200, microseconds: 0, now: now))
        XCTAssertNil(HostFacts.bootDate(seconds: 1_799_000_000, microseconds: 1_000_000, now: now))
        XCTAssertNil(HostFacts.bootDate(seconds: 1_799_000_000, microseconds: -1, now: now))
        // A minute of slack for a clock that is being set, no more.
        XCTAssertTrue(HostFacts.bootDate(seconds: 1_800_000_060, microseconds: 0, now: now) != nil)
        XCTAssertNil(HostFacts.bootDate(seconds: 1_800_000_061, microseconds: 0, now: now))
    }

    func testHostInfoRoundTripsAndOmitsUnknowns() throws {
        let info = HostInfo(chipName: "Apple M2", modelIdentifier: "Mac14,2", logicalCoreCount: 8, physicalCoreCount: 8,
                            performanceCoreCount: 4, efficiencyCoreCount: 4, memoryBytes: 8_589_934_592, osVersion: "27.0.1",
                            osBuild: "26A434", kernelRelease: "27.0.0", gpuCoreCount: 8,
                            bootTime: Date(timeIntervalSince1970: 1_795_000_000))
        let data = try SnapshotJSON.line(info)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(HostInfo.self, from: data), info)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"chipName\":\"Apple M2\""))
        XCTAssertTrue(text.contains("\"modelIdentifier\":\"Mac14,2\""))
        XCTAssertTrue(text.contains("\"memoryBytes\":8589934592"))
        // The type has no member that could carry the name of the machine or of its user.
        for forbidden in ["hostname", "computername", "username", "serial", "uuid"] {
            XCTAssertFalse(text.lowercased().contains(forbidden))
        }
        XCTAssertEqual(String(decoding: try SnapshotJSON.line(HostInfo()), as: UTF8.self), "{}\n")
        XCTAssertEqual(try decoder.decode(HostInfo.self, from: Data("{}".utf8)), HostInfo())
    }

    /// Reads the real machine. Called by the standalone runner's --live mode only.
    static func verifyLive() throws {
        let start = ProcessInfo.processInfo.systemUptime
        let info = HostInfoReader.read()
        let cost = ProcessInfo.processInfo.systemUptime - start
        XCTAssertTrue((info.logicalCoreCount ?? 0) > 0)
        XCTAssertTrue((info.physicalCoreCount ?? 0) > 0)
        XCTAssertTrue((info.memoryBytes ?? 0) > 0)
        XCTAssertTrue(info.chipName != nil && info.modelIdentifier != nil)
        XCTAssertTrue(info.osVersion != nil && info.osBuild != nil && info.kernelRelease != nil)
        XCTAssertTrue(info.bootTime.map { $0 < Date() } ?? false)
        if let performance = info.performanceCoreCount, let efficiency = info.efficiencyCoreCount, let logical = info.logicalCoreCount {
            XCTAssertEqual(performance + efficiency, logical)
        }
        XCTAssertEqual(HostInfoReader.read().modelIdentifier, info.modelIdentifier)
        print("LIVE host_read_ms=\(cost * 1000)")
        print(String(decoding: try SnapshotJSON.pretty(info), as: UTF8.self))
    }
}
