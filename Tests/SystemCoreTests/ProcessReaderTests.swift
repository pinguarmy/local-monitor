import Foundation
import Darwin
@testable import SystemCore
#if !SYSTEM_STANDALONE
import XCTest
#endif

/// The per-app process accounting, driven with fabricated sweeps. In these fixtures one Mach
/// tick is one millisecond, so a sweep at 12 s has machTicks 12_000.
final class ProcessReaderTests: XCTestCase {
    // MARK: Identity and grouping

    func testIdentityGroupsHelpersUnderTheOutermostApp() {
        let app = ProcessMetrics.identity(path: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome")
        XCTAssertEqual(app.name, "Google Chrome")
        XCTAssertEqual(app.groupName, "Google Chrome")
        XCTAssertEqual(app.groupID, "app:Google Chrome")
        // A helper app nested in the bundle belongs to the outer app, with its own executable name.
        let helper = ProcessMetrics.identity(path: "/Applications/Google Chrome.app/Contents/Frameworks/Google Chrome Framework.framework/Versions/1/Helpers/Google Chrome Helper (Renderer).app/Contents/MacOS/Google Chrome Helper (Renderer)")
        XCTAssertEqual(helper.name, "Google Chrome Helper (Renderer)")
        XCTAssertEqual(helper.groupID, "app:Google Chrome")
        // Outside a bundle, processes group by executable name.
        let tool = ProcessMetrics.identity(path: "/usr/local/bin/node")
        XCTAssertEqual(tool.name, "node")
        XCTAssertEqual(tool.groupName, "node")
        XCTAssertEqual(tool.groupID, "exe:node")
        let service = ProcessMetrics.identity(path: "/System/Library/Frameworks/WebKit.framework/Versions/A/XPCServices/com.apple.WebKit.WebContent.xpc/Contents/MacOS/com.apple.WebKit.WebContent")
        XCTAssertEqual(service.groupID, "exe:com.apple.WebKit.WebContent")
        // An app and a tool of the same name stay apart; ".app" alone and a file named like a bundle are not bundles.
        XCTAssertEqual(ProcessMetrics.identity(path: "/Applications/node.app/Contents/MacOS/node").groupID, "app:node")
        XCTAssertEqual(ProcessMetrics.identity(path: "/opt/.app/tool").groupID, "exe:tool")
        XCTAssertEqual(ProcessMetrics.identity(path: "/opt/Thing.app").groupID, "exe:Thing.app")
        XCTAssertEqual(ProcessMetrics.identity(path: "relative").groupID, "exe:relative")
    }

    func testIdentityNeverCarriesThePath() {
        // Built from parts so that this file contains no home-directory path.
        let home = "/" + "Users" + "/" + "someone"
        for path in [home + "/Applications/Private Tool.app/Contents/MacOS/Private Tool", home + "/bin/helper"] {
            let identity = ProcessMetrics.identity(path: path)
            for text in [identity.name, identity.groupID, identity.groupName] {
                XCTAssertFalse(text.contains("/"))
                XCTAssertFalse(text.contains("someone"))
            }
        }
        XCTAssertEqual(ProcessMetrics.identity(path: home + "/Applications/Private Tool.app/Contents/MacOS/Private Tool").groupID, "app:Private Tool")
    }

    func testProcessWithoutAPathIsListedByItsKernelName() {
        // After `brew upgrade node` the old node keeps running from a deleted file: no path, but
        // the kernel still knows its name and answers its usage. It is listed, not skipped.
        let orphan = ProcessMetrics.identity(kernelName: "node", status: 2)   // SRUN
        XCTAssertEqual(orphan?.name, "node")
        XCTAssertEqual(orphan?.groupID, "exe:node")
        XCTAssertEqual(orphan?.groupName, "node")
        // Same group as the same tool that still has its file, so the two add up.
        XCTAssertEqual(orphan?.groupID, ProcessMetrics.identity(path: "/opt/homebrew/bin/node").groupID)
        // A zombie has exited: it is not a readable process. Neither is a nameless one.
        XCTAssertNil(ProcessMetrics.identity(kernelName: "node", status: ProcessMetrics.zombieStatus))
        XCTAssertNil(ProcessMetrics.identity(kernelName: "", status: 2))
        XCTAssertEqual(ProcessMetrics.identity(kernelName: "odd/name", status: 2)?.groupID, "exe:name")
        // Its memory counts in the totals like any other readable process.
        let names = orphan!
        let counters = ProcessCounters(pid: 40, startAbstime: 1, name: names.name, groupID: names.groupID, groupName: names.groupName,
                                       footprintBytes: 1_147_240, cpuTimeNs: 0, energyNJ: nil, diskReadBytes: 0, diskWrittenBytes: 0)
        let snapshot = ProcessMetrics.snapshot(timestamp: Date(timeIntervalSince1970: 0), current: sweep(at: 10, [process(1, "Editor", footprint: 300), counters], total: 5),
                                               baseline: nil, limit: 15, membersPerGroup: 3, order: .memory)
        XCTAssertEqual(snapshot.readableProcessCount, 2)
        XCTAssertEqual(snapshot.unreadableProcessCount, 3)
        XCTAssertEqual(snapshot.readableFootprintBytes, 1_147_540)
        XCTAssertEqual(snapshot.groups.map { $0.id }, ["exe:node", "app:Editor"])
    }

    // MARK: CPU, energy and disk math

    func testFirstSweepReportsMemoryOnly() {
        let current = sweep(at: 10, [process(1, "Editor", footprint: 300, cpuMs: 5_000, energyMJ: 9), process(2, "Editor", footprint: 200), process(3, "Shell", footprint: 50)], total: 10)
        let snapshot = ProcessMetrics.snapshot(timestamp: Date(timeIntervalSince1970: 0), current: current, baseline: nil, limit: 15, membersPerGroup: 3, order: .memory)
        XCTAssertEqual(snapshot.groups.map { $0.name }, ["Editor", "Shell"])
        XCTAssertEqual(snapshot.groups[0].footprintBytes, 500)
        XCTAssertEqual(snapshot.groups[0].processCount, 2)
        XCTAssertNil(snapshot.groups[0].cpuPercent)
        XCTAssertNil(snapshot.groups[0].powerWatts)
        XCTAssertNil(snapshot.groups[0].diskReadBytesPerSecond)
        XCTAssertNil(snapshot.groups[0].processes[0].cpuPercent)
        XCTAssertNil(snapshot.readableCPUPercent)
        XCTAssertNil(snapshot.intervalSeconds)
        XCTAssertEqual(snapshot.readableProcessCount, 3)
        XCTAssertEqual(snapshot.unreadableProcessCount, 7)
        XCTAssertEqual(snapshot.readableFootprintBytes, 550)
        XCTAssertEqual(snapshot.groupCount, 2)
        XCTAssertFalse(snapshot.limitations.isEmpty)
    }

    func testCPUPowerAndDiskRatesComeFromCounterDeltas() {
        let before = sweep(at: 10, [process(1, "Editor", cpuMs: 1_000, energyMJ: 4_000, read: 1_000, written: 500),
                                    process(2, "Editor", cpuMs: 100, energyMJ: nil),
                                    process(3, "Shell", cpuMs: 50, energyMJ: nil)])
        let after = sweep(at: 12, [process(1, "Editor", footprint: 300, cpuMs: 4_000, energyMJ: 10_000, read: 5_000, written: 500),
                                   process(2, "Editor", footprint: 200, cpuMs: 1_100, energyMJ: 2_000),
                                   process(3, "Shell", footprint: 50, cpuMs: 50, energyMJ: nil)])
        let snapshot = ProcessMetrics.snapshot(timestamp: Date(timeIntervalSince1970: 0), current: after, baseline: before, limit: 15, membersPerGroup: 3, order: .memory)
        let editor = snapshot.groups[0]
        // 3 s + 1 s of CPU time in a 2 s window: two cores' worth.
        XCTAssertEqual(editor.cpuPercent!, 200, accuracy: 0.0001)
        XCTAssertEqual(editor.processes.map { $0.pid }, [1, 2])
        XCTAssertEqual(editor.processes[0].cpuPercent!, 150, accuracy: 0.0001)
        XCTAssertEqual(editor.processes[1].cpuPercent!, 50, accuracy: 0.0001)
        // 6 J + 2 J in 2 s. A counter that was still zero at the baseline counts from zero.
        XCTAssertEqual(editor.powerWatts!, 4, accuracy: 0.0001)
        XCTAssertEqual(editor.diskReadBytesPerSecond!, 2_000, accuracy: 0.0001)
        XCTAssertEqual(editor.diskWriteBytesPerSecond!, 0, accuracy: 0)
        let shell = snapshot.groups[1]
        // Measured and idle is 0, not unknown; no energy counter at all is unknown, not 0 W.
        XCTAssertEqual(shell.cpuPercent!, 0, accuracy: 0)
        XCTAssertNil(shell.powerWatts)
        XCTAssertEqual(snapshot.readableCPUPercent!, 200, accuracy: 0.0001)
        XCTAssertEqual(snapshot.intervalSeconds!, 2, accuracy: 0.0001)
    }

    func testCountersThatWentBackwardsContributeNothing() {
        let before = sweep(at: 10, [process(1, "Editor", cpuMs: 5_000, energyMJ: 9_000, read: 900, written: 900)])
        let after = sweep(at: 12, [process(1, "Editor", cpuMs: 4_000, energyMJ: 8_000, read: 100, written: 1_900)])
        let group = ProcessMetrics.snapshot(timestamp: Date(), current: after, baseline: before, limit: 15, membersPerGroup: 3, order: .memory).groups[0]
        XCTAssertEqual(group.cpuPercent!, 0, accuracy: 0)
        XCTAssertNil(group.processes[0].cpuPercent)
        XCTAssertNil(group.powerWatts)
        XCTAssertEqual(group.diskReadBytesPerSecond!, 0, accuracy: 0)
        XCTAssertEqual(group.diskWriteBytesPerSecond!, 500, accuracy: 0)
    }

    func testPidReuseAndNewProcesses() {
        // The baseline sweep ran at 10 s (tick 10_000).
        let before = sweep(at: 10, [process(1, "Old", start: 100, cpuMs: 60_000), process(2, "Editor", start: 200, cpuMs: 1_000)])
        let after = sweep(at: 12, [
            // pid 1 came back with another start time: a new process, not 60 s of negative CPU.
            process(1, "Fresh", start: 11_000, cpuMs: 500, energyMJ: 1_000, read: 4_000),
            process(2, "Editor", start: 200, cpuMs: 1_000),
            // Started after the baseline: everything it used falls inside the window.
            process(3, "Build", start: 10_500, cpuMs: 1_000),
            // Running before the baseline but not in it: its share of the window is unknown.
            process(4, "Ghost", start: 50, cpuMs: 30_000, energyMJ: 5_000)
        ])
        let snapshot = ProcessMetrics.snapshot(timestamp: Date(), current: after, baseline: before, limit: 15, membersPerGroup: 3, order: .cpu)
        var byName = [String: ProcessGroup]()
        for group in snapshot.groups { byName[group.name] = group }
        XCTAssertEqual(byName["Fresh"]!.cpuPercent!, 25, accuracy: 0.0001)
        XCTAssertEqual(byName["Fresh"]!.powerWatts!, 0.5, accuracy: 0.0001)
        XCTAssertEqual(byName["Fresh"]!.diskReadBytesPerSecond!, 2_000, accuracy: 0.0001)
        XCTAssertEqual(byName["Editor"]!.cpuPercent!, 0, accuracy: 0)
        XCTAssertEqual(byName["Build"]!.cpuPercent!, 50, accuracy: 0.0001)
        XCTAssertNil(byName["Ghost"]!.cpuPercent)
        XCTAssertNil(byName["Ghost"]!.powerWatts)
        XCTAssertNil(byName["Ghost"]!.diskReadBytesPerSecond)
        XCTAssertNil(byName["Ghost"]!.processes[0].cpuPercent)
        XCTAssertEqual(snapshot.readableCPUPercent!, 75, accuracy: 0.0001)
        // Ordered by CPU, unknown last.
        XCTAssertEqual(snapshot.groups.map { $0.name }, ["Build", "Fresh", "Editor", "Ghost"])
    }

    func testMinimumIntervalKeepsTheBaseline() {
        var accounting = ProcessAccounting()
        let first = accounting.snapshot(of: sweep(at: 10, [process(1, "Editor", cpuMs: 1_000)]), timestamp: Date(), limit: 15, membersPerGroup: 3, order: .memory)
        XCTAssertNil(first.groups[0].cpuPercent)
        XCTAssertEqual(accounting.baseline?.uptimeNs, 10_000_000_000)
        // 30 ms later: 30 ms of CPU time over 30 ms would be a meaningless 100 %. No value, same baseline.
        let tooSoon = accounting.snapshot(of: sweep(at: 10.03, [process(1, "Editor", cpuMs: 1_030)]), timestamp: Date(), limit: 15, membersPerGroup: 3, order: .memory)
        XCTAssertNil(tooSoon.groups[0].cpuPercent)
        XCTAssertNil(tooSoon.intervalSeconds)
        XCTAssertEqual(tooSoon.groups[0].footprintBytes, 0)
        XCTAssertEqual(accounting.baseline?.uptimeNs, 10_000_000_000)
        // The next regular read measures from the kept baseline: 1 s of CPU in 2 s.
        let measured = accounting.snapshot(of: sweep(at: 12, [process(1, "Editor", cpuMs: 2_000)]), timestamp: Date(), limit: 15, membersPerGroup: 3, order: .memory)
        XCTAssertEqual(measured.groups[0].cpuPercent!, 50, accuracy: 0.0001)
        XCTAssertEqual(measured.intervalSeconds!, 2, accuracy: 0.0001)
        XCTAssertEqual(accounting.baseline?.uptimeNs, 12_000_000_000)
        // A clock that went backwards starts over; reset forgets the baseline.
        let backwards = accounting.snapshot(of: sweep(at: 5, [process(1, "Editor", cpuMs: 2_500)]), timestamp: Date(), limit: 15, membersPerGroup: 3, order: .memory)
        XCTAssertNil(backwards.groups[0].cpuPercent)
        XCTAssertEqual(accounting.baseline?.uptimeNs, 5_000_000_000)
        accounting.reset()
        XCTAssertNil(accounting.baseline?.uptimeNs)
    }

    // MARK: Sorting and truncation

    func testGroupsAreSortedTruncatedAndTotalsCoverEverything() {
        let before = sweep(at: 10, [process(1, "Big", cpuMs: 0), process(2, "Busy", cpuMs: 0, energyMJ: 1), process(3, "Mid", cpuMs: 0, energyMJ: 1), process(4, "Mid", cpuMs: 0), process(5, "Tie A", cpuMs: 0), process(6, "Tie B", cpuMs: 0)])
        let after = sweep(at: 12, [process(1, "Big", footprint: 900, cpuMs: 100), process(2, "Busy", footprint: 10, cpuMs: 1_800, energyMJ: 4_001),
                                   process(3, "Mid", footprint: 300, cpuMs: 200, energyMJ: 8_001), process(4, "Mid", footprint: 200, cpuMs: 600),
                                   process(5, "Tie A", footprint: 50, cpuMs: 0), process(6, "Tie B", footprint: 50, cpuMs: 0)], total: 20)
        func names(_ order: ProcessOrder, limit: Int = 15) -> [String] {
            ProcessMetrics.snapshot(timestamp: Date(), current: after, baseline: before, limit: limit, membersPerGroup: 3, order: order).groups.map { $0.name }
        }
        XCTAssertEqual(names(.memory), ["Big", "Mid", "Tie A", "Tie B", "Busy"])
        XCTAssertEqual(names(.cpu), ["Busy", "Mid", "Big", "Tie A", "Tie B"])
        // Power: Mid 4 W, Busy 2 W, then the groups without an energy counter by footprint.
        XCTAssertEqual(names(.power), ["Mid", "Busy", "Big", "Tie A", "Tie B"])
        XCTAssertEqual(names(.memory, limit: 2), ["Big", "Mid"])
        XCTAssertEqual(names(.memory, limit: 0), [])
        XCTAssertEqual(names(.memory, limit: -3), [])

        let cut = ProcessMetrics.snapshot(timestamp: Date(), current: after, baseline: before, limit: 2, membersPerGroup: 1, order: .memory)
        // Totals describe every readable process, not only the two groups kept.
        XCTAssertEqual(cut.groupCount, 5)
        XCTAssertEqual(cut.readableProcessCount, 6)
        XCTAssertEqual(cut.unreadableProcessCount, 14)
        XCTAssertEqual(cut.readableFootprintBytes, 1_510)
        XCTAssertEqual(cut.readableCPUPercent!, 135, accuracy: 0.0001)
        // One member each: the largest. The group's numbers still cover all members.
        XCTAssertEqual(cut.groups[1].processes.map { $0.pid }, [3])
        XCTAssertEqual(cut.groups[1].processCount, 2)
        XCTAssertEqual(cut.groups[1].footprintBytes, 500)
        XCTAssertEqual(cut.groups[1].cpuPercent!, 40, accuracy: 0.0001)
        // Members follow the order too: by CPU, pid 4 (30 %) comes before pid 3 (10 %).
        let byCPU = ProcessMetrics.snapshot(timestamp: Date(), current: after, baseline: before, limit: 5, membersPerGroup: 3, order: .cpu)
        XCTAssertEqual(byCPU.groups[1].processes.map { $0.pid }, [4, 3])
        let noMembers = ProcessMetrics.snapshot(timestamp: Date(), current: after, baseline: before, limit: 5, membersPerGroup: 0, order: .memory)
        XCTAssertTrue(noMembers.groups.allSatisfy { $0.processes.isEmpty })
        let negative = ProcessMetrics.snapshot(timestamp: Date(), current: after, baseline: before, limit: 5, membersPerGroup: -1, order: .memory)
        XCTAssertTrue(negative.groups.allSatisfy { $0.processes.isEmpty })
        // The list is in exactly the order the group rule defines, whichever way it is sorted.
        for order in [ProcessOrder.memory, .cpu, .power] {
            let groups = ProcessMetrics.snapshot(timestamp: Date(), current: after, baseline: before, limit: 15, membersPerGroup: 0, order: order).groups
            XCTAssertEqual(groups.count, 5)
            for (a, b) in zip(groups, groups.dropFirst()) {
                XCTAssertTrue(ProcessMetrics.precedes(a, b, order: order))
            }
        }
        // More unreadable than total cannot happen, but must not go negative.
        let odd = ProcessMetrics.snapshot(timestamp: Date(), current: sweep(at: 1, [process(1, "A")], total: 0), baseline: nil, limit: 1, membersPerGroup: 1, order: .memory)
        XCTAssertEqual(odd.unreadableProcessCount, 0)
    }

    func testOrderingHelpersPutUnknownLast() {
        XCTAssertEqual(ProcessMetrics.descending(2, 1), true)
        XCTAssertEqual(ProcessMetrics.descending(1, 2), false)
        XCTAssertEqual(ProcessMetrics.descending(1, nil), true)
        XCTAssertEqual(ProcessMetrics.descending(nil, 1), false)
        XCTAssertNil(ProcessMetrics.descending(1, 1))
        XCTAssertNil(ProcessMetrics.descending(nil, nil))
    }

    func testTickConversionDoesNotOverflow() {
        // Apple Silicon: 125/3 ns per tick. Intel: 1/1.
        XCTAssertEqual(ProcessMetrics.nanoseconds(ticks: 3, numer: 125, denom: 3), 125)
        XCTAssertEqual(ProcessMetrics.nanoseconds(ticks: 24_000_000, numer: 125, denom: 3), 1_000_000_000)
        XCTAssertEqual(ProcessMetrics.nanoseconds(ticks: 42, numer: 1, denom: 1), 42)
        // ticks * numer exceeds 64 bits here; the result still fits.
        XCTAssertEqual(ProcessMetrics.nanoseconds(ticks: UInt64.max / 100, numer: 125, denom: 3), (UInt64.max / 100) / 3 * 125 + ((UInt64.max / 100) % 3) * 125 / 3)
        XCTAssertEqual(ProcessMetrics.nanoseconds(ticks: UInt64.max, numer: 125, denom: 3), UInt64.max)
        XCTAssertEqual(ProcessMetrics.nanoseconds(ticks: 7, numer: 5, denom: 0), 7)
    }

    /// The Intel build under Rosetta: its clock counts nanoseconds, a process's times may not.
    func testCPUTimeUnitUnderRosetta() {
        let intel: (numer: UInt64, denom: UInt64) = (1, 1)
        let ticks = ProcessMetrics.usageTimebase(clock: intel, translated: true, ownTicks: 24_000, ownNanoseconds: 1_000_000)
        XCTAssertTrue(ticks == (125, 3))
        let already = ProcessMetrics.usageTimebase(clock: intel, translated: true, ownTicks: 990_000, ownNanoseconds: 1_000_000)
        XCTAssertTrue(already == (1, 1))
        let native = ProcessMetrics.usageTimebase(clock: intel, translated: false, ownTicks: 24_000, ownNanoseconds: 1_000_000)
        XCTAssertTrue(native == (1, 1))
        let nothing = ProcessMetrics.usageTimebase(clock: intel, translated: true, ownTicks: 0, ownNanoseconds: 0)
        XCTAssertTrue(nothing == (1, 1))
        // On this machine, translated or not: the reader's CPU time is the one getrusage gives.
        var value = 1.0
        let end = ProcessInfo.processInfo.systemUptime + 0.3
        while ProcessInfo.processInfo.systemUptime < end { value = (value + 1.5).squareRoot() }
        XCTAssertTrue(value > 0)
        let expected = Double(ProcessReader.ownCPUNanoseconds())
        let reader = ProcessReader()
        let read = Double(reader.cpuNanoseconds(of: getpid()) ?? 0)
        print("CPU time unit: translated \(Sysctl.int32("sysctl.proc_translated") ?? 0), clock \(reader.clock), usage \(reader.usage)")
        XCTAssertTrue(expected > 0 && abs(read / expected - 1) < 0.1)
    }

    // MARK: JSON

    func testProcessJSONIsStableAndContainsNamesOnly() throws {
        let before = sweep(at: 10, [process(7, "Editor", name: "Editor Helper", cpuMs: 0, energyMJ: 1)])
        let after = sweep(at: 12, [process(7, "Editor", name: "Editor Helper", footprint: 4_096, cpuMs: 500, energyMJ: 1_001, read: 2_048, written: 1_024)], total: 3)
        let snapshot = ProcessMetrics.snapshot(timestamp: Date(timeIntervalSince1970: 0), current: after, baseline: before, limit: 15, membersPerGroup: 3, order: .memory)
        let line = String(decoding: try SnapshotJSON.line(ProcessSnapshot(timestamp: snapshot.timestamp, groups: snapshot.groups, groupCount: snapshot.groupCount,
                                                                             readableProcessCount: snapshot.readableProcessCount, unreadableProcessCount: snapshot.unreadableProcessCount,
                                                                             readableFootprintBytes: snapshot.readableFootprintBytes, readableCPUPercent: snapshot.readableCPUPercent,
                                                                             intervalSeconds: snapshot.intervalSeconds, limitations: [])), as: UTF8.self)
        let expected = #"{"groupCount":1,"groups":[{"cpuPercent":25,"diskReadBytesPerSecond":1024,"diskWriteBytesPerSecond":512,"footprintBytes":4096,"id":"app:Editor","name":"Editor","powerWatts":0.5,"processCount":1,"processes":[{"cpuPercent":25,"footprintBytes":4096,"name":"Editor Helper","pid":7}]}],"intervalSeconds":2,"limitations":[],"readableCPUPercent":25,"readableFootprintBytes":4096,"readableProcessCount":1,"timestamp":"1970-01-01T00:00:00Z","unreadableProcessCount":2}"#
        XCTAssertEqual(line, expected + "\n")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(ProcessSnapshot.self, from: Data(line.utf8)).groups, snapshot.groups)
        // The real limitations text is plain prose: no path in it either.
        let full = String(decoding: try SnapshotJSON.line(snapshot), as: UTF8.self)
        XCTAssertFalse(full.contains("/"))
        XCTAssertEqual(full.filter { $0 == "\n" }.count, 1)
        requireSendable(snapshot)
    }

    // MARK: Fixtures

    private func process(_ pid: Int32, _ group: String, name: String? = nil, start: UInt64 = 1, footprint: UInt64 = 0,
                         cpuMs: UInt64 = 0, energyMJ: UInt64? = nil, read: UInt64 = 0, written: UInt64 = 0) -> ProcessCounters {
        ProcessCounters(pid: pid, startAbstime: start, name: name ?? group, groupID: "app:" + group, groupName: group,
                        footprintBytes: footprint, cpuTimeNs: cpuMs * 1_000_000, energyNJ: energyMJ.map { $0 * 1_000_000 },
                        diskReadBytes: read, diskWrittenBytes: written)
    }

    private func sweep(at seconds: Double, _ processes: [ProcessCounters], total: Int? = nil) -> ProcessSweep {
        ProcessSweep(machTicks: UInt64(seconds * 1_000), uptimeNs: UInt64(seconds * 1_000_000_000), processes: processes,
                     totalProcessCount: total ?? processes.count)
    }

    private func requireSendable<T: Sendable>(_ value: T) {}
}
