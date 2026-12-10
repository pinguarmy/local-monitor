import Foundation
import Darwin
@testable import BatteryCore
#if !BATTERY_STANDALONE
import XCTest
#endif

final class AccessoryBatteryTests: XCTestCase {
    // Shaped like what macOS 27 returns for a pair of AirPods Pro; every name and identifier
    // below is made up.
    private let earbuds: [String: Any] = [
        "Type": "Accessory Source", "Name": "Jordan\u{2019}s AirPods Pro", "Accessory Identifier": "AA-BB-CC-DD-EE-01",
        "Group Identifier": "GROUP-PRIVATE-1", "Accessory Category": "Headset", "Part Identifier": "Combined",
        "Transport Type": "Bluetooth LE", "Is Present": true, "Current Capacity": 80, "Max Capacity": 100,
        "Is Charging": true, "Power Source State": "Battery Power", "Low Warn Level": 20, "Vendor ID": 76, "Product ID": 8231,
        "Combined Parts": [
            ["Part Identifier": "Right", "Current Capacity": 85, "Max Capacity": 100, "Is Charging": true, "Accessory Identifier": "AA-BB-CC-DD-EE-03"],
            ["Part Identifier": "Left", "Current Capacity": 80, "Is Charging": false, "Name": "Jordan\u{2019}s left bud"]
        ] as [[String: Any]]
    ]
    private let chargingCase: [String: Any] = [
        "Type": "Accessory Source", "Name": "Jordan\u{2019}s AirPods Pro", "Accessory Identifier": "AA-BB-CC-DD-EE-02",
        "Group Identifier": "GROUP-PRIVATE-1", "Accessory Category": "Audio Battery Case", "Part Identifier": "Case",
        "Transport Type": "Bluetooth LE", "Is Present": true, "Current Capacity": 100, "Max Capacity": 100,
        "Is Charging": false, "Low Warn Level": 25
    ]
    private func accessory(_ category: String?, _ extra: [String: Any] = [:]) -> [String: Any] {
        var result: [String: Any] = ["Type": "Accessory Source", "Name": "Private Name", "Is Present": true, "Current Capacity": 55, "Max Capacity": 100]
        result["Accessory Category"] = category
        result.merge(extra) { _, new in new }
        return result
    }
    private func decode(_ descriptions: [[String: Any]]) -> [AccessoryBattery] {
        AccessoryBatteryDecoder.decode(descriptions.map { AccessoryBatteryDecoder.allowed($0 as NSDictionary) })
    }

    func testEarbudsDecodeWithBothSidesAndTheirCaseAsASecondEntry() {
        let result = decode([chargingCase, earbuds])
        XCTAssertEqual(result, [
            AccessoryBattery(id: "headphones-1", kind: .headphones, percent: 80, isCharging: true, parts: [
                AccessoryBatteryPart(side: .left, percent: 80, isCharging: false),
                AccessoryBatteryPart(side: .right, percent: 85, isCharging: true)
            ], name: "Jordan\u{2019}s AirPods Pro"),
            AccessoryBattery(id: "chargingCase-1", kind: .chargingCase, percent: 100, isCharging: false,
                             name: "Jordan\u{2019}s AirPods Pro")
        ])
        XCTAssertTrue(decode([]).isEmpty)
    }

    /// The rule changed: an accessory's name is now read and shown (cleaned, at most 64
    /// characters; `hidingNames()` removes it). Identifiers are still never copied out.
    func testOnlyAllowedFieldsSurviveAndNoIdentifierIsEverOutput() throws {
        let kept = AccessoryBatteryDecoder.allowed(earbuds as NSDictionary)
        XCTAssertEqual(Set(kept.keys), ["Type", "Transport Type", "Is Present", "Accessory Category", "Part Identifier",
                                        "Current Capacity", "Max Capacity", "Is Charging", "Combined Parts", "Name"])
        XCTAssertEqual(kept["Name"] as? String, "Jordan\u{2019}s AirPods Pro")
        for forbidden in ["Accessory Identifier", "Group Identifier", "Vendor ID", "Product ID", "Low Warn Level", "Power Source State"] {
            XCTAssertNil(kept[forbidden])
            XCTAssertFalse(AccessoryBatteryDecoder.allowedFields.contains(forbidden))
        }
        let parts = kept["Combined Parts"] as? [[String: Any]] ?? []
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(Set(parts.flatMap { $0.keys }), ["Part Identifier", "Current Capacity", "Max Capacity", "Is Charging"])
        // A long string is free text, not a category word: it is not kept even under an allowed key.
        let long = AccessoryBatteryDecoder.allowed(accessory(String(repeating: "x", count: 33)) as NSDictionary)
        XCTAssertNil(long["Accessory Category"])
        // Nothing that was dropped can come back through the decoder, whatever it is given.
        let snapshot = AccessoryBatterySnapshot(timestamp: Date(timeIntervalSince1970: 1_700_000_000), isAvailable: true,
                                                accessories: AccessoryBatteryDecoder.decode([earbuds, chargingCase]),
                                                limitations: AccessoryBatteryReader.limitations)
        let text = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        for secret in ["AA-BB", "GROUP-PRIVATE", "8231", "Bluetooth", "Headset", "left bud"] {
            XCTAssertFalse(text.contains(secret))
        }
        XCTAssertTrue(text.contains("AirPods Pro"))
        // Hidden names leave nothing of the name behind.
        let hidden = String(decoding: try JSONEncoder().encode(snapshot.hidingNames()), as: UTF8.self)
        XCTAssertFalse(hidden.contains("Jordan") || hidden.contains("AirPods"))
        XCTAssertEqual(snapshot.hidingNames().accessories.map { $0.kind }, snapshot.accessories.map { $0.kind })
        // A name is cleaned: line breaks and control characters out, at most 64 characters.
        XCTAssertEqual(AccessoryBatteryDecoder.cleanName(" Desk\nKeyboard\u{0} "), "Desk Keyboard")
        XCTAssertEqual(AccessoryBatteryDecoder.cleanName(String(repeating: "n", count: 90))?.count, 64)
        XCTAssertNil(AccessoryBatteryDecoder.cleanName(12))
        XCTAssertNil(AccessoryBatteryDecoder.cleanName("  "))
        XCTAssertEqual(try JSONDecoder().decode(AccessoryBatterySnapshot.self, from: JSONEncoder().encode(snapshot)), snapshot)
        let empty = AccessoryBatterySnapshot(timestamp: Date(timeIntervalSince1970: 0), isAvailable: false)
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(empty), as: UTF8.self).contains("\"accessories\":[]"))
    }

    func testKindComesFromFixedWordsAndFallsBackToAccessory() {
        func kind(_ category: String?, part: String? = nil, hasSides: Bool = false) -> AccessoryKind {
            AccessoryBatteryDecoder.kind(category: category, part: part, hasSides: hasSides)
        }
        // The two categories seen on a real Mac.
        XCTAssertEqual(kind("Headset"), .headphones)
        XCTAssertEqual(kind("Audio Battery Case"), .chargingCase)
        XCTAssertEqual(kind("Headphone"), .headphones)
        XCTAssertEqual(kind("Keyboard"), .keyboard)
        XCTAssertEqual(kind("Mouse"), .mouse)
        XCTAssertEqual(kind("Trackpad"), .trackpad)
        XCTAssertEqual(kind("Game Controller"), .gameController)
        XCTAssertEqual(kind("Speaker"), .speaker)
        XCTAssertEqual(kind("KEYBOARD"), .keyboard)
        // A category this reader does not know is not guessed from anything else.
        XCTAssertEqual(kind("Unknown"), .accessory)
        XCTAssertEqual(kind("Watch", part: "Case", hasSides: true), .accessory)
        // No category: the part says whether it is a case or a pair.
        XCTAssertEqual(kind(nil, part: "Case"), .chargingCase)
        XCTAssertEqual(kind(nil, part: "Combined", hasSides: true), .headphones)
        XCTAssertEqual(kind(nil, part: "Left"), .headphones)
        XCTAssertEqual(kind("", part: "Right"), .headphones)
        XCTAssertEqual(kind(nil), .accessory)
        XCTAssertEqual(kind(nil, part: "Single"), .accessory)
        // The kind never comes from the name: an unknown kind is just "accessory", and the name rides along.
        XCTAssertEqual(decode([accessory(nil)]), [AccessoryBattery(id: "accessory-1", kind: .accessory, percent: 55,
                                                                   name: "Private Name")])
        XCTAssertEqual(AccessoryKind.chargingCase.rawValue, "chargingCase")
    }

    func testPercentRulesAndAbsentOrInternalSourcesAreSkipped() {
        XCTAssertEqual(AccessoryBatteryDecoder.percent(current: 80, maximum: 100), 80)
        XCTAssertEqual(AccessoryBatteryDecoder.percent(current: 1, maximum: 3), 33)
        XCTAssertEqual(AccessoryBatteryDecoder.percent(current: 0, maximum: 100), 0)
        // Without a maximum the value is the percentage the system defines it to be.
        XCTAssertEqual(AccessoryBatteryDecoder.percent(current: 80, maximum: nil), 80)
        XCTAssertNil(AccessoryBatteryDecoder.percent(current: 3766, maximum: nil))
        XCTAssertNil(AccessoryBatteryDecoder.percent(current: 101, maximum: 100))
        for invalid: Any in [-1, true, "80", Double.nan, Double.infinity] {
            XCTAssertNil(AccessoryBatteryDecoder.percent(current: invalid, maximum: 100))
        }
        XCTAssertNil(AccessoryBatteryDecoder.percent(current: nil, maximum: 100))
        XCTAssertNil(AccessoryBatteryDecoder.percent(current: 80, maximum: 0))
        // Present defaults to yes; an entry that says it is absent, or has no charge, is left out.
        XCTAssertEqual(decode([accessory("Mouse", ["Is Present": false])]), [])
        XCTAssertEqual(decode([accessory("Mouse", ["Current Capacity": 500])]), [])
        var silent = accessory("Mouse")
        silent.removeValue(forKey: "Is Present")
        XCTAssertEqual(decode([silent]).count, 1)
        XCTAssertNil(decode([accessory("Mouse", ["Is Charging": "Yes"])]).first?.isCharging)
        XCTAssertEqual(decode([accessory("Mouse", ["Is Charging": 1])]).first?.isCharging, true)
        // The Mac's own battery and a UPS are not accessories, whatever list they arrive in.
        XCTAssertEqual(decode([accessory("Mouse", ["Type": "InternalBattery"])]), [])
        XCTAssertEqual(decode([accessory("Mouse", ["Type": "UPS"])]), [])
        XCTAssertEqual(decode([accessory("Mouse", ["Transport Type": "Internal"])]), [])
        // Earbuds that report only their halves are still listed; a half without a side or a
        // charge is dropped, and a side is never listed twice.
        func half(_ part: String, _ charge: Int) -> [String: Any] { ["Part Identifier": part, "Current Capacity": charge] }
        let entries: [Any] = [half("Left", 40), half("Left", 90), half("Middle", 50), half("Right", 400), "not a dictionary"]
        let halves: [String: Any] = ["Accessory Category": "Headset", "Combined Parts": entries]
        XCTAssertEqual(decode([halves]), [AccessoryBattery(id: "headphones-1", kind: .headphones, parts: [AccessoryBatteryPart(side: .left, percent: 40)])])
    }

    func testEntriesAreOrderedByKindWithStableIdentifiers() {
        let result = decode([accessory("Mouse", ["Current Capacity": 10]), accessory("Keyboard"), accessory(nil), chargingCase,
                             accessory("Mouse", ["Current Capacity": 20]), earbuds, accessory("Trackpad")])
        XCTAssertEqual(result.map { $0.id }, ["headphones-1", "chargingCase-1", "keyboard-1", "mouse-1", "mouse-2", "trackpad-1", "accessory-1"])
        // Two of a kind keep the system's order.
        XCTAssertEqual(result.filter { $0.kind == .mouse }.map { $0.percent }, [10, 20])
        XCTAssertEqual(Set(result.map { $0.id }).count, result.count)
    }

    func testMissingFunctionMakesTheReaderUnavailable() {
        let somewhere = UnsafeMutableRawPointer(bitPattern: 0x1000)
        XCTAssertEqual(AccessoryPowerSourceLibrary.symbolName, "IOPSCopyPowerSourcesByType")
        XCTAssertEqual(AccessoryPowerSourceLibrary.accessorySources, 4)
        var asked: [String] = []
        XCTAssertTrue(AccessoryPowerSourceLibrary.resolve(lookup: { _, name in asked.append(name); return somewhere }) != nil)
        XCTAssertEqual(asked, ["IOPSCopyPowerSourcesByType"])
        XCTAssertTrue(AccessoryPowerSourceLibrary.resolve(lookup: { _, _ in nil }) == nil)
        XCTAssertTrue(AccessoryPowerSourceLibrary.resolve(path: "/nonexistent/IOKit", lookup: { _, _ in somewhere }) == nil)
    }
}
