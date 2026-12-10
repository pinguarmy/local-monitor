import Foundation
import Darwin

// EXPERIMENTAL: THIS FILE USES UNDOCUMENTED SYSTEM INTERFACES.
//
// macOS has no public API for temperatures in degrees. This reader asks the HID event system
// for its temperature sensors, the way the system's own tools do. Four of the six IOKit
// functions it needs appear in no public header (IOHIDEventSystemClientCreate,
// IOHIDEventSystemClientSetMatching, IOHIDServiceClientCopyEvent, IOHIDEventGetFloatValue),
// and the sensor names it recognises ("PMU tdie1", "NAND CH0 temp", "gas gauge battery") are
// not documented anywhere either. Any macOS release, and any new chip, may change or remove
// them. When that happens this reader reports that it is unavailable; it must never be the
// reason anything else in the app fails.
//
// What keeps that promise:
//   - every function is resolved at run time with dlsym, so there is no link-time dependency;
//     if one is missing nothing is called at all;
//   - only sensors whose name is on a short list are read, and a value outside 0...130 °C
//     is dropped, never shown;
//   - a reading that cannot be trusted is nil, not zero.
//
// This is NOT the SMC: no SMC connection is opened, no key is read, nothing is written, and
// no privilege is needed. Fans are not read (that would need the SMC). Apple Silicon only.

/// Whether the experimental sensor interface answered.
public enum TemperatureStatus: String, Codable, Sendable {
    /// At least one sensor returned a plausible temperature in this reading.
    case available
    /// Not an Apple Silicon process: Intel Macs, and the Intel build running under Rosetta.
    case unsupported
    /// Apple Silicon, but the interface is missing, lists no known sensor, or nothing
    /// plausible came back. Hide the row; the next reading may differ.
    case unavailable
}

/// One reading of the few sensors this reader samples. Every temperature is in °C and is nil
/// when its sensor is absent or did not return a value between 0 and 130.
public struct TemperatureSnapshot: Codable, Sendable, Equatable {
    public let timestamp: Date
    public let status: TemperatureStatus
    /// The hottest of the processor die sensors sampled in this reading. A reading samples a
    /// few of them (see `TemperatureReader.dieSensorsPerRead`) and always includes the ones
    /// that were hottest last time, so this follows the hot spot instead of one fixed place.
    public let socCelsius: Double?
    /// The internal SSD's own sensor.
    public let storageCelsius: Double?
    /// The battery gauge's sensor. `BatterySnapshot.temperatureCelsius` is the same
    /// measurement through a different path; prefer that one where a battery view exists.
    public let batteryCelsius: Double?
    public let limitations: [String]

    public init(timestamp: Date = Date(), status: TemperatureStatus, socCelsius: Double? = nil,
                storageCelsius: Double? = nil, batteryCelsius: Double? = nil, limitations: [String] = []) {
        self.timestamp = timestamp
        self.status = status
        self.socCelsius = socCelsius
        self.storageCelsius = storageCelsius
        self.batteryCelsius = batteryCelsius
        self.limitations = limitations
    }
}

/// Samples a handful of temperature sensors. See the warning at the top of this file.
///
/// Cost, measured on an M2: each sensor is a synchronous round trip of about a millisecond
/// in which this process mostly waits. A reading samples about six sensors and takes 4 to
/// 7 ms, about 0.5 ms of it CPU; the first one also samples every die sensor once and takes
/// 25 to 70 ms.
/// So: own one instance on a background queue, never read on the main thread, and read
/// every 5 seconds or slower while the value is on screen. Holding the connection costs
/// about 1 MB and no CPU; call `reset()` to give it back when the value is hidden for long.
/// Not thread-safe and not Sendable: one queue per instance.
public final class TemperatureReader {
    /// Processor die sensors sampled per reading once the hot ones are known: half of them
    /// are the hottest of the previous readings, the rest take turns.
    public static let dieSensorsPerRead = 4
    /// The first reading after the sensors were listed samples every die sensor once to find
    /// the hot ones, up to this many.
    static let dieSensorsInFirstSweep = 32
    /// After the sensor list turned out empty or stopped answering, wait this long (seconds)
    /// before listing sensors again.
    static let rediscoveryInterval: Double = 30
    /// Consecutive readings without any plausible value before the sensor list is discarded.
    static let failuresBeforeRediscovery = 3

    public static let limitations: [String] = [
        "Experimental: temperatures come from the HID event system through undocumented IOKit functions and undocumented sensor names. They can stop working in any macOS release, in which case the status is unavailable. The SMC is not used and fans are not read.",
        "SoC is the hottest of a few processor die sensors sampled in this reading, not an average and not a case temperature. Values outside 0...130 °C are dropped. Apple Silicon only."
    ]

    #if arch(arm64)
    /// The connection, and the services it listed, sorted into the three groups that are read.
    private var client: AnyObject?
    private var dieSensors: [AnyObject] = []
    private var storageSensors: [AnyObject] = []
    private var batterySensors: [AnyObject] = []
    private var lastDieValues: [Double?] = []
    private var dieCursor = 0
    private var batteryCursor = 0
    private var needsSweep = true
    private var listedAt: Double?
    private var failures = 0
    #endif

    public init() {}

    /// Releases the connection and forgets the sensor list. The next read starts over.
    public func reset() {
        #if arch(arm64)
        discard()
        listedAt = nil
        #endif
    }

    public func read() -> TemperatureSnapshot {
        let timestamp = Date()
        #if arch(arm64)
        guard let library = HIDSensorLibrary.shared else { return Self.snapshot(timestamp, .unavailable) }
        let uptime = ProcessInfo.processInfo.systemUptime
        if client == nil {
            // Listing is the dear part; after a failure it is not repeated on every read.
            if let last = listedAt, uptime >= last, uptime - last < Self.rediscoveryInterval {
                return Self.snapshot(timestamp, .unavailable)
            }
            list(library, uptime: uptime)
        }
        guard client != nil else { return Self.snapshot(timestamp, .unavailable) }

        let selection = TemperatureMetrics.dieSelection(count: dieSensors.count, lastValues: lastDieValues, cursor: dieCursor,
                                                        budget: needsSweep ? Self.dieSensorsInFirstSweep : Self.dieSensorsPerRead)
        dieCursor = selection.nextCursor
        needsSweep = false
        var soc: Double?
        for index in selection.indices {
            let value = Self.celsius(library, dieSensors[index])
            lastDieValues[index] = value
            if let value { soc = max(soc ?? value, value) }
        }
        // More than one storage sensor is rare; the hottest is the one that matters.
        let storage = storageSensors.prefix(2).compactMap { Self.celsius(library, $0) }.max()
        var battery: Double?
        if !batterySensors.isEmpty {
            // The gauge publishes the same measurement several times: one is enough, and a
            // sensor that does not answer hands over to the next one for the following read.
            battery = Self.celsius(library, batterySensors[batteryCursor % batterySensors.count])
            if battery == nil { batteryCursor = (batteryCursor + 1) % batterySensors.count }
        }
        guard soc != nil || storage != nil || battery != nil else {
            failures += 1
            if failures >= Self.failuresBeforeRediscovery { discard() }
            return Self.snapshot(timestamp, .unavailable)
        }
        failures = 0
        return Self.snapshot(timestamp, .available, soc: soc, storage: storage, battery: battery)
        #else
        return Self.snapshot(timestamp, .unsupported)
        #endif
    }

    private static func snapshot(_ timestamp: Date, _ status: TemperatureStatus, soc: Double? = nil,
                                 storage: Double? = nil, battery: Double? = nil) -> TemperatureSnapshot {
        TemperatureSnapshot(timestamp: timestamp, status: status, socCelsius: soc, storageCelsius: storage,
                            batteryCelsius: battery, limitations: limitations)
    }

    #if arch(arm64)
    /// Opens the connection and sorts the temperature services into the three groups. Leaves
    /// `client` nil when the system offers nothing this reader recognises.
    private func list(_ library: HIDSensorLibrary, uptime: Double) {
        discard()
        listedAt = uptime
        guard let created = library.create(kCFAllocatorDefault)?.takeRetainedValue() else { return }
        // Vendor-defined usage page 0xff00, usage 5: the temperature sensors and nothing else
        // (no keyboard, pointer or other input service is matched, and no event is delivered:
        // the connection is never scheduled on a run loop or queue).
        library.setMatching(created, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        guard let services = library.copyServices(created)?.takeRetainedValue() as? [AnyObject] else { return }
        for service in services.prefix(256) {
            let name = library.copyProperty(service, "Product" as CFString)?.takeRetainedValue() as? String
            guard let kind = TemperatureMetrics.kind(productName: name) else { continue }
            switch kind {
            case .socDie: dieSensors.append(service)
            case .storage: storageSensors.append(service)
            case .battery: batterySensors.append(service)
            }
        }
        guard !dieSensors.isEmpty || !storageSensors.isEmpty || !batterySensors.isEmpty else {
            discard()
            return
        }
        lastDieValues = [Double?](repeating: nil, count: dieSensors.count)
        client = created
    }

    private func discard() {
        client = nil
        dieSensors = []
        storageSensors = []
        batterySensors = []
        lastDieValues = []
        dieCursor = 0
        batteryCursor = 0
        needsSweep = true
        failures = 0
    }

    /// One sensor's current value, or nil when it does not answer or the value is not plausible.
    private static func celsius(_ library: HIDSensorLibrary, _ service: AnyObject) -> Double? {
        guard let event = library.copyEvent(service, HIDSensorLibrary.temperatureEventType, 0, 0)?.takeRetainedValue() else { return nil }
        return TemperatureMetrics.plausible(library.floatValue(event, HIDSensorLibrary.temperatureField))
    }
    #endif
}

/// The six IOKit functions, resolved at run time. There is no linker dependency on any of
/// them: when one cannot be found, `init` fails and nothing is ever called.
struct HIDSensorLibrary {
    typealias Create = @convention(c) (CFAllocator?) -> Unmanaged<AnyObject>?
    typealias SetMatching = @convention(c) (AnyObject, CFDictionary) -> Void
    typealias CopyServices = @convention(c) (AnyObject) -> Unmanaged<CFArray>?
    typealias CopyProperty = @convention(c) (AnyObject, CFString) -> Unmanaged<CFTypeRef>?
    typealias CopyEvent = @convention(c) (AnyObject, Int64, Int32, Int64) -> Unmanaged<AnyObject>?
    typealias FloatValue = @convention(c) (AnyObject, Int32) -> Double

    /// kIOHIDEventTypeTemperature.
    static let temperatureEventType: Int64 = 15
    /// The event's temperature field: the event type in the upper 16 bits, field 0.
    static let temperatureField: Int32 = 15 << 16
    static let path = "/System/Library/Frameworks/IOKit.framework/IOKit"
    static let symbolNames = [
        "IOHIDEventSystemClientCreate", "IOHIDEventSystemClientSetMatching", "IOHIDEventSystemClientCopyServices",
        "IOHIDServiceClientCopyProperty", "IOHIDServiceClientCopyEvent", "IOHIDEventGetFloatValue"
    ]
    /// Resolved once per process. Nil when IOKit lacks any of the six functions.
    static let shared = HIDSensorLibrary()

    let create: Create
    let setMatching: SetMatching
    let copyServices: CopyServices
    let copyProperty: CopyProperty
    let copyEvent: CopyEvent
    let floatValue: FloatValue

    init?(path: String = HIDSensorLibrary.path,
          resolve: (UnsafeMutableRawPointer, String) -> UnsafeMutableRawPointer? = { dlsym($0, $1) }) {
        // IOKit is already part of the process; this only looks the image up.
        guard let handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL) else { return nil }
        var addresses: [UnsafeMutableRawPointer] = []
        for name in Self.symbolNames {
            guard let address = resolve(handle, name) else { return nil }
            addresses.append(address)
        }
        create = unsafeBitCast(addresses[0], to: Create.self)
        setMatching = unsafeBitCast(addresses[1], to: SetMatching.self)
        copyServices = unsafeBitCast(addresses[2], to: CopyServices.self)
        copyProperty = unsafeBitCast(addresses[3], to: CopyProperty.self)
        copyEvent = unsafeBitCast(addresses[4], to: CopyEvent.self)
        floatValue = unsafeBitCast(addresses[5], to: FloatValue.self)
    }
}

/// What a recognised sensor measures.
enum TemperatureSensorKind: Equatable {
    case socDie, storage, battery
}

/// Which sensors are read and which values are believed. Pure, so it is tested without hardware.
enum TemperatureMetrics {
    /// The group a sensor belongs to, from its product name, or nil for a sensor this reader
    /// does not read. Names seen on an M2: "PMU tdie1"..."PMU2 tdie8" (processor die),
    /// "NAND CH0 temp" (SSD), "gas gauge battery". "PMU tcal" is a constant calibration
    /// channel, and the "PMU tdev" board sensors include some that report below zero: both
    /// are left out. The "MTR Temp" names are what the M1 generation uses according to the
    /// open-source Stats project; they were not available to verify.
    static func kind(productName: String?) -> TemperatureSensorKind? {
        guard let name = productName?.lowercased(), !name.isEmpty, name.count <= 64 else { return nil }
        if name.contains("tcal") { return nil }
        if name.contains("tdie") { return .socDie }
        for prefix in ["pacc mtr temp", "eacc mtr temp", "soc mtr temp", "gpu mtr temp"] where name.hasPrefix(prefix) { return .socDie }
        if name.hasPrefix("nand") { return .storage }
        if name.contains("gas gauge battery") { return .battery }
        return nil
    }

    /// A value is believed only strictly between 0 and 130 °C. Sensors that are not populated
    /// answer with small negative numbers; silicon above 130 °C would already be shut down.
    static func plausible(_ celsius: Double) -> Double? {
        celsius.isFinite && celsius > 0 && celsius < 130 ? celsius : nil
    }

    /// Which die sensors to sample now. With no more sensors than the budget: all of them.
    /// Otherwise the hottest half of the budget from the previous values (so the reported
    /// maximum keeps following the hot spot) and, for the rest, sensors taking turns from
    /// `cursor` on (so a new hot spot is found within a few readings).
    static func dieSelection(count: Int, lastValues: [Double?], cursor: Int, budget: Int) -> (indices: [Int], nextCursor: Int) {
        guard count > 0, budget > 0 else { return ([], 0) }
        guard count > budget else { return (Array(0..<count), 0) }
        let known = lastValues.prefix(count).enumerated().compactMap { entry in entry.element.map { (index: entry.offset, value: $0) } }
        var chosen = known.sorted { $0.value != $1.value ? $0.value > $1.value : $0.index < $1.index }
            .prefix(max(1, budget / 2)).map { $0.index }
        var next = ((cursor % count) + count) % count
        var steps = 0
        while chosen.count < budget, steps < count {
            if !chosen.contains(next) { chosen.append(next) }
            next = (next + 1) % count
            steps += 1
        }
        return (chosen, next)
    }
}
