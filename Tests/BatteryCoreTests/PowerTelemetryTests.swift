import Foundation
@testable import BatteryCore
#if !BATTERY_STANDALONE
import XCTest
#endif

final class PowerTelemetryTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    /// A sample read on an M2 MacBook Air: on AC power, yet the battery carries the load.
    private let onAdapterButDischarging: [String: Any] = [
        "SystemLoad": 3259, "SystemPowerIn": 302, "BatteryPower": NSNumber(value: UInt64(18_446_744_073_709_548_659)),
        "SystemVoltageIn": 20_126, "SystemCurrentIn": 15, "UpdateTime": 1_799_999_970
    ]

    func testTelemetryConvertsMilliUnitsAndKeepsTheSign() {
        let telemetry = PowerTelemetryDecoder.decode(onAdapterButDischarging, now: now)
        XCTAssertEqual(telemetry?.systemLoadWatts ?? -1, 3.259, accuracy: 1e-9)
        XCTAssertEqual(telemetry?.adapterInputWatts ?? -1, 0.302, accuracy: 1e-9)
        XCTAssertEqual(telemetry?.batteryWatts ?? 0, -2.957, accuracy: 1e-9)
        XCTAssertEqual(telemetry?.adapterInputVoltageVolts ?? -1, 20.126, accuracy: 1e-9)
        XCTAssertEqual(telemetry?.adapterInputCurrentMA, 15)
        XCTAssertEqual(telemetry?.updatedAt, Date(timeIntervalSince1970: 1_799_999_970))
        // The identity the driver's numbers satisfy: load = adapter input - battery power.
        if let telemetry, let load = telemetry.systemLoadWatts, let input = telemetry.adapterInputWatts, let battery = telemetry.batteryWatts {
            XCTAssertEqual(load, input - battery, accuracy: 1e-9)
        }
        // Full and idle on the adapter: zero battery power is a measurement, not a gap.
        let idle = PowerTelemetryDecoder.decode(["SystemLoad": 998, "SystemPowerIn": 998, "BatteryPower": 0], now: now)
        XCTAssertEqual(idle?.batteryWatts, 0)
        XCTAssertEqual(idle?.systemLoadWatts ?? -1, 0.998, accuracy: 1e-9)
        XCTAssertNil(idle?.adapterInputVoltageVolts)
        XCTAssertNil(idle?.updatedAt)
        // Charging: power into the battery is positive.
        let charging = PowerTelemetryDecoder.decode(["SystemLoad": 8000, "SystemPowerIn": 28_000, "BatteryPower": 20_000], now: now)
        XCTAssertEqual(charging?.batteryWatts, 20)
    }

    func testSignedValuesArriveAsUnsignedBitPatterns() {
        // What the registry shows for -9040 mW.
        let pattern = NSNumber(value: UInt64(18_446_744_073_709_542_576))
        XCTAssertEqual(PowerTelemetryDecoder.decode(["BatteryPower": pattern], now: now)?.batteryWatts ?? 0, -9.04, accuracy: 1e-9)
        XCTAssertEqual(PowerTelemetryDecoder.decode(["BatteryPower": -9040], now: now)?.batteryWatts ?? 0, -9.04, accuracy: 1e-9)
        // The same pattern in a field that cannot be negative is out of range, not a huge load.
        XCTAssertNil(PowerTelemetryDecoder.decode(["SystemLoad": pattern], now: now))
        XCTAssertNil(PowerTelemetryDecoder.decode(["SystemLoad": 500, "SystemPowerIn": pattern], now: now)?.adapterInputWatts)
    }

    func testOutOfRangeAndNonIntegerValuesAreDropped() {
        for invalid: Any in [-1, 1_000_001, 12.5, true, "998", Double.nan, NSNull()] {
            let telemetry = PowerTelemetryDecoder.decode(["SystemLoad": invalid, "SystemPowerIn": 500], now: now)
            XCTAssertNil(telemetry?.systemLoadWatts)
            // One bad field does not take the others with it.
            XCTAssertEqual(telemetry?.adapterInputWatts, 0.5)
        }
        for invalid: Any in [-1_000_001, 1_000_001, false, 3.5] {
            XCTAssertNil(PowerTelemetryDecoder.decode(["SystemLoad": 500, "BatteryPower": invalid], now: now)?.batteryWatts)
        }
        let limits = PowerTelemetryDecoder.decode(["SystemLoad": 1_000_000, "SystemPowerIn": 0, "BatteryPower": -1_000_000,
                                                   "SystemVoltageIn": 60_000, "SystemCurrentIn": 20_000], now: now)
        XCTAssertEqual(limits?.systemLoadWatts, 1000)
        XCTAssertEqual(limits?.adapterInputWatts, 0)
        XCTAssertEqual(limits?.batteryWatts, -1000)
        XCTAssertEqual(limits?.adapterInputVoltageVolts, 60)
        XCTAssertEqual(limits?.adapterInputCurrentMA, 20_000)
        let beyond = PowerTelemetryDecoder.decode(["SystemLoad": 500, "SystemVoltageIn": 60_001, "SystemCurrentIn": -1], now: now)
        XCTAssertNil(beyond?.adapterInputVoltageVolts)
        XCTAssertNil(beyond?.adapterInputCurrentMA)
    }

    func testNoPowerValueMeansNoTelemetry() {
        XCTAssertNil(PowerTelemetryDecoder.decode([:], now: now))
        // Voltage, current and a time alone describe nothing: no row of zeros is made up.
        XCTAssertNil(PowerTelemetryDecoder.decode(["SystemVoltageIn": 20_000, "SystemCurrentIn": 50, "UpdateTime": 1_799_999_970], now: now))
        XCTAssertNil(PowerTelemetryDecoder.decode(["SystemLoad": "998", "SystemPowerIn": true], now: now))
        // Fields outside the allowlist are never looked at.
        XCTAssertEqual(PowerTelemetryDecoder.fields, ["SystemLoad", "SystemPowerIn", "BatteryPower", "SystemVoltageIn", "SystemCurrentIn"])
        XCTAssertNil(PowerTelemetryDecoder.decode(["AdapterEfficiencyLoss": 130, "WallEnergyEstimate": 147, "SystemEnergyConsumed": 277], now: now))
    }

    func testUpdateTimeMustBePlausible() {
        func updated(_ value: Any) -> Date? {
            PowerTelemetryDecoder.decode(["SystemLoad": 998, "UpdateTime": value], now: now)?.updatedAt
        }
        XCTAssertEqual(updated(1_799_999_970), Date(timeIntervalSince1970: 1_799_999_970))
        // A minute of slack for a clock that is being set, no more.
        XCTAssertEqual(updated(1_800_000_060), Date(timeIntervalSince1970: 1_800_000_060))
        XCTAssertNil(updated(1_800_000_061))
        for invalid: Any in [0, -5, 978_307_199, 1_799_999_970.5, true, "1799999970"] { XCTAssertNil(updated(invalid)) }
        // A missing time does not hide the measurements.
        XCTAssertEqual(PowerTelemetryDecoder.decode(["SystemLoad": 998, "UpdateTime": 0], now: now)?.systemLoadWatts ?? -1, 0.998, accuracy: 1e-9)
    }

    func testSnapshotCarriesTelemetryOnlyForAPresentBattery() {
        let source: [String: Any] = [
            "Type": "InternalBattery", "Is Present": true, "Current Capacity": 80, "Max Capacity": 100,
            "Power Source State": "AC Power", "Is Charging": false, "Is Charged": false
        ]
        let snapshot = BatteryDecoder.decode(powerSources: [source], registry: [:], date: now, powerTelemetry: onAdapterButDischarging)
        XCTAssertEqual(snapshot.systemPower?.systemLoadWatts ?? -1, 3.259, accuracy: 1e-9)
        XCTAssertEqual(snapshot.systemPower?.batteryWatts ?? 0, -2.957, accuracy: 1e-9)
        XCTAssertTrue(snapshot.limitations.contains { $0.contains("13 to 60 seconds") })
        // On AC power and not charging: the telemetry shows who really carries the load.
        XCTAssertEqual(snapshot.powerSource, "AC Power")
        XCTAssertEqual(snapshot.isCharging, false)
        let without = BatteryDecoder.decode(powerSources: [source], registry: [:], date: now)
        XCTAssertNil(without.systemPower)
        XCTAssertFalse(without.limitations.contains { $0.contains("13 to 60 seconds") })
        // Telemetry never turns an absent or unreadable battery into a present one.
        let absent = BatteryDecoder.decode(powerSources: [], registry: [:], date: now, powerTelemetry: onAdapterButDischarging)
        XCTAssertEqual(absent.availability, .absent)
        XCTAssertNil(absent.systemPower)
        let failed = BatteryDecoder.decode(powerSources: [], registry: [:], date: now, readErrors: [.powerSourcesUnavailable],
                                           powerTelemetry: onAdapterButDischarging)
        XCTAssertEqual(failed.availability, .unknown)
        XCTAssertNil(failed.systemPower)
    }

    func testContainerReadsAreSkippedOnlyWhenDecodeWouldNotUseThem() {
        // Both top-level capacities valid: the BatteryData container is not needed.
        XCTAssertFalse(BatteryDecoder.needsBatteryData(registry: ["AppleRawMaxCapacity": 3766, "DesignCapacity": 4563]))
        // macOS 27 on Apple Silicon publishes neither at the top level.
        XCTAssertTrue(BatteryDecoder.needsBatteryData(registry: ["MaxCapacity": 100, "CycleCount": 597]))
        XCTAssertTrue(BatteryDecoder.needsBatteryData(registry: ["AppleRawMaxCapacity": 3766]))
        XCTAssertTrue(BatteryDecoder.needsBatteryData(registry: ["DesignCapacity": 4563]))
        // A value `decode` would reject counts as missing, so the fallback still happens.
        XCTAssertTrue(BatteryDecoder.needsBatteryData(registry: ["AppleRawMaxCapacity": 3766, "DesignCapacity": 100_001]))
        XCTAssertTrue(BatteryDecoder.needsBatteryData(registry: ["AppleRawMaxCapacity": true, "DesignCapacity": 4563]))
        XCTAssertTrue(BatteryDecoder.needsBatteryData(registry: [:]))

        let withTemperature: [String: Any] = ["Type": "InternalBattery", "Is Present": true, "Temperature": 29.5]
        let withoutTemperature: [String: Any] = ["Type": "InternalBattery", "Is Present": true]
        XCTAssertFalse(BatteryDecoder.needsPackTemperature(powerSources: [withTemperature]))
        XCTAssertTrue(BatteryDecoder.needsPackTemperature(powerSources: [withoutTemperature]))
        XCTAssertTrue(BatteryDecoder.needsPackTemperature(powerSources: []))
        // Out of range, or on a source `decode` does not describe: still needed.
        XCTAssertTrue(BatteryDecoder.needsPackTemperature(powerSources: [["Type": "InternalBattery", "Is Present": true, "Temperature": 150]]))
        XCTAssertTrue(BatteryDecoder.needsPackTemperature(powerSources: [["Type": "UPS", "Temperature": 29.5], withoutTemperature]))
        XCTAssertTrue(BatteryDecoder.needsPackTemperature(powerSources: [
            ["Type": "InternalBattery", "Is Present": false, "Temperature": 29.5], withoutTemperature
        ]))
        // The rule and the decoder agree: whenever the pack is skipped, decode used the public value.
        let pack: [String: Any] = ["BatteryPackData": ["Temperature": 3100]]
        XCTAssertEqual(BatteryDecoder.decode(powerSources: [withTemperature], registry: pack, date: now).temperatureCelsius, 29.5)
        XCTAssertEqual(BatteryDecoder.decode(powerSources: [withTemperature], registry: [:], date: now).temperatureCelsius, 29.5)
        XCTAssertEqual(BatteryDecoder.decode(powerSources: [withoutTemperature], registry: pack, date: now).temperatureCelsius, 31)
    }

    /// The recorder's battery power: the battery service's two values with the decoder's checks,
    /// so the chart and the Power tile agree.
    func testNarrowPowerReadKeepsTheDecodersChecks() {
        XCTAssertEqual(BatteryReader.power(voltage: 12_504, amperage: -163) ?? 0, -2.038152, accuracy: 1e-9)
        XCTAssertEqual(BatteryReader.power(voltage: NSNumber(value: 12_000), amperage: NSNumber(value: 1_500)), 18)
        XCTAssertEqual(BatteryReader.power(voltage: 12_000, amperage: 0), 0)
        XCTAssertNil(BatteryReader.power(voltage: 40_000, amperage: 100))
        XCTAssertNil(BatteryReader.power(voltage: -1, amperage: 100))
        XCTAssertNil(BatteryReader.power(voltage: 12_000, amperage: 1.5))
        XCTAssertNil(BatteryReader.power(voltage: 12_000, amperage: 30_001))
        XCTAssertNil(BatteryReader.power(voltage: kCFBooleanTrue as Any, amperage: 100))
        XCTAssertNil(BatteryReader.power(voltage: 12_000, amperage: "100"))
        XCTAssertNil(BatteryReader.power(voltage: nil, amperage: 100))
        let source: [String: Any] = ["Type": "InternalBattery", "Is Present": true, "Power Source State": "Battery Power"]
        let decoded = BatteryDecoder.decode(powerSources: [source], registry: ["Voltage": 12_504, "Amperage": -163], date: now)
        XCTAssertEqual(decoded.powerWatts, BatteryReader.power(voltage: 12_504, amperage: -163))
    }

    func testSystemPowerRoundTripsAndOldJSONStillDecodes() throws {
        let old = Data("{\"timestamp\":0,\"isPresent\":true,\"powerSource\":\"AC Power\",\"limitations\":[]}".utf8)
        let decoded = try JSONDecoder().decode(BatterySnapshot.self, from: old)
        XCTAssertNil(decoded.systemPower)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self).contains("systemPower"))
        let telemetry = SystemPowerTelemetry(systemLoadWatts: 3.259, adapterInputWatts: 0.302, batteryWatts: -2.957,
                                             adapterInputVoltageVolts: 20.126, adapterInputCurrentMA: 15,
                                             updatedAt: Date(timeIntervalSince1970: 1_799_999_970))
        let snapshot = BatterySnapshot(timestamp: now, isPresent: true, powerSource: "AC Power", systemPower: telemetry)
        let data = try JSONEncoder().encode(snapshot)
        XCTAssertEqual(try JSONDecoder().decode(BatterySnapshot.self, from: data), snapshot)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("\"systemPower\":{"))
        XCTAssertTrue(text.contains("\"batteryWatts\":-2.957"))
        // Unknown members are left out, not written as zero.
        let partial = String(decoding: try JSONEncoder().encode(SystemPowerTelemetry(systemLoadWatts: 1)), as: UTF8.self)
        XCTAssertEqual(partial, "{\"systemLoadWatts\":1}")
    }
}
