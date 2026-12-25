import Foundation
import BatteryCore
import SystemCore
import DeviceCore
import Darwin

/// What one reading of a section produced.
private struct SectionResult {
    let value: any Encodable
    /// Set when the section could not be read; the numbers are listed in the usage text.
    var exitStatus: Int32?
}

/// What the tool keeps for a requested section from one reading to the next.
private struct SectionReader {
    /// Takes a first reading that only serves as the baseline for rates and percentages.
    /// Nil for a section that has none.
    var baseline: (() -> Void)?
    let read: () async -> SectionResult
}

/// One section of the output: its flag, its key in a combined object, its help text and the
/// way to read it. Each section is one entry of `sections` and nothing else in this file
/// knows about it, so a section can be added or removed without touching the others.
private struct Section {
    let flag: String
    let key: String
    /// Whether --all includes it. Only stable sections that use public interfaces and say
    /// nothing about what the user runs or owns; the rest must be named.
    var inAll = true
    /// Whether --watch may repeat it.
    var watchable = true
    let help: String
    /// Called once, before the first reading. A reader that keeps state between readings
    /// (a baseline, a connection) lives in the closures this returns.
    let makeReader: (Options) -> SectionReader
}

private let sections: [Section] = [
    Section(flag: "--battery", key: "battery", help: """
        --battery: one event-independent read-only battery snapshot, with the whole Mac's
                   power where the battery driver publishes it. This is the default when
                   no section is named.
        """) { _ in
        SectionReader(read: {
            let snapshot = BatteryReader().read()
            return SectionResult(value: snapshot, exitStatus: snapshot.availability == .unknown ? 3 : nil)
        })
    },
    Section(flag: "--accessories", key: "accessories", inAll: false, help: """
        --accessories: batteries of wireless accessories (earbuds and their case, keyboard,
                   mouse, trackpad): kind, name, charge and charging state. Identifiers are
                   never read. Experimental: uses an undocumented system function.
        """) { options in
        SectionReader(read: {
            let snapshot = AccessoryBatteryReader().read()
            return SectionResult(value: options.hideNames ? snapshot.hidingNames() : snapshot)
        })
    },
    Section(flag: "--system", key: "system", help: """
        --system: CPU (with per-core usage), GPU, memory, disks, disk I/O and network.
        """) { _ in
        // Not the purgeable space: asking macOS for it costs about 15 ms and hundreds of log
        // lines per volume, too much for a section that --all and --watch read every time.
        let reader = SystemReader()
        return SectionReader(baseline: { _ = reader.read() }, read: { SectionResult(value: reader.read()) })
    },
    Section(flag: "--host", key: "host", help: """
        --host: chip, model identifier, core counts, memory, macOS version and build, kernel
                   release, GPU cores and boot time. No computer, host or user name.
        """) { _ in
        // Nothing in it changes while the Mac is up: read once, repeated on every line.
        let info = HostInfoReader.read()
        return SectionReader(read: { SectionResult(value: info) })
    },
    Section(flag: "--processes", key: "processes", inAll: false, help: """
        --processes [N]: the current user's processes grouped per app, the N groups with the
                   largest memory footprint (default 15, at most 1000) and totals. Processes
                   of other users cannot be read and are only counted. The output names the
                   apps and programs you are running: check it before sharing it.
        """) { options in
        let reader = ProcessReader()
        return SectionReader(baseline: { _ = reader.read(limit: 0, membersPerGroup: 0) }, read: {
            let snapshot = reader.read(limit: options.processLimit)
            // The tool's own process is always readable, so an empty list means the listing failed.
            return SectionResult(value: snapshot, exitStatus: snapshot.readableProcessCount == 0 ? 5 : nil)
        })
    },
    Section(flag: "--activity", key: "activity", inAll: false, help: """
        --activity: last sleep and wake, seconds since the last keyboard or pointer input,
                   thermal pressure, process and thread counts, and whether a microphone or a
                   camera is in use by any app. Devices are only asked whether they run: no
                   app is named and no permission is needed.
        """) { _ in
        let reader = SystemActivityReader()
        return SectionReader(read: { SectionResult(value: ActivityOutput(system: reader.read(), capture: CaptureActivityReader.read())) })
    },
    Section(flag: "--gpu-apps", key: "gpu-apps", inAll: false, help: """
        --gpu-apps: the current user's apps by GPU time over one second, as a share of that
                   time (Apple Silicon). Other users' processes are only counted. The output
                   names the apps you are running: check it before sharing it.
        """) { _ in
        let reader = GPUAppReader()
        return SectionReader(baseline: { _ = reader.read() }, read: { SectionResult(value: reader.read()) })
    },
    Section(flag: "--wifi", key: "wifi", help: """
        --wifi: Wi-Fi link quality: signal and noise in dBm, signal-to-noise ratio, transmit
                   rate, channel, band, width and 802.11 mode. The network name and all
                   addresses are never read, so no Location permission is needed.
        """) { _ in
        let reader = WiFiReader()
        return SectionReader(read: { SectionResult(value: reader.read()) })
    },
    Section(flag: "--devices", key: "devices", inAll: false, watchable: false, help: """
        --devices: one query of the iPhones and iPads this Mac already trusts, by USB cable or
                   on the same Wi-Fi network: name, model, OS version and battery. No pairing,
                   identifier or user-content reads.
        """) { options in
        SectionReader(read: {
            let snapshot = await DeviceReader().read(timeout: 8)
            return SectionResult(value: options.hideNames ? snapshot.hidingNames() : snapshot,
                                 exitStatus: snapshot.status == .unavailable || snapshot.status == .timedOut ? 4 : nil)
        })
    },
    Section(flag: "--peripherals", key: "peripherals", inAll: false, help: """
        --peripherals: USB devices (product and vendor name, kind, link speed, bus current
                   drawn and available, hubs before the devices behind them; built-in devices
                   are left out), displays (name, resolution in points and pixels, refresh
                   rate), audio devices (name, transport, channels, sample rate, defaults) and
                   game controllers (name, battery). Bluetooth devices are not listed: that
                   needs the Bluetooth permission, which only the app asks for.
        """) { options in
        SectionReader(read: {
            let snapshot = await PeripheralReader.read()
            return SectionResult(value: options.hideNames ? snapshot.hidingNames() : snapshot)
        })
    },
    Section(flag: "--sensors", key: "sensors", inAll: false, help: """
        --sensors: temperatures in °C of the processor (hottest sampled die sensor), the SSD
                   and the battery, on Apple Silicon. Experimental: uses undocumented
                   system functions (not the SMC) and reports "unavailable" without them.
        """) { _ in
        // One reader for every line: it keeps its connection and knows the hot sensors.
        let reader = TemperatureReader()
        return SectionReader(read: { SectionResult(value: reader.read()) })
    },
]

/// What the arguments ask for. Parsing is separate from running so that a bad argument
/// stops the tool before anything is read.
private struct Options {
    /// Keys of the requested sections.
    var requested: Set<String> = []
    /// Keys of the sections whose exit status counts: those named by their own flag, and the
    /// default battery section. A section that only --all brought in never fails the run,
    /// as --all never did.
    var named: Set<String> = []
    var help = false
    /// --hide-names: device, accessory and peripheral names are left out of the output.
    var hideNames = false
    /// Groups listed by --processes.
    var processLimit = 15
    /// Seconds between lines with --watch; nil prints one snapshot and exits.
    var watchInterval: Double?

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
            let argument = arguments[index]
            switch argument {
            case "--help", "-h": options.help = true
            case "--hide-names": options.hideNames = true
            case "--all":
                for section in sections where section.inAll { options.requested.insert(section.key) }
            case "--watch":
                options.watchInterval = 2
                if let value = optionalValue() {
                    guard let seconds = Double(value), (0.2...3600).contains(seconds) else { return nil }
                    options.watchInterval = seconds
                }
            default:
                guard let section = sections.first(where: { $0.flag == argument }) else { return nil }
                options.requested.insert(section.key)
                options.named.insert(section.key)
                if section.key == "processes", let value = optionalValue() {
                    guard let limit = Int(value), (1...1000).contains(limit) else { return nil }
                    options.processLimit = limit
                }
            }
            index += 1
        }
        // The battery snapshot is the default section, as it always was.
        if options.requested.isEmpty {
            options.requested.insert("battery")
            options.named.insert("battery")
        }
        // A device query can take seconds and opens a device session: not something to repeat in a loop.
        if options.watchInterval != nil, sections.contains(where: { !$0.watchable && options.requested.contains($0.key) }) { return nil }
        return options
    }
}

/// `--activity`: the Mac's activity with the microphone and camera states added to the same
/// object (both encode into one container, as a subclass adds its keys to its superclass's).
private struct ActivityOutput: Encodable {
    enum Key: String, CodingKey { case microphone, camera }
    let system: SystemActivity
    let capture: CaptureActivity

    func encode(to encoder: Encoder) throws {
        try system.encode(to: encoder)
        var container = encoder.container(keyedBy: Key.self)
        try container.encodeIfPresent(capture.microphone, forKey: .microphone)
        try container.encodeIfPresent(capture.camera, forKey: .camera)
    }
}

/// Lets values of different snapshot types share one JSON object. The snapshot encodes
/// itself into the given encoder, so dates and key order follow `SnapshotJSON`.
private struct AnyEncodable: Encodable {
    let base: any Encodable
    func encode(to encoder: Encoder) throws { try base.encode(to: encoder) }
}

@main
struct MonitorCLI {
    private static var usage: String {
        """
        Usage: local-monitor-cli [section ...] [--all] [--hide-names] [--watch [seconds]] [--help | -h]
        Sections can be combined. One section prints that snapshot; several print one object
        with one key per section: the flag without its dashes.
        \(sections.map { $0.help }.joined(separator: "\n"))
        --all: --battery, --system, --host and --wifi. The process list, activity, GPU
                   apps, accessories, sensors, mobile devices and peripherals are read only
                   when named, and can be combined with --all. A section that only --all
                   brings in never sets the exit status.
        --hide-names: leave out the names of devices, accessories and peripherals (they can
                   contain the owner's name). Serial numbers, UDIDs and addresses are never
                   read either way. Check names and other output before sharing it.
        --watch [seconds]: print one compact JSON object per line (NDJSON) every `seconds`
                   (default 2, 0.2 to 3600) until interrupted. The first line has no rates or
                   CPU percentages; they start with the second. Not available with --devices.
        Without --watch, --system, --processes and --gpu-apps take two readings one second
        apart, so that rates and percentages are present.
        No charging controls, root access, SMC writes, history database or telemetry.
        Unknown values are omitted. Dates use ISO 8601.
        Exit: 0 snapshot/no device, 1 encoding or output error, 2 invalid arguments,
              3 battery availability unknown, 4 device interface unavailable/timeout,
              5 process list unavailable; 3 to 5 only for a section named by its flag
              (or the default battery section). When several apply, the lowest is returned.
              Every other section exits 0: a value that is absent is an answer, not an error.
        """
    }

    static func main() async {
        // A parent that ignores SIGPIPE passes that on: a write to a closed pipe would then
        // fail with EPIPE, and FileHandle turns that into an uncaught exception, a crash
        // report and status 134. With the default disposition the tool ends the way every
        // command-line tool does when its reader goes away (`--watch | head` stops quietly).
        signal(SIGPIPE, SIG_DFL)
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
            let active = sections.filter { options.requested.contains($0.key) }.map { (key: $0.key, reader: $0.makeReader(options)) }
            if let interval = options.watchInterval {
                let start = ProcessInfo.processInfo.systemUptime
                var line = 0
                while true {
                    let results = await collect(active)
                    try FileHandle.standardOutput.write(contentsOf: try encode(results, compact: true))
                    // Lines stay on a fixed schedule; a slow read does not shift the following ones.
                    // Slots missed in a stall (a stopped job, a blocked pipe) are skipped, not caught up.
                    let elapsed = ProcessInfo.processInfo.systemUptime - start
                    line = max(line + 1, Int(min(elapsed / interval, 1e15)) + 1)
                    let pause = start + Double(line) * interval - ProcessInfo.processInfo.systemUptime
                    if pause > 0 { try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000)) }
                }
            }
            let baselines = active.compactMap { $0.reader.baseline }
            if !baselines.isEmpty {
                // A baseline first: CPU percentages and rates describe the second that follows.
                for baseline in baselines { baseline() }
                try await Task.sleep(nanoseconds: 1_000_000_000)
            }
            let results = await collect(active)
            // Throws instead of raising an exception when standard output is closed.
            try FileHandle.standardOutput.write(contentsOf: try encode(results, compact: false))
            if let status = results.filter({ options.named.contains($0.key) }).compactMap({ $0.result.exitStatus }).min() { exit(status) }
        } catch {
            FileHandle.standardError.write(Data("Could not produce monitoring snapshot: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    /// Reads the requested sections one after the other, in the order of `sections`.
    private static func collect(_ active: [(key: String, reader: SectionReader)]) async -> [(key: String, result: SectionResult)] {
        var results: [(key: String, result: SectionResult)] = []
        for entry in active { results.append((entry.key, await entry.reader.read())) }
        return results
    }

    /// A single section is printed as that snapshot itself, as the tool always did; several
    /// sections are printed as one object.
    private static func encode(_ results: [(key: String, result: SectionResult)], compact: Bool) throws -> Data {
        func data<T: Encodable>(_ value: T) throws -> Data {
            try compact ? SnapshotJSON.line(value) : SnapshotJSON.pretty(value)
        }
        if results.count == 1 { return try data(AnyEncodable(base: results[0].result.value)) }
        return try data(Dictionary(uniqueKeysWithValues: results.map { ($0.key, AnyEncodable(base: $0.result.value)) }))
    }
}
