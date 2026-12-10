import Foundation
import BatteryCore
import SystemCore
import DeviceCore
import Darwin

/// What the arguments ask for. Parsing is separate from running so that a bad argument
/// stops the tool before anything is read.
private struct Options {
    var battery = false
    var system = false
    var processes = false
    var devices = false
    var help = false
    /// Groups listed by --processes.
    var processLimit = 15
    /// Seconds between lines with --watch; nil prints one snapshot and exits.
    var watchInterval: Double?

    var sectionCount: Int { [battery, system, processes, devices].filter { $0 }.count }

    /// Nil for anything the tool does not understand.
    static func parse(_ arguments: [String]) -> Options? {
        var options = Options()
        var index = 0
        /// The value after a flag, if the next argument is not another flag.
        func optionalValue() -> String? {
            guard index + 1 < arguments.count, !arguments[index + 1].hasPrefix("-") else { return nil }
            index += 1
            return arguments[index]
        }
        while index < arguments.count {
            switch arguments[index] {
            case "--help", "-h": options.help = true
            case "--battery": options.battery = true
            case "--system": options.system = true
            case "--devices": options.devices = true
            case "--all":
                options.battery = true
                options.system = true
                options.processes = true
            case "--processes":
                options.processes = true
                if let value = optionalValue() {
                    guard let limit = Int(value), (1...1000).contains(limit) else { return nil }
                    options.processLimit = limit
                }
            case "--watch":
                options.watchInterval = 2
                if let value = optionalValue() {
                    guard let seconds = Double(value), (0.2...3600).contains(seconds) else { return nil }
                    options.watchInterval = seconds
                }
            default: return nil
            }
            index += 1
        }
        // The battery snapshot is the default section, as it always was.
        if options.sectionCount == 0 { options.battery = true }
        // A device query can take seconds and opens a device session: not something to repeat in a loop.
        if options.watchInterval != nil, options.devices { return nil }
        return options
    }
}

/// Several sections in one object. Sections that were not asked for are omitted.
private struct CombinedSnapshot: Encodable {
    var battery: BatterySnapshot?
    var system: SystemSnapshot?
    var processes: ProcessSnapshot?
    var devices: DeviceSnapshot?
}

@main
struct MonitorCLI {
    private static let usage = """
        Usage: local-monitor-cli [--battery] [--system] [--processes [N]] [--devices] [--all]
                                 [--watch [seconds]] [--help | -h]
        Sections can be combined. One section prints that snapshot; several print one object
        with the keys "battery", "system", "processes" and "devices".
        (default) --battery: one event-independent read-only battery snapshot.
        --system: CPU (with per-core usage), GPU, memory, disks, disk I/O and network.
        --processes [N]: the current user's processes grouped per app, the N groups with the
                   largest memory footprint (default 15, at most 1000) and totals. Processes
                   of other users cannot be read and are only counted.
        --devices: one local iPhone/iPad query, no pairing or user-content reads.
        --all: --battery --system --processes; does not query mobile devices.
        --watch [seconds]: print one compact JSON object per line (NDJSON) every `seconds`
                   (default 2, 0.2 to 3600) until interrupted. The first line has no rates or
                   CPU percentages; they start with the second. Not available with --devices.
        Without --watch, --system and --processes take two readings one second apart, so
        that rates and CPU percentages are present.
        No charging controls, root access, SMC writes, history database or telemetry.
        Unknown values are omitted. Dates use ISO 8601.
        Exit: 0 snapshot/no device, 1 encoding error, 2 invalid arguments,
              3 battery availability unknown, 4 device interface unavailable/timeout,
              5 process list unavailable. When several apply, the lowest is returned.
        """

    static func main() async {
        guard let options = Options.parse(Array(CommandLine.arguments.dropFirst())) else {
            FileHandle.standardError.write(Data("Unsupported arguments. Use --help.\n".utf8))
            exit(2)
        }
        if options.help {
            print(usage)
            return
        }
        do {
            // Readers keep the baselines that rates and percentages are measured against.
            let systemReader = options.system ? SystemReader() : nil
            let processReader = options.processes ? ProcessReader() : nil
            if let interval = options.watchInterval {
                let start = ProcessInfo.processInfo.systemUptime
                var line = 0
                while true {
                    let snapshot = await collect(options, systemReader: systemReader, processReader: processReader)
                    FileHandle.standardOutput.write(try encode(snapshot, options: options, compact: true))
                    // Lines stay on a fixed schedule; a slow read does not shift the following ones.
                    line += 1
                    let pause = start + Double(line) * interval - ProcessInfo.processInfo.systemUptime
                    if pause > 0 { try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000)) }
                }
            }
            if systemReader != nil || processReader != nil {
                // A baseline first: CPU percentages and rates describe the second that follows.
                _ = systemReader?.read()
                _ = processReader?.read(limit: 0, membersPerGroup: 0)
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
            let snapshot = await collect(options, systemReader: systemReader, processReader: processReader)
            FileHandle.standardOutput.write(try encode(snapshot, options: options, compact: false))
            if let status = exitStatus(snapshot) { exit(status) }
        } catch {
            FileHandle.standardError.write(Data("Could not produce monitoring snapshot: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    private static func collect(_ options: Options, systemReader: SystemReader?, processReader: ProcessReader?) async -> CombinedSnapshot {
        var snapshot = CombinedSnapshot()
        if options.battery { snapshot.battery = BatteryReader().read() }
        snapshot.system = systemReader?.read()
        snapshot.processes = processReader?.read(limit: options.processLimit)
        if options.devices { snapshot.devices = await DeviceReader().read(timeout: 5) }
        return snapshot
    }

    /// A single section is printed as that snapshot itself, as the tool always did; several
    /// sections are printed as one object.
    private static func encode(_ snapshot: CombinedSnapshot, options: Options, compact: Bool) throws -> Data {
        func data<T: Encodable>(_ value: T) throws -> Data {
            try compact ? SnapshotJSON.line(value) : SnapshotJSON.pretty(value)
        }
        if options.sectionCount == 1 {
            if let battery = snapshot.battery { return try data(battery) }
            if let system = snapshot.system { return try data(system) }
            if let processes = snapshot.processes { return try data(processes) }
            if let devices = snapshot.devices { return try data(devices) }
        }
        return try data(snapshot)
    }

    /// Nil when every requested section could be read.
    private static func exitStatus(_ snapshot: CombinedSnapshot) -> Int32? {
        if snapshot.battery?.availability == .unknown { return 3 }
        if let devices = snapshot.devices, devices.status == .unavailable || devices.status == .timedOut { return 4 }
        // The tool's own process is always readable, so an empty list means the listing failed.
        if let processes = snapshot.processes, processes.readableProcessCount == 0 { return 5 }
        return nil
    }
}
