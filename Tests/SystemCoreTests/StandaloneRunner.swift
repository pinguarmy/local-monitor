// Compile with -D SYSTEM_STANDALONE -parse-as-library alongside the other files in this folder.
// --live also reads the real machine: three system reads with one 2-second interval and a
// reset, three process sweeps, and one reading of each newer reader (see the end of verifyLive).
#if SYSTEM_STANDALONE
import Foundation
import Darwin
import SystemCore

class XCTestCase {}
private var assertionCount = 0
private var failureCount = 0
private func check(_ success: Bool, _ message: String, file: StaticString, line: UInt) {
    assertionCount += 1
    if !success { failureCount += 1; print("FAIL \(file):\(line): \(message)") }
}
func XCTAssertEqual<T: Equatable>(_ actual: T, _ expected: T, file: StaticString = #filePath, line: UInt = #line) {
    check(actual == expected, "\(actual) != \(expected)", file: file, line: line)
}
func XCTAssertEqual(_ actual: Double, _ expected: Double, accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
    check(abs(actual - expected) <= accuracy, "\(actual) != \(expected), accuracy \(accuracy)", file: file, line: line)
}
func XCTAssertTrue(_ actual: Bool, file: StaticString = #filePath, line: UInt = #line) {
    check(actual, "expected true", file: file, line: line)
}
func XCTAssertFalse(_ actual: Bool, file: StaticString = #filePath, line: UInt = #line) {
    check(!actual, "expected false", file: file, line: line)
}
func XCTAssertNil(_ actual: Any?, file: StaticString = #filePath, line: UInt = #line) {
    check(actual == nil, "expected nil, got \(String(describing: actual))", file: file, line: line)
}

@main
struct StandaloneRunner {
    static func main() throws {
        let system = SystemCoreTests()
        let processes = ProcessReaderTests()
        let activity = ActivityReaderTests()
        let gpu = GPUAppReaderTests()
        let cases: [(String, () throws -> Void)] = [
            ("CPU baseline and busy ticks", system.testCPUNeedsTwoSamplesAndCountsNiceAsBusy),
            ("CPU tick wrap and implausible deltas", system.testCPUTickWrapIsExactAndImplausibleDeltasAreRejected),
            ("CPU tick bound", system.testMaximumTicksBoundScalesWithIntervalAndCores),
            ("minimum interval holds the baseline", system.testMinimumIntervalHoldsTheBaseline),
            ("per-core rows", system.testPerCoreRowsCarryKindsAndUsage),
            ("core kinds", system.testCoreKindsComeFromDeviceTreeValuesOrPerformanceLevels),
            ("memory formula", system.testMemoryFormulaDoesNotDoubleCountFileCacheOrSpeculativePages),
            ("memory saturation", system.testMemoryCountersAreClampedWithoutOverflow),
            ("memory composition sum", system.testMemoryCompositionAddsUpToEveryManagedPage),
            ("memory composition saturation", system.testMemoryCompositionSaturatesInsteadOfTrapping),
            ("memory activity rates", system.testMemoryActivityRatesNeedMonotonicCountersAndAPositiveInterval),
            ("kernel pressure levels", system.testPressureUsesKernelLevelsNotUsedPercentage),
            ("network baseline and interval", system.testNetworkNeedsBaselineAndUsesInterval),
            ("per-interface counter reset", system.testNetworkCounterResetBlanksOnlyThatDirection),
            ("32-bit counter wrap", system.testNetworkThirtyTwoBitCountersWrapBetweenSamples),
            ("interface MIB counters", system.testNetworkPrefersTheInterfaceMIBsFullCounters),
            ("interfaces appearing and disappearing", system.testNetworkRatesSurviveInterfacesAppearingAndDisappearing),
            ("network minimum interval and clock", system.testNetworkRatesNeedTheMinimumIntervalAndAValidClock),
            ("network deduplication and 64-bit counters", system.testNetworkDeduplicatesAndRetains64BitCounters),
            ("network loopback and overlay exclusion", system.testNetworkFilterExcludesLoopbackAndOverlayDuplicates),
            ("interface kind", system.testInterfaceKindComesFromTheMediaTypeBits),
            ("counter deltas per key", system.testCounterDeltasUseOnlyKeysPresentInBothSamples),
            ("disk I/O across drives", system.testDiskIOSumsDrivesAndSurvivesDriveChanges),
            ("drive statistics allowlist", system.testDriveStatisticsAcceptOnlyTheAllowlistedByteCounters),
            ("volume filter", system.testVolumeFilterKeepsRootAndBrowsableLocalVolumesUnderVolumes),
            ("GPU percentage whitelist", system.testGPUAcceptsOnlyWhitelistedFinitePercentages),
            ("GPU name, cores and memory", system.testGPUNameCoreCountAndMemoryComeFromAllowlistedRegistryValues),
            ("accelerator choice", system.testAcceleratorChoiceIsDeterministic),
            ("saturating arithmetic", system.testSaturatingArithmeticNeverTraps),
            ("temperature sensor names", TemperatureReaderTests().testSensorNamesAreSortedIntoThreeGroups),
            ("plausible temperatures", TemperatureReaderTests().testOnlyPlausibleTemperaturesAreBelieved),
            ("die sensor selection", TemperatureReaderTests().testDieSelectionKeepsTheHottestAndRotatesTheRest),
            ("die sensor rotation finds a hot spot", TemperatureReaderTests().testRotationFindsANewHotSpotWithinAFewReads),
            ("missing sensor symbol", TemperatureReaderTests().testMissingSymbolMakesTheLibraryUnavailable),
            ("temperature JSON", TemperatureReaderTests().testTemperatureSnapshotRoundTripsAndOmitsUnknowns),
            ("snapshot Codable, unknowns and privacy", system.testSnapshotRoundTripKeepsUnknownsAndNoIdentifiers),
            ("additive snapshot fields", system.testNewSnapshotFieldsAreAdditiveAndRoundTrip),
            ("compact JSON line", system.testCompactJSONIsOneStableLine),
            ("Wi-Fi link needs a signal", WiFiReaderTests().testLinkNeedsANegativeSignalLevel),
            ("Wi-Fi noise, rate and channel checks", WiFiReaderTests().testNoiseRateAndChannelAreCheckedIndependently),
            ("Wi-Fi band, width and mode values", WiFiReaderTests().testBandWidthAndModeUseOnlyDocumentedRawValues),
            ("Wi-Fi JSON and privacy", WiFiReaderTests().testWiFiSnapshotJSONHasNoNetworkIdentity),
            ("menu bar load sample", system.testLoadSampleNeedsTwoCPUReadsAndCarriesMemory),
            ("menu bar memory percent", system.testLoadSampleMemoryPercentNeedsPositiveTotal),
            ("per-core sampler delta rule", NarrowReaderTests().testPerCoreSamplerFollowsTheSharedDeltaRule),
            ("per-core sampler wraps and failed reads", NarrowReaderTests().testPerCoreSamplerWrapsTicksAndDropsTheBaselineOnAFailedRead),
            ("per-core sample counts", NarrowReaderTests().testPerCoreSampleCarriesTheSamplersCounts),
            ("interface rate sampler rules", NarrowReaderTests().testInterfaceRateSamplerUsesThePerInterfaceRules),
            ("background read parts", NarrowReaderTests().testBackgroundPartsLeaveOutVolumesAndLookForDrivesSlowly),
            ("host text sanitising", HostInfoTests().testTextKeepsDisplayStringsAndRejectsGarbage),
            ("host version and model tokens", HostInfoTests().testTokensAcceptOnlyCodeCharacters),
            ("host boot time", HostInfoTests().testBootDateRejectsZeroFutureAndMalformedValues),
            ("host facts JSON", HostInfoTests().testHostInfoRoundTripsAndOmitsUnknowns),
            ("process identity and grouping", processes.testIdentityGroupsHelpersUnderTheOutermostApp),
            ("process identity carries no path", processes.testIdentityNeverCarriesThePath),
            ("process without a path", processes.testProcessWithoutAPathIsListedByItsKernelName),
            ("first process sweep", processes.testFirstSweepReportsMemoryOnly),
            ("process CPU, power and disk rates", processes.testCPUPowerAndDiskRatesComeFromCounterDeltas),
            ("process counters going backwards", processes.testCountersThatWentBackwardsContributeNothing),
            ("pid reuse and new processes", processes.testPidReuseAndNewProcesses),
            ("process minimum interval", processes.testMinimumIntervalKeepsTheBaseline),
            ("process sorting, truncation and totals", processes.testGroupsAreSortedTruncatedAndTotalsCoverEverything),
            ("process ordering helper", processes.testOrderingHelpersPutUnknownLast),
            ("Mach tick conversion", processes.testTickConversionDoesNotOverflow),
            ("process JSON", processes.testProcessJSONIsStableAndContainsNamesOnly),
            ("sleep and wake since the start", activity.testSleepAndWakeAreKeptOnlySinceTheStart),
            ("input idle time", activity.testIdleTimeIsNanosecondsAsANumberOrEightBytes),
            ("thermal pressure levels and counts", activity.testThermalPressureIsOneOfTheFiveMacLevelsAndCountsArePositive),
            ("activity JSON", activity.testActivityJSONIsStableAndOmitsUnknowns),
            ("volume usage capacity", activity.testVolumeUsageCapacityIsAdditive),
            ("GPU connection values", gpu.testCreatorAndUsageValuesAreDecoded),
            ("GPU first sweep and other users", gpu.testFirstSweepIsTheBaselineAndOtherUsersAreOnlyCounted),
            ("GPU shares per app", gpu.testSharesComeFromDifferencesAndConnectionsOpenedSince),
            ("GPU apps JSON", gpu.testGPUAppJSONCarriesNamesAndNoProcessDetails)
        ]
        for (name, test) in cases {
            let before = failureCount
            do { try test() } catch { failureCount += 1; print("FAIL \(name): \(error)") }
            print("\(before == failureCount ? "PASS" : "FAIL") \(name)")
        }
        if CommandLine.arguments.contains("--live") { try verifyLive() }
        print("\(cases.count) deterministic test cases, \(assertionCount) assertions, \(failureCount) failures")
        exit(failureCount == 0 ? 0 : 1)
    }

    private static func verifyLive() throws {
        let reader = SystemReader()
        let loadReader = SystemLoadReader()
        let coreReader = PerCoreLoadReader()
        let rateReader = InterfaceRateReader()
        let processReader = ProcessReader()
        let firstLoad = loadReader.read()
        XCTAssertNil(firstLoad.cpuUsagePercent)
        let firstCores = coreReader.read()
        XCTAssertNil(firstCores.usagePercent)
        XCTAssertTrue(firstCores.cores?.allSatisfy { $0.usagePercent == nil } ?? true)
        let firstRates = rateReader.read()
        XCTAssertNil(firstRates.downloadBytesPerSecond)
        XCTAssertNil(firstRates.intervalSeconds)
        let firstProcesses = processReader.read()
        XCTAssertNil(firstProcesses.readableCPUPercent)
        XCTAssertTrue(firstProcesses.readableProcessCount > 0)
        let start = ProcessInfo.processInfo.systemUptime
        let first = reader.read()
        let firstCost = ProcessInfo.processInfo.systemUptime - start
        XCTAssertNil(first.cpu?.usagePercent)
        XCTAssertNil(first.network?.downloadBytesPerSecond)
        XCTAssertNil(first.network?.intervalSeconds)
        XCTAssertNil(first.memory?.activity)
        XCTAssertNil(first.diskIO?.readBytesPerSecond)
        // This one-shot pause belongs to the validation executable, never to SystemReader.
        Thread.sleep(forTimeInterval: 2)
        let secondStart = ProcessInfo.processInfo.systemUptime
        let second = reader.read()
        let secondCost = ProcessInfo.processInfo.systemUptime - secondStart
        let secondLoad = loadReader.read()
        let secondCores = coreReader.read()
        let secondRates = rateReader.read()
        if let usage = secondCores.usagePercent { XCTAssertTrue((0...100).contains(usage)) }
        if let cores = secondCores.cores {
            XCTAssertEqual(cores.count, second.cpu?.logicalCoreCount ?? -1)
            XCTAssertEqual(cores.map { $0.kind }, second.cpu?.cores?.map { $0.kind } ?? [])
            XCTAssertTrue(cores.allSatisfy { ($0.usagePercent ?? 0) >= 0 && ($0.usagePercent ?? 0) <= 100 })
        }
        XCTAssertEqual(secondCores.performanceCoreCount, second.cpu?.performanceCoreCount)
        if let interval = secondRates.intervalSeconds {
            XCTAssertTrue(interval >= 2)
            XCTAssertTrue((secondRates.downloadBytesPerSecond ?? 0) >= 0 && (secondRates.uploadBytesPerSecond ?? 0) >= 0)
            XCTAssertEqual(secondRates.interfaces?.map { $0.name } ?? [], second.network?.interfaces?.map { $0.name } ?? [])
        }
        coreReader.resetBaseline()
        rateReader.resetBaseline()
        XCTAssertNil(coreReader.read().usagePercent)
        XCTAssertNil(rateReader.read().intervalSeconds)
        if let usage = secondLoad.cpuUsagePercent { XCTAssertTrue((0...100).contains(usage)) }
        if let percent = secondLoad.memoryUsedPercent { XCTAssertTrue((0...100).contains(percent)) }
        XCTAssertTrue((second.cpu?.logicalCoreCount ?? 0) > 0)
        XCTAssertTrue(second.uptimeSeconds > first.uptimeSeconds)
        XCTAssertTrue((second.secondsSinceBoot ?? 0) >= second.uptimeSeconds - 1)
        if let utilization = second.cpu?.usagePercent { XCTAssertTrue((0...100).contains(utilization)) }
        if let cores = second.cpu?.cores {
            XCTAssertEqual(cores.count, second.cpu?.logicalCoreCount ?? -1)
            XCTAssertEqual(cores.map { $0.index }, Array(0..<cores.count))
            for core in cores {
                if let usage = core.usagePercent { XCTAssertTrue((0...100).contains(usage)) }
            }
        }
        if let memory = second.memory {
            XCTAssertTrue(memory.totalBytes > 0)
            XCTAssertEqual(memory.usedBytes + memory.availableBytes, memory.totalBytes)
            XCTAssertTrue(memory.compressedBytes <= memory.usedBytes)
            if let composition = memory.composition, let usable = composition.usableBytes {
                // The five parts are every page the kernel manages; the counters are read while
                // the system runs, so allow a few megabytes of drift.
                let drift = composition.sumBytes > usable ? composition.sumBytes - usable : usable - composition.sumBytes
                XCTAssertTrue(drift < 64 * 1_048_576)
                XCTAssertTrue(usable <= memory.totalBytes)
            }
            if let activity = memory.activity {
                XCTAssertTrue(activity.intervalSeconds >= 2)
                XCTAssertTrue(activity.pageInsPerSecond >= 0 && activity.compressionsPerSecond >= 0)
            }
        }
        if let disk = second.disk {
            XCTAssertTrue(disk.totalBytes > 0)
            XCTAssertTrue(disk.availableBytes <= disk.freeBytes && disk.freeBytes <= disk.totalBytes)
        }
        if let volumes = second.volumes {
            XCTAssertEqual(volumes.filter { $0.isRoot }.count, 1)
            XCTAssertTrue(volumes.first?.isRoot ?? false)
            XCTAssertEqual(Set(volumes.map { $0.id }).count, volumes.count)
            XCTAssertTrue(volumes.allSatisfy { !$0.name.isEmpty && $0.totalBytes > 0 && $0.freeBytes <= $0.totalBytes })
        }
        if let io = second.diskIO, let interval = io.intervalSeconds {
            XCTAssertTrue(interval >= 2)
            XCTAssertTrue((io.readBytesPerSecond ?? -1) >= 0 && (io.writeBytesPerSecond ?? -1) >= 0)
        }
        if let network = second.network, let interval = network.intervalSeconds {
            XCTAssertTrue(interval >= 2)
            XCTAssertTrue((network.downloadBytesPerSecond ?? -1) >= 0)
            XCTAssertTrue((network.uploadBytesPerSecond ?? -1) >= 0)
            if let interfaces = network.interfaces {
                XCTAssertEqual(Set(interfaces.map { $0.name }).count, interfaces.count)
                XCTAssertTrue(interfaces.reduce(UInt64(0)) { $0 + $1.receivedBytes } == network.receivedBytes)
            }
        }
        reader.resetBaselines()
        let reset = reader.read()
        XCTAssertNil(reset.cpu?.usagePercent)
        XCTAssertNil(reset.network?.downloadBytesPerSecond)
        XCTAssertNil(reset.network?.uploadBytesPerSecond)
        XCTAssertNil(reset.network?.intervalSeconds)
        XCTAssertNil(reset.memory?.activity)
        XCTAssertNil(reset.diskIO?.intervalSeconds)

        let sweepStart = ProcessInfo.processInfo.systemUptime
        let secondProcesses = processReader.read(limit: 5, membersPerGroup: 2, order: .memory)
        let sweepCost = ProcessInfo.processInfo.systemUptime - sweepStart
        XCTAssertTrue(secondProcesses.groups.count <= 5)
        XCTAssertTrue(secondProcesses.groupCount >= secondProcesses.groups.count)
        XCTAssertTrue((secondProcesses.intervalSeconds ?? 0) >= 2)
        XCTAssertTrue((secondProcesses.readableCPUPercent ?? -1) >= 0)
        for (index, group) in secondProcesses.groups.enumerated() {
            XCTAssertTrue(group.processes.count <= 2 && group.processCount >= group.processes.count)
            XCTAssertFalse(group.id.contains("/") || group.name.contains("/"))
            XCTAssertFalse(group.processes.contains { $0.name.contains("/") })
            if index > 0 { XCTAssertTrue(secondProcesses.groups[index - 1].footprintBytes >= group.footprintBytes) }
        }
        XCTAssertTrue(secondProcesses.groups.reduce(UInt64(0)) { $0 + $1.footprintBytes } <= secondProcesses.readableFootprintBytes)
        processReader.reset()
        XCTAssertNil(processReader.read(limit: 1).readableCPUPercent)

        let data = try SnapshotJSON.pretty(second)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        _ = try decoder.decode(SystemSnapshot.self, from: data)
        _ = try decoder.decode(ProcessSnapshot.self, from: SnapshotJSON.line(secondProcesses))
        print("LIVE first_read_ms=\(firstCost * 1000) second_read_ms=\(secondCost * 1000) process_sweep_ms=\(sweepCost * 1000)")
        print(String(decoding: data, as: UTF8.self))
        print("PASS live baseline, interval, reset and JSON validation")
        try HostInfoTests.verifyLive()
        try WiFiReaderTests.verifyLive()
        try TemperatureReaderTests.verifyLive()
        try ActivityReaderTests.verifyLive()
        try GPUAppReaderTests.verifyLive()
    }
}
#endif
