import Foundation
#if !DEVICE_STANDALONE
import XCTest
#endif
@testable import DeviceCore

final class DeviceDecoderTests: XCTestCase {
    private let phone: [String: Any] = ["ProductType": "iPhone16,1", "ProductVersion": "18.3", "DeviceClass": "iPhone"]

    func testFixturePhoneBattery() {
        let value = DeviceDecoder.decode(product: phone, battery: [
            "BatteryCurrentCapacity": 73, "BatteryIsCharging": true,
            "FullyCharged": false, "ExternalConnected": true
        ], ordinal: 1)
        XCTAssertEqual(value?.kind, .iPhone)
        XCTAssertEqual(value?.productType, "iPhone16,1")
        XCTAssertEqual(value?.productVersion, "18.3")
        XCTAssertEqual(value?.batteryPercentage, 73)
        XCTAssertEqual(value?.chargingState, .charging)
        XCTAssertEqual(value?.externalPowerConnected, true)
    }

    func testFixturePadFullAndUnknownState() {
        let pad: [String: Any] = ["ProductType": "iPad14,6", "ProductVersion": "18.2.1"]
        let full = DeviceDecoder.decode(product: pad, battery: ["BatteryCurrentCapacity": 100, "FullyCharged": true], ordinal: 2)
        XCTAssertEqual(full?.kind, .iPad)
        XCTAssertEqual(full?.chargingState, .full)
        XCTAssertEqual(full?.id, "device-2")
        let unknown = DeviceDecoder.decode(product: pad, battery: ["ExternalConnected": true], ordinal: 1)
        XCTAssertNil(unknown?.chargingState)
        XCTAssertNil(unknown?.batteryPercentage)
        let notCharging = DeviceDecoder.decode(product: pad, battery: ["BatteryIsCharging": false], ordinal: 1)
        XCTAssertEqual(notCharging?.chargingState, .notCharging)
    }

    func testInvalidAndAmbiguousValuesStayAbsent() {
        for invalid: Any in [-1, 101, 10.5, true, "73", Double.infinity, Double.nan] {
            XCTAssertNil(DeviceDecoder.decode(product: phone, battery: ["BatteryCurrentCapacity": invalid], ordinal: 1)?.batteryPercentage)
        }
        let malformed = DeviceDecoder.decode(product: phone, battery: ["BatteryIsCharging": 1, "ExternalConnected": "true"], ordinal: 1)
        XCTAssertNil(malformed?.chargingState)
        XCTAssertNil(malformed?.externalPowerConnected)
        XCTAssertEqual(DeviceDecoder.decode(product: phone, battery: ["BatteryCurrentCapacity": 0], ordinal: 1)?.batteryPercentage, 0)
    }

    func testUnverifiedExtendedTelemetryNeverGuessed() {
        let value = DeviceDecoder.decode(product: phone, battery: [
            "Temperature": 2980, "CycleCount": 200, "DesignCapacity": 3000,
            "FullChargeCapacity": 2900, "CPUUsage": 97
        ], ordinal: 1)
        XCTAssertNil(value?.temperatureCelsius)
        XCTAssertNil(value?.cycleCount)
        XCTAssertNil(value?.designCapacityMAh)
        XCTAssertNil(value?.fullChargeCapacityMAh)
    }

    func testUnsupportedDeviceAndSanitization() {
        XCTAssertNil(DeviceDecoder.decode(product: ["ProductType": "AppleTV6,2", "DeviceClass": "AppleTV"], battery: [:], ordinal: 1))
        let malformed = DeviceDecoder.decode(product: ["ProductType": "PRIVATE_SENTINEL", "ProductVersion": "PRIVATE_SENTINEL", "DeviceClass": "iPhone"], battery: [:], ordinal: 1)
        XCTAssertEqual(malformed?.kind, .iPhone)
        XCTAssertNil(malformed?.productType)
        XCTAssertNil(malformed?.productVersion)
    }

    /// The rule changed: the device's own name (lockdown DeviceName) is now read and shown,
    /// and `hidingNames()` removes it. Every identifier stays out, whatever the reply holds.
    func testPrivacyAndCodable() throws {
        var product = phone
        for key in ["SerialNumber", "UniqueDeviceID", "UniqueChipID", "PairRecord", "PhoneNumber", "WiFiAddress",
                    "BluetoothAddress", "EthernetAddress", "IntegratedCircuitCardIdentity"] { product[key] = "PRIVATE_SENTINEL" }
        product["DeviceName"] = "Work\u{2019}s iPhone\n"
        let value = DeviceDecoder.decode(product: product, battery: ["BatteryCurrentCapacity": 50, "SerialNumber": "PRIVATE_SENTINEL"],
                                         ordinal: 1, transport: .wifi)!
        XCTAssertEqual(value.name, "Work\u{2019}s iPhone")
        XCTAssertEqual(value.transport, .wifi)
        let snapshot = DeviceSnapshot(status: .available, devices: [value], frameworkLoaded: true, message: "fixture")
        let data = try JSONEncoder().encode(snapshot)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("PRIVATE_SENTINEL"))
        XCTAssertTrue(text.contains("iPhone") && text.contains(#""transport":"wifi""#))
        XCTAssertEqual(try JSONDecoder().decode(DeviceSnapshot.self, from: data), snapshot)
        let hidden = snapshot.hidingNames()
        XCTAssertNil(hidden.devices.first?.name)
        XCTAssertEqual(hidden.devices.first?.transport, .wifi)
        XCTAssertEqual(hidden.devices.first?.batteryPercentage, 50)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(hidden), as: UTF8.self).contains("Work"))
        // A stale card keeps its name and transport.
        XCTAssertEqual(value.markedStale(reason: .timedOut).name, value.name)
        XCTAssertEqual(value.markedStale(reason: .timedOut).transport, .wifi)
        // Old JSON without the new keys still decodes.
        let legacy = Data(#"{"id":"device-1","kind":"iPhone"}"#.utf8)
        let decoded = try JSONDecoder().decode(ConnectedDeviceSnapshot.self, from: legacy)
        XCTAssertNil(decoded.name)
        XCTAssertNil(decoded.transport)
        XCTAssertEqual(DeviceReadStatus.timedOut.rawValue, "timedOut")
    }

    func testNativeFailureCategories() {
        XCTAssertEqual(DeviceNativeFailure.status(for: Int32(bitPattern: 0xe800001a)), .requiresUnlockAndTrust)
        XCTAssertEqual(DeviceNativeFailure.status(for: Int32(bitPattern: 0xe8000025)), .requiresUnlockAndTrust)
        XCTAssertEqual(DeviceNativeFailure.status(for: Int32(bitPattern: 0xe8000096)), .requiresUnlockAndTrust)
        XCTAssertEqual(DeviceNativeFailure.status(for: Int32(bitPattern: 0xe800000c)), .timedOut)
        XCTAssertEqual(DeviceNativeFailure.status(for: -1), .unavailable)
    }

    /// Synthetic fixture: whitelisted keys in BatteryData, centi-C and mAh.
    /// Values are invented test data, not a captured device response.
    func testPackFullValuesDecodeAvailable() {
        let value = DeviceDecoder.decode(product: phone, battery: [
            "BatteryCurrentCapacity": 96, "BatteryIsCharging": false, "ExternalConnected": true
        ], diagnostics: .values([
            "Temperature": 3025, "VirtualTemperature": 2900, "CycleCount": 42,
            "DesignCapacity": 4000, "NominalChargeCapacity": 3900, "AppleRawMaxCapacity": 3950
        ]), ordinal: 1)!
        XCTAssertTrue(value.temperatureCelsius.map { abs($0 - 30.25) < 1e-9 } ?? false)
        XCTAssertEqual(value.cycleCount, 42)
        XCTAssertEqual(value.designCapacityMAh, 4000)
        XCTAssertEqual(value.fullChargeCapacityMAh, 3950)
        XCTAssertEqual(value.batteryDetailsStatus, "available")
        XCTAssertEqual(value.batteryDetailsSource, "diagnostics_relay IORegistry AppleSmartBatteryPack.BatteryData")
        XCTAssertEqual(value.batteryPercentage, 96)
        XCTAssertEqual(value.chargingState, .notCharging)
    }

    /// Top-level percentage lookalikes from the class entry must never become mAh,
    /// even when they arrive under capacity-sounding names.
    func testPackPercentKeysNeverBecomeMAh() {
        let value = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
            "CycleCount": 42, "MaxCapacity": 100, "FullChargeCapacity": 100, "CurrentCapacity": 100
        ]), ordinal: 1)!
        XCTAssertEqual(value.cycleCount, 42)
        XCTAssertNil(value.designCapacityMAh)
        XCTAssertNil(value.fullChargeCapacityMAh)
        XCTAssertNil(value.temperatureCelsius)
        XCTAssertEqual(value.batteryDetailsStatus, "partial")
    }

    /// VirtualTemperature is extracted but never mapped onto the physical temperature field.
    func testPackVirtualTemperatureNeverMapsToPhysical() {
        let value = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
            "VirtualTemperature": 2900, "CycleCount": 42
        ]), ordinal: 1)!
        XCTAssertNil(value.temperatureCelsius)
        XCTAssertEqual(value.cycleCount, 42)
        XCTAssertEqual(value.batteryDetailsStatus, "partial")
    }

    func testPackInvalidTemperatureRejected() {
        for invalid: NSNumber in [NSNumber(value: 99999), NSNumber(value: -5_000), NSNumber(value: 3025.5),
                                  NSNumber(value: true), NSNumber(value: Double.nan)] {
            let value = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
                "Temperature": invalid, "CycleCount": 42,
                "DesignCapacity": 4000, "AppleRawMaxCapacity": 3950
            ]), ordinal: 1)!
            XCTAssertNil(value.temperatureCelsius)
            XCTAssertEqual(value.cycleCount, 42)
            XCTAssertEqual(value.designCapacityMAh, 4000)
            XCTAssertEqual(value.batteryDetailsStatus, "partial")
        }
    }

    /// Capacity validation: design needs a plausible nameplate mAh; full may decay to 0 and
    /// is trusted from the nested mAh source; only absurd inflation or reference-less
    /// percentage-scale lookalikes are rejected. Design displays independently.
    func testPackZeroAndMismatchedCapacitiesRejected() {
        // Design 0 is implausible and dropped; the real nested full value still displays.
        let zeroDesign = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
            "DesignCapacity": 0, "AppleRawMaxCapacity": 3950
        ]), ordinal: 1)!
        XCTAssertNil(zeroDesign.designCapacityMAh)
        XCTAssertEqual(zeroDesign.fullChargeCapacityMAh, 3950)
        XCTAssertEqual(zeroDesign.batteryDetailsStatus, "partial")
        // Full over twice the nameplate is untrustworthy and dropped; design stays.
        let inflated = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
            "DesignCapacity": 4000, "AppleRawMaxCapacity": 10000
        ]), ordinal: 1)!
        XCTAssertEqual(inflated.designCapacityMAh, 4000)
        XCTAssertNil(inflated.fullChargeCapacityMAh)
        // A severely worn pack reporting 100 mAh or 0 mAh from the nested source is real data.
        let worn = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
            "DesignCapacity": 4000, "AppleRawMaxCapacity": 100
        ]), ordinal: 1)!
        XCTAssertEqual(worn.fullChargeCapacityMAh, 100)
        let dead = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
            "DesignCapacity": 4000, "AppleRawMaxCapacity": 0
        ]), ordinal: 1)!
        XCTAssertEqual(dead.fullChargeCapacityMAh, 0)
        // Percentage-scale pair (100/100): design rejected as implausible, and the
        // reference-less full under 500 is rejected as a percent lookalike.
        let percentPair = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
            "DesignCapacity": 100, "AppleRawMaxCapacity": 100
        ]), ordinal: 1)!
        XCTAssertNil(percentPair.designCapacityMAh)
        XCTAssertNil(percentPair.fullChargeCapacityMAh)
        XCTAssertEqual(percentPair.batteryDetailsStatus, "failed")
    }

    /// Gauge-learned NominalChargeCapacity is the documented fallback when the raw max is absent.
    func testPackNominalFallbackWhenRawMaxMissing() {
        let value = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
            "Temperature": 3025, "CycleCount": 42,
            "DesignCapacity": 4000, "NominalChargeCapacity": 3900
        ]), ordinal: 1)!
        XCTAssertEqual(value.fullChargeCapacityMAh, 3900)
        XCTAssertEqual(value.designCapacityMAh, 4000)
        XCTAssertEqual(value.batteryDetailsStatus, "available")
    }

    /// The reader copies whitelisted scalars from the explicit BatteryData path only.
    func testPackExtractionNestedPathOnly() {
        let response: [String: Any] = [
            "Status": "Success",
            "Diagnostics": ["IORegistry": [
                "Temperature": 9999, "MaxCapacity": 100, "DesignCapacity": 1,
                "Voltage": 9999, "InstantAmperage": 9999,
                "BatteryData": [
                    "Temperature": 3025, "CycleCount": 42, "MaxCapacity": 100,
                    "Amperage": -120, "SerialNumber": "PRIVATE_SENTINEL", "Serial": "PRIVATE_SENTINEL",
                    "BatteryPower": 7, "FilteredCurrent": 7
                ],
                "Other": ["DesignCapacity": 4000, "Voltage": 4000]
            ]]
        ]
        let values = DiagnosticsBatteryReader.extractPackValues(response: response)
        XCTAssertEqual(values.count, 3)
        XCTAssertEqual(values["Temperature"]?.intValue, 3025)
        XCTAssertEqual(values["CycleCount"]?.intValue, 42)
        XCTAssertEqual(values["Amperage"]?.intValue, -120)
        XCTAssertNil(values["DesignCapacity"])
        XCTAssertNil(values["MaxCapacity"])
        XCTAssertNil(values["Voltage"])
        XCTAssertNil(values["InstantAmperage"])
        XCTAssertNil(values["BatteryPower"])
        for broken: [String: Any] in [
            ["Status": "Success"],
            ["Diagnostics": ["IORegistry": [:]]],
            ["Diagnostics": ["IORegistry": ["BatteryData": "not-a-dict"]]],
            ["Diagnostics": "not-a-dict"]
        ] {
            XCTAssertTrue(DiagnosticsBatteryReader.extractPackValues(response: broken).isEmpty)
        }
    }

    func testDiagnosticsCycleCountFilled() {
        let value = DeviceDecoder.decode(product: phone, battery: [
            "BatteryCurrentCapacity": 33, "BatteryIsCharging": true, "ExternalConnected": true
        ], diagnostics: .values(["CycleCount": 42]), ordinal: 1)!
        XCTAssertEqual(value.cycleCount, 42)
        XCTAssertEqual(value.batteryDetailsStatus, "partial")
        XCTAssertEqual(value.batteryDetailsSource, "diagnostics_relay IORegistry AppleSmartBatteryPack.BatteryData")
        XCTAssertNil(value.temperatureCelsius)
        XCTAssertNil(value.designCapacityMAh)
        XCTAssertNil(value.fullChargeCapacityMAh)
        XCTAssertEqual(value.batteryPercentage, 33)
        XCTAssertEqual(value.chargingState, .charging)
    }

    func testDiagnosticsInvalidCycleRejectedAsFailed() {
        let invalids: [NSNumber] = [NSNumber(value: -1), NSNumber(value: 100_001), NSNumber(value: 1.5),
                                    NSNumber(value: true), NSNumber(value: Double.nan)]
        for invalid in invalids {
            let value = DeviceDecoder.decode(product: phone, battery: [:],
                                             diagnostics: .values(["CycleCount": invalid]), ordinal: 1)
            XCTAssertNil(value?.cycleCount)
            XCTAssertEqual(value?.batteryDetailsStatus, "failed")
            XCTAssertEqual(value?.batteryDetailsSource, "diagnostics_relay IORegistry AppleSmartBatteryPack.BatteryData")
        }
    }

    func testDiagnosticsFailedKeepsBasicAndNotAttemptedStaysNil() {
        let failed = DeviceDecoder.decode(product: phone, battery: [
            "BatteryCurrentCapacity": 55, "ExternalConnected": false
        ], diagnostics: .failed, ordinal: 1)!
        XCTAssertEqual(failed.batteryDetailsStatus, "failed")
        XCTAssertEqual(failed.batteryDetailsSource, "diagnostics_relay IORegistry AppleSmartBatteryPack.BatteryData")
        XCTAssertEqual(failed.batteryPercentage, 55)
        XCTAssertEqual(failed.externalPowerConnected, false)
        XCTAssertNil(failed.cycleCount)
        let skipped = DeviceDecoder.decode(product: phone, battery: ["BatteryCurrentCapacity": 55], ordinal: 1)!
        XCTAssertNil(skipped.batteryDetailsStatus)
        XCTAssertNil(skipped.batteryDetailsSource)
        XCTAssertNil(skipped.cycleCount)
    }

    /// Synthetic fixture with the key names of the macOS AppleSmartBatteryPack entry: voltage in
    /// mV and signed current in mA give battery-side watts with the sign of the current.
    func testPackChargingPowerDecodesWithSign() {
        let charging = DeviceDecoder.decode(product: phone, battery: ["ExternalConnected": true], diagnostics: .values([
            "Voltage": 4200, "InstantAmperage": 1500, "Amperage": 1400
        ]), ordinal: 1)!
        XCTAssertEqual(charging.batteryVoltageMillivolts, 4200)
        XCTAssertEqual(charging.batteryCurrentMilliamps, 1500)
        XCTAssertTrue(charging.batteryPowerWatts.map { abs($0 - 6.3) < 1e-9 } ?? false)
        // The power fields alone make the details "partial", never "available".
        XCTAssertEqual(charging.batteryDetailsStatus, "partial")
        let discharging = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
            "Voltage": 3800, "InstantAmperage": -500
        ]), ordinal: 1)!
        XCTAssertEqual(discharging.batteryCurrentMilliamps, -500)
        XCTAssertTrue(discharging.batteryPowerWatts.map { abs($0 + 1.9) < 1e-9 } ?? false)
        // A full, idle pack reports zero current: a real reading, and zero watts.
        let idle = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
            "Voltage": 4350, "InstantAmperage": 0
        ]), ordinal: 1)!
        XCTAssertEqual(idle.batteryCurrentMilliamps, 0)
        XCTAssertEqual(idle.batteryPowerWatts, 0)
        // The averaged Amperage stands in when the instantaneous value is missing or implausible.
        let averaged = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
            "Voltage": 4000, "Amperage": -250
        ]), ordinal: 1)!
        XCTAssertEqual(averaged.batteryCurrentMilliamps, -250)
        let fallback = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
            "Voltage": 4000, "InstantAmperage": 99_999, "Amperage": 800
        ]), ordinal: 1)!
        XCTAssertEqual(fallback.batteryCurrentMilliamps, 800)
        // One without the other: the present value is shown, the power is not guessed.
        let voltageOnly = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values(["Voltage": 4000]), ordinal: 1)!
        XCTAssertEqual(voltageOnly.batteryVoltageMillivolts, 4000)
        XCTAssertNil(voltageOnly.batteryCurrentMilliamps)
        XCTAssertNil(voltageOnly.batteryPowerWatts)
        let currentOnly = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values(["Amperage": 300]), ordinal: 1)!
        XCTAssertNil(currentOnly.batteryVoltageMillivolts)
        XCTAssertNil(currentOnly.batteryPowerWatts)
        // Without the diagnostics reply, or from the lockdown battery domain, nothing is taken.
        let none = DeviceDecoder.decode(product: phone, battery: ["Voltage": 4200, "InstantAmperage": 1500], ordinal: 1)!
        XCTAssertNil(none.batteryVoltageMillivolts)
        XCTAssertNil(none.batteryCurrentMilliamps)
        // The four health metrics still decide "available"; power fields ride along.
        let complete = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
            "Temperature": 3025, "CycleCount": 42, "DesignCapacity": 4000, "AppleRawMaxCapacity": 3950,
            "Voltage": 4200, "InstantAmperage": 1500
        ]), ordinal: 1)!
        XCTAssertEqual(complete.batteryDetailsStatus, "available")
        XCTAssertEqual(complete.batteryVoltageMillivolts, 4200)
    }

    /// Absent, mistyped or implausible voltage and current stay nil. A negative current that
    /// arrives as an unsigned two's-complement pattern is not reinterpreted.
    func testPackChargingPowerRejectsImplausibleValues() {
        let voltageRange = DeviceDecoder.batteryVoltageMillivoltRange
        let currentRange = DeviceDecoder.batteryCurrentMilliampRange
        XCTAssertEqual(voltageRange.lowerBound, 2_000)
        XCTAssertEqual(voltageRange.upperBound, 20_000)
        XCTAssertEqual(currentRange.lowerBound, -20_000)
        XCTAssertEqual(currentRange.upperBound, 20_000)
        let badVoltages: [NSNumber] = [NSNumber(value: 0), NSNumber(value: 1_999), NSNumber(value: 20_001),
                                       NSNumber(value: -4_200), NSNumber(value: 4200.5), NSNumber(value: true),
                                       NSNumber(value: Double.nan), NSNumber(value: 4)]
        for invalid in badVoltages {
            let value = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
                "Voltage": invalid, "InstantAmperage": 1000, "CycleCount": 42
            ]), ordinal: 1)!
            XCTAssertNil(value.batteryVoltageMillivolts)
            XCTAssertNil(value.batteryPowerWatts)
            XCTAssertEqual(value.batteryCurrentMilliamps, 1000)
            XCTAssertEqual(value.cycleCount, 42)
        }
        let badCurrents: [NSNumber] = [NSNumber(value: 20_001), NSNumber(value: -20_001), NSNumber(value: 100.5),
                                       NSNumber(value: true), NSNumber(value: Double.infinity),
                                       NSNumber(value: UInt32.max - 119), NSNumber(value: UInt64.max - 119),
                                       NSNumber(value: UInt16.max - 119)]
        for invalid in badCurrents {
            let value = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
                "Voltage": 4000, "InstantAmperage": invalid, "Amperage": invalid
            ]), ordinal: 1)!
            XCTAssertNil(value.batteryCurrentMilliamps)
            XCTAssertNil(value.batteryPowerWatts)
            XCTAssertEqual(value.batteryVoltageMillivolts, 4000)
        }
        for edge in [voltageRange.lowerBound, voltageRange.upperBound] {
            let value = DeviceDecoder.decode(product: phone, battery: [:],
                                             diagnostics: .values(["Voltage": NSNumber(value: edge)]), ordinal: 1)!
            XCTAssertEqual(value.batteryVoltageMillivolts, edge)
        }
        for edge in [currentRange.lowerBound, currentRange.upperBound] {
            let value = DeviceDecoder.decode(product: phone, battery: [:],
                                             diagnostics: .values(["InstantAmperage": NSNumber(value: edge)]), ordinal: 1)!
            XCTAssertEqual(value.batteryCurrentMilliamps, edge)
        }
        // Only implausible power values: nothing was decoded, so the details count as failed.
        let nothing = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values([
            "Voltage": 1, "InstantAmperage": 99_999
        ]), ordinal: 1)!
        XCTAssertEqual(nothing.batteryDetailsStatus, "failed")
    }

    /// From the adapter-details dictionary only three numbers are copied. It also carries a
    /// serial number and names; they are never looked at.
    func testAdapterDetailsCopiesNumbersOnly() throws {
        let menu: [[String: Any]] = [["MaxCurrent": 3000, "MaxVoltage": 5000]]
        let adapter: [String: Any] = [
            "Watts": 20, "AdapterVoltage": 9000, "Current": 2220,
            "SerialString": "PRIVATE_SENTINEL", "Name": "PRIVATE_SENTINEL", "Model": "PRIVATE_SENTINEL",
            "Manufacturer": "PRIVATE_SENTINEL", "Description": "PRIVATE_SENTINEL",
            "FwVersion": "PRIVATE_SENTINEL", "HwVersion": "PRIVATE_SENTINEL",
            "AdapterID": 28675, "FamilyCode": -536854518, "PMUConfiguration": 1490, "IsWireless": false,
            "UsbHvcMenu": menu
        ]
        let rawAdapters: [[String: Any]] = [["Watts": 96, "SerialString": "PRIVATE_SENTINEL"]]
        // An adapter dictionary nested somewhere else is not the entry's own and is not read.
        let nestedAdapter: [String: Any] = ["Watts": 96, "AdapterVoltage": 20000, "Current": 4800]
        let batteryData: [String: Any] = [
            "CycleCount": 42, "Voltage": 4100, "InstantAmperage": 1800, "Serial": "PRIVATE_SENTINEL",
            "AdapterDetails": nestedAdapter
        ]
        let registry: [String: Any] = [
            "AdapterDetails": adapter, "AppleRawAdapterDetails": rawAdapters,
            "Serial": "PRIVATE_SENTINEL", "BatteryData": batteryData
        ]
        let diagnostics: [String: Any] = ["IORegistry": registry]
        let response: [String: Any] = ["Status": "Success", "Diagnostics": diagnostics]
        let values = DiagnosticsBatteryReader.extractPackValues(response: response)
        XCTAssertEqual(values.count, 6)
        XCTAssertEqual(values["AdapterDetails.Watts"]?.intValue, 20)
        XCTAssertEqual(values["AdapterDetails.AdapterVoltage"]?.intValue, 9000)
        XCTAssertEqual(values["AdapterDetails.Current"]?.intValue, 2220)
        XCTAssertEqual(values["Voltage"]?.intValue, 4100)
        XCTAssertEqual(values["InstantAmperage"]?.intValue, 1800)
        XCTAssertEqual(values["CycleCount"]?.intValue, 42)
        // The adapter's own keys never land under a battery name, and nothing else is copied.
        XCTAssertNil(values["Watts"])
        XCTAssertNil(values["Current"])
        XCTAssertNil(values["AdapterDetails.AdapterID"])
        XCTAssertNil(values["AdapterDetails.PMUConfiguration"])
        XCTAssertNil(values["AdapterDetails.IsWireless"])
        XCTAssertEqual(DiagnosticsBatteryReader.adapterKeys, ["Watts", "AdapterVoltage", "Current"])

        let card = DeviceDecoder.decode(product: phone, battery: ["ExternalConnected": true],
                                        diagnostics: .values(values), ordinal: 1)!
        XCTAssertEqual(card.adapterWatts, 20)
        XCTAssertEqual(card.adapterVoltageMillivolts, 9000)
        XCTAssertEqual(card.adapterCurrentMilliamps, 2220)
        XCTAssertEqual(card.batteryVoltageMillivolts, 4100)
        let json = String(decoding: try JSONEncoder().encode(card), as: UTF8.self)
        XCTAssertFalse(json.contains("PRIVATE_SENTINEL"))
        // Unknown external power still shows the rating; a device that says it is not on
        // external power does not.
        let unknown = DeviceDecoder.decode(product: phone, battery: [:], diagnostics: .values(values), ordinal: 1)!
        XCTAssertEqual(unknown.adapterWatts, 20)
        let unplugged = DeviceDecoder.decode(product: phone, battery: ["ExternalConnected": false],
                                             diagnostics: .values(values), ordinal: 1)!
        XCTAssertNil(unplugged.adapterWatts)
        XCTAssertNil(unplugged.adapterVoltageMillivolts)
        XCTAssertNil(unplugged.adapterCurrentMilliamps)
        XCTAssertEqual(unplugged.batteryVoltageMillivolts, 4100)

        // Mistyped, boolean or out-of-range adapter values stay nil, each on its own.
        let invalidAdapterValues: [(String, NSNumber)] = [
            ("Watts", NSNumber(value: 0)), ("Watts", NSNumber(value: 241)), ("Watts", NSNumber(value: true)),
            ("AdapterVoltage", NSNumber(value: 2_999)), ("AdapterVoltage", NSNumber(value: 50_001)),
            ("Current", NSNumber(value: 0)), ("Current", NSNumber(value: 10_001)), ("Current", NSNumber(value: 1.5))
        ]
        for (key, invalid) in invalidAdapterValues {
            var broken = values
            broken["AdapterDetails." + key] = invalid
            let value = DeviceDecoder.decode(product: phone, battery: ["ExternalConnected": true],
                                             diagnostics: .values(broken), ordinal: 1)!
            XCTAssertEqual(value.adapterWatts == nil, key == "Watts")
            XCTAssertEqual(value.adapterVoltageMillivolts == nil, key == "AdapterVoltage")
            XCTAssertEqual(value.adapterCurrentMilliamps == nil, key == "Current")
        }
        // An adapter entry that is not a dictionary, or a string where a number belongs.
        let mistyped: [String: Any] = ["Watts": "20", "AdapterVoltage": "9000", "Current": true]
        let brokenAdapters: [Any] = ["not-a-dict", mistyped, 20]
        for broken in brokenAdapters {
            let cycles: [String: Any] = ["CycleCount": 42]
            let brokenRegistry: [String: Any] = ["AdapterDetails": broken, "BatteryData": cycles]
            let brokenDiagnostics: [String: Any] = ["IORegistry": brokenRegistry]
            let reply: [String: Any] = ["Diagnostics": brokenDiagnostics]
            let extracted = DiagnosticsBatteryReader.extractPackValues(response: reply)
            XCTAssertEqual(extracted.count, 1)
            XCTAssertEqual(extracted["CycleCount"]?.intValue, 42)
        }
        // The adapter numbers are found even when the reply has no BatteryData at all.
        let lone: [String: Any] = ["Watts": 5]
        let loneRegistry: [String: Any] = ["AdapterDetails": lone]
        let loneDiagnostics: [String: Any] = ["IORegistry": loneRegistry]
        let adapterOnly = DiagnosticsBatteryReader.extractPackValues(response: ["Diagnostics": loneDiagnostics])
        XCTAssertEqual(adapterOnly.count, 1)
        XCTAssertEqual(adapterOnly["AdapterDetails.Watts"]?.intValue, 5)
    }

    /// The new card fields are optional in JSON: absent values are not encoded, and a card
    /// written before they existed still decodes, as not stale.
    func testPowerAndStaleFieldsCodableBackwardCompatible() throws {
        let legacy = Data(#"{"id":"device-1","kind":"iPhone","batteryPercentage":73}"#.utf8)
        let old = try JSONDecoder().decode(ConnectedDeviceSnapshot.self, from: legacy)
        XCTAssertEqual(old.batteryPercentage, 73)
        XCTAssertFalse(old.isStale)
        XCTAssertNil(old.staleReason)
        XCTAssertNil(old.lastReadAt)
        XCTAssertNil(old.batteryVoltageMillivolts)
        XCTAssertNil(old.batteryPowerWatts)
        XCTAssertNil(old.adapterWatts)
        let plain = ConnectedDeviceSnapshot(id: "device-1", kind: .iPhone, batteryPercentage: 73)
        XCTAssertEqual(old, plain)
        let plainJSON = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        for key in ["staleReason", "isStale", "lastReadAt", "batteryVoltageMillivolts", "batteryCurrentMilliamps",
                    "adapterWatts", "adapterVoltageMillivolts", "adapterCurrentMilliamps", "batteryPowerWatts"] {
            XCTAssertFalse(plainJSON.contains(key))
        }
        let readAt = Date(timeIntervalSinceReferenceDate: 1_000)
        let full = ConnectedDeviceSnapshot(id: "device-2", kind: .iPad, batteryPercentage: 40,
                                           batteryVoltageMillivolts: 3900, batteryCurrentMilliamps: -700,
                                           adapterWatts: 20, adapterVoltageMillivolts: 9000,
                                           adapterCurrentMilliamps: 2220, lastReadAt: readAt,
                                           staleReason: .requiresUnlockAndTrust)
        let data = try JSONEncoder().encode(full)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains(#""staleReason":"requiresUnlockAndTrust""#))
        let decoded = try JSONDecoder().decode(ConnectedDeviceSnapshot.self, from: data)
        XCTAssertEqual(decoded, full)
        XCTAssertTrue(decoded.isStale)
        XCTAssertEqual(decoded.lastReadAt, readAt)
        let snapshot = DeviceSnapshot(status: .available, devices: [plain, full], message: "fixture")
        XCTAssertTrue(snapshot.hasStaleDevices)
        XCTAssertFalse(DeviceSnapshot(status: .available, devices: [plain], message: "fixture").hasStaleDevices)
        // The decoder stamps the read time it is given and nothing else.
        let stamped = DeviceDecoder.decode(product: phone, battery: [:], ordinal: 3, readAt: readAt)
        XCTAssertEqual(stamped?.lastReadAt, readAt)
        XCTAssertEqual(stamped?.id, "device-3")
        XCTAssertNil(DeviceDecoder.decode(product: phone, battery: [:], ordinal: 3)?.lastReadAt)
    }

    /// `issue` is optional in JSON: a nil issue is not encoded, a legacy payload without the key
    /// decodes as nil, and a present issue round-trips under its stable raw value.
    func testIssueCodableBackwardCompatible() throws {
        let plain = DeviceSnapshot(capturedAt: Date(timeIntervalSinceReferenceDate: 0), status: .noDevice,
                                   frameworkLoaded: true, message: "fixture")
        XCTAssertNil(plain.issue)
        let plainJSON = String(decoding: try JSONEncoder().encode(plain), as: UTF8.self)
        XCTAssertFalse(plainJSON.contains("issue"))
        let legacy = Data(#"{"capturedAt":0,"status":"noDevice","devices":[],"frameworkLoaded":true,"message":"fixture"}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(DeviceSnapshot.self, from: legacy)
        XCTAssertNil(decodedLegacy.issue)
        XCTAssertEqual(decodedLegacy, plain)
        let flagged = DeviceSnapshot(capturedAt: Date(timeIntervalSinceReferenceDate: 0), status: .unavailable,
                                     frameworkLoaded: true, message: "fixture", issue: .notificationCleanupFailed)
        let flaggedData = try JSONEncoder().encode(flagged)
        XCTAssertTrue(String(decoding: flaggedData, as: UTF8.self).contains(#""issue":"notificationCleanupFailed""#))
        XCTAssertEqual(try JSONDecoder().decode(DeviceSnapshot.self, from: flaggedData), flagged)
        XCTAssertEqual(DeviceReadIssue.frameworkUnavailable.rawValue, "frameworkUnavailable")
        XCTAssertEqual(DeviceReadIssue.subscriptionFailed.rawValue, "subscriptionFailed")
        XCTAssertEqual(DeviceReadIssue.readInProgress.rawValue, "readInProgress")
        XCTAssertEqual(DeviceReadIssue.deviceUnreadable.rawValue, "deviceUnreadable")
    }

    /// Every message this module puts into snapshots is plain English (ASCII) text.
    func testSnapshotMessagesAreEnglish() {
        func isASCII(_ text: String?) -> Bool { text.map { $0.unicodeScalars.allSatisfy { $0.isASCII } } ?? false }
        let cases: [(BatteryDiagnostics, [String: Any])] = [
            (.notAttempted, [:]), (.notAttempted, ["BatteryCurrentCapacity": 50]),
            (.failed, [:]), (.failed, ["BatteryCurrentCapacity": 50]),
            (.values(["CycleCount": 42]), [:]),
            (.values(["Temperature": 3025, "CycleCount": 42, "DesignCapacity": 4000, "AppleRawMaxCapacity": 3950]), [:])
        ]
        for (diagnostics, battery) in cases {
            let value = DeviceDecoder.decode(product: phone, battery: battery, diagnostics: diagnostics, ordinal: 1)
            XCTAssertTrue(isASCII(value?.message))
        }
        let missing = MobileDeviceLibrary(paths: ["/nonexistent/DeviceCore-fixture.framework/DeviceCore-fixture"])
        XCTAssertTrue(isASCII(MobileDeviceBackend.read(library: missing, timeout: 0.1, progress: DeviceReadProgress()).message))
        for message in [DeviceMessage.frameworkUnavailable, DeviceMessage.subscriptionFailed,
                        DeviceMessage.notificationCleanupFailed, DeviceMessage.readInProgress,
                        DeviceMessage.timedOut, DeviceMessage.timedOutDuringRead,
                        DeviceMessage.communicationTimedOut, DeviceMessage.noDevice,
                        DeviceMessage.noReadableDevice,
                        DeviceMessage.available, DeviceMessage.partiallyAvailable,
                        DeviceMessage.requiresUnlockAndTrust, DeviceMessage.deviceUnreadable,
                        DeviceMessage.monitorNotRunning, DeviceMessage.staleShown] {
            XCTAssertTrue(isASCII(message))
        }
    }

    /// The untrusted 4-byte big-endian reply length is bounded before any allocation.
    func testPayloadLengthHeaderValidation() {
        XCTAssertEqual(DiagnosticsBatteryReader.payloadLength(header: Data([0, 0, 1, 0])), 256)
        XCTAssertEqual(DiagnosticsBatteryReader.payloadLength(header: Data([0, 4, 0, 0])), 262_144)
        XCTAssertNil(DiagnosticsBatteryReader.payloadLength(header: Data([0, 4, 0, 1])))
        XCTAssertNil(DiagnosticsBatteryReader.payloadLength(header: Data([0, 0, 0, 0])))
        XCTAssertNil(DiagnosticsBatteryReader.payloadLength(header: Data([0xff, 0xff, 0xff, 0xff])))
        XCTAssertNil(DiagnosticsBatteryReader.payloadLength(header: Data([0x80, 0, 0, 0])))
        XCTAssertNil(DiagnosticsBatteryReader.payloadLength(header: Data([0, 1, 0])))
        XCTAssertNil(DiagnosticsBatteryReader.payloadLength(header: Data()))
        // A slice with a non-zero start index decodes the same as a fresh buffer.
        let framed = Data([9, 9, 0, 0, 1, 0])
        XCTAssertEqual(DiagnosticsBatteryReader.payloadLength(header: framed.suffix(4)), 256)
    }
}
