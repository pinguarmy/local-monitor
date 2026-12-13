// Compile alongside every test file in this directory with -D DEVICE_STANDALONE -parse-as-library.
#if DEVICE_STANDALONE
import Foundation
import Darwin
@testable import DeviceCore

class XCTestCase {}
private var assertions = 0
private var failures = 0
private func check(_ condition: Bool, _ message: String, file: StaticString, line: UInt) {
    assertions += 1
    if !condition { failures += 1; print("FAIL \(file):\(line) \(message)") }
}
func XCTAssertEqual<T: Equatable>(_ actual: T, _ expected: T, file: StaticString = #filePath, line: UInt = #line) {
    check(actual == expected, "\(actual) != \(expected)", file: file, line: line)
}
func XCTAssertTrue(_ actual: Bool, file: StaticString = #filePath, line: UInt = #line) {
    check(actual, "expected true", file: file, line: line)
}
func XCTAssertFalse(_ actual: Bool, file: StaticString = #filePath, line: UInt = #line) {
    check(!actual, "expected false", file: file, line: line)
}
func XCTAssertNil(_ actual: Any?, file: StaticString = #filePath, line: UInt = #line) {
    check(actual == nil, "expected nil", file: file, line: line)
}
func XCTAssertNotNil(_ actual: Any?, file: StaticString = #filePath, line: UInt = #line) {
    check(actual != nil, "expected non-nil", file: file, line: line)
}

@main struct DeviceStandaloneRunner {
    static func main() async {
        if CommandLine.arguments.contains("--probe") {
            let result = await DeviceReader().read(timeout: 5)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            do { print(String(decoding: try encoder.encode(result), as: UTF8.self)) }
            catch { print("snapshot encode failed"); exit(1) }
            return
        }
        let decoder = DeviceDecoderTests()
        let reader = DeviceReaderTests()
        let monitor = DeviceMonitorTests()
        let peripheral = PeripheralDecoderTests()
        let capture = CaptureActivityTests()
        let tests: [(String, () throws -> Void)] = [
            ("phone fixture", decoder.testFixturePhoneBattery),
            ("pad fixture and unknown charging", decoder.testFixturePadFullAndUnknownState),
            ("invalid values", decoder.testInvalidAndAmbiguousValuesStayAbsent),
            ("unverified telemetry", decoder.testUnverifiedExtendedTelemetryNeverGuessed),
            ("unsupported and sanitized", decoder.testUnsupportedDeviceAndSanitization),
            ("privacy and Codable", decoder.testPrivacyAndCodable),
            ("native error categories", decoder.testNativeFailureCategories),
            ("pack full values available", decoder.testPackFullValuesDecodeAvailable),
            ("pack percent never mAh", decoder.testPackPercentKeysNeverBecomeMAh),
            ("pack virtual temp not physical", decoder.testPackVirtualTemperatureNeverMapsToPhysical),
            ("pack invalid temperature", decoder.testPackInvalidTemperatureRejected),
            ("pack zero and mismatched capacity", decoder.testPackZeroAndMismatchedCapacitiesRejected),
            ("pack nominal fallback", decoder.testPackNominalFallbackWhenRawMaxMissing),
            ("pack extraction nested path", decoder.testPackExtractionNestedPathOnly),
            ("diagnostics cycle filled", decoder.testDiagnosticsCycleCountFilled),
            ("diagnostics invalid cycle", decoder.testDiagnosticsInvalidCycleRejectedAsFailed),
            ("diagnostics failed keeps basic", decoder.testDiagnosticsFailedKeepsBasicAndNotAttemptedStaysNil),
            ("issue Codable backward compatible", decoder.testIssueCodableBackwardCompatible),
            ("snapshot messages English", decoder.testSnapshotMessagesAreEnglish),
            ("payload length header", decoder.testPayloadLengthHeaderValidation),
            ("pack charging power with sign", decoder.testPackChargingPowerDecodesWithSign),
            ("pack charging power range rejection", decoder.testPackChargingPowerRejectsImplausibleValues),
            ("adapter details numbers only", decoder.testAdapterDetailsCopiesNumbersOnly),
            ("power and stale fields Codable", decoder.testPowerAndStaleFieldsCodableBackwardCompatible),
            ("missing framework and symbols", reader.testMissingFrameworkAndSymbolsDowngrade),
            ("gate busy vs quarantined", reader.testGateAttemptDistinguishesBusyAndQuarantined),
            ("scan policy without device", reader.testScanPolicyWithoutDeviceWaitsUntilHardEnd),
            ("scan policy quiet period", reader.testScanPolicyStopsAfterQuietPeriodWithDevice),
            ("transport reads Wi-Fi after USB", reader.testTransportPolicyReadsWiFiAfterUSB),
            ("interface type symbol optional", reader.testInterfaceTypeSymbolIsOptional),
            ("subscription asks for paired network devices only", reader.testSubscriptionAsksForPairedNetworkDevicesOnly),
            ("gate quarantine from outside a read", reader.testGateQuarantineFromOutsideARead),
            ("gate tells a refused observer when released", reader.testGateTellsRefusedObserverWhenReleased),
            ("monitor start/stop idempotent", monitor.testMonitorStartStopIdempotent),
            ("monitor stop during start", monitor.testMonitorStopDuringStart),
            ("monitor stop block inside subscribe", monitor.testMonitorStopBlockInsideSubscribeStillUnsubscribes),
            ("monitor restarts after stop", monitor.testMonitorRestartsAfterStop),
            ("monitor handle retain/release balance", monitor.testMonitorHandleRetainReleaseBalance),
            ("monitor ignores code 3 and unknown events", monitor.testMonitorIgnoresCode3AndUnknownEvents),
            ("monitor ignores events after stop", monitor.testMonitorIgnoresEventsAfterStop),
            ("monitor deinit while running", monitor.testMonitorDeinitWhileRunningTearsDown),
            ("change ledger coalesces and defers to reads", monitor.testChangeLedgerCoalescesAndDefersToReads),
            ("change ledger owes a retry after a refusal", monitor.testChangeLedgerOwesRetryAfterRefusal),
            ("change pacing grows while changes keep coming", monitor.testChangePacingGrowsWhileChangesKeepComing),
            ("monitor coalesces onChange", monitor.testMonitorCoalescesOnChange),
            ("monitor paces onChange for a flapping device", monitor.testMonitorPacesOnChangeForFlappingDevice),
            ("stale policy rules", monitor.testStalePolicyRules),
            ("snapshot assembly rules", monitor.testSnapshotAssemblyRules),
            ("product facts keep only short strings", monitor.testProductFactsKeepOnlyShortStrings),
            ("peripheral names cleaned and bounded", peripheral.testNamesAreCleanedAndBounded),
            ("USB tree order, depth, built-in devices", peripheral.testUSBTreeOrderDepthAndBuiltInDevices),
            ("USB speed, power and kind", peripheral.testUSBSpeedPowerAndKind),
            ("USB allowlist never asks for identifiers", peripheral.testUSBReaderAllowlistNeverAsksForIdentifiers),
            ("displays order, sizes, refresh", peripheral.testDisplaysOrderSizesAndRefresh),
            ("audio transports, channels, defaults", peripheral.testAudioTransportsChannelsAndDefaults),
            ("controllers battery", peripheral.testControllersBattery),
            ("Bluetooth class of device", peripheral.testBluetoothClassOfDevice),
            ("hiding names removes every name", peripheral.testHidingNamesRemovesEveryName),
            ("microphone in use from running input devices", capture.testMicrophoneStateComesFromRunningInputDevices),
            ("camera in use from running flags", capture.testCameraStateComesFromRunningFlags),
            ("capture JSON and the audio running flag", capture.testCaptureJSONAndTheAudioRunningFlagAreAdditive)
        ]
        let asyncTests: [(String, () async -> Void)] = [
            ("deadline and reentry", reader.testDeadlineDoesNotAccumulateNativeWork),
            ("success and quarantine", reader.testSuccessfulReadAndQuarantinedGate),
            ("gate refusal reasons", reader.testGateRefusalReasonsInSnapshots),
            ("read timeout is cancellable", reader.testReadTimeoutIsCancellable),
            ("back-to-back reads are never refused", reader.testBackToBackReadsAreNeverRefused),
            ("monitor unsubscribe failure quarantines", monitor.testMonitorUnsubscribeFailureQuarantines),
            ("monitor missing framework and refused subscription", monitor.testMonitorReportsMissingFrameworkAndRefusedSubscription),
            ("monitor read when not running", monitor.testMonitorReadWhenNotRunning),
            ("monitor onChange on the main actor", monitor.testMonitorDeliversOnChangeOnMainActor),
            ("monitor first read waits, later reads do not", monitor.testMonitorFirstReadWaitsLaterReadsDoNot),
            ("monitor caches product facts until detach", monitor.testMonitorCachesProductFactsUntilDetach),
            ("monitor keeps last good card as stale", monitor.testMonitorKeepsLastGoodCardAsStale),
            ("monitor deadline and busy gate return stale cards", monitor.testMonitorDeadlineAndBusyGateReturnStaleCards),
            ("monitor read retains handles across detach", monitor.testMonitorReadRetainsHandlesAcrossDetach),
            ("monitor announces after a refused read", monitor.testMonitorAnnouncesAfterRefusedRead),
            ("monitor stop cancels the read in flight", monitor.testMonitorStopCancelsReadInFlight),
            ("monitor back-to-back reads are never refused", monitor.testMonitorBackToBackReadsAreNeverRefused)
        ]
        for (name, test) in tests {
            let before = failures
            do { try test() } catch { failures += 1; print("FAIL \(name): \(error)") }
            print("\(before == failures ? "PASS" : "FAIL") \(name)")
        }
        for (name, test) in asyncTests {
            let before = failures
            await test()
            print("\(before == failures ? "PASS" : "FAIL") \(name)")
        }
        print("\(tests.count + asyncTests.count) test cases, \(assertions) assertions, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
#endif
