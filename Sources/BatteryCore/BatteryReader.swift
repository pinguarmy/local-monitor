import Foundation
import IOKit
import IOKit.ps

/// Reads public power-source APIs and fixed allowlists of read-only registry properties.
/// Does not invoke shell commands, SMC, network requests, or charging controls.
public struct BatteryReader: Sendable {
    public init() {}

    public func read() -> BatterySnapshot {
        let sources = Self.powerSources()
        let registry = Self.registry(packTemperatureNeeded: BatteryDecoder.needsPackTemperature(powerSources: sources.values))
        #if arch(x86_64)
        // Apple's open-source Intel driver publishes the original SBS decikelvin value.
        let unit: BatteryTemperatureUnit? = .deciKelvin
        #else
        // Do not assign Intel SBS units to an undocumented Apple Silicon top-level value.
        let unit: BatteryTemperatureUnit? = nil
        #endif
        return BatteryDecoder.decode(
            powerSources: sources.values, registry: registry.values, date: Date(),
            readErrors: sources.errors + registry.errors, registryTemperatureUnit: unit,
            adapter: Self.adapter(), powerTelemetry: registry.telemetry
        )
    }

    private static func powerSources() -> (values: [[String: Any]], errors: [BatteryReadError]) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return ([], [.powerSourcesUnavailable])
        }
        let keys = [
            "Type", "Transport Type", "Is Present", "Current Capacity", "Max Capacity",
            "Power Source State", "Is Charging", "Is Charged", "BatteryHealthCondition", "BatteryHealth",
            "Temperature", "Voltage", "Current", "Time to Empty", "Time to Full Charge"
        ]
        var values: [[String: Any]] = []
        var errors: [BatteryReadError] = []
        for item in list {
            guard let source = IOPSGetPowerSourceDescription(info, item)?.takeUnretainedValue() as? [String: Any] else {
                if !errors.contains(.powerSourceDescriptionUnavailable) { errors.append(.powerSourceDescriptionUnavailable) }
                continue
            }
            guard (source["Type"] as? String) == "InternalBattery" || (source["Transport Type"] as? String) == "Internal" else { continue }
            var result: [String: Any] = [:]
            for key in keys { result[key] = source[key] }
            values.append(result)
        }
        return (values, errors)
    }

    private static func adapter() -> [String: Any] {
        // The details dictionary also carries identifiers such as serial numbers. Never enumerate,
        // log, persist or forward it; copy only the numeric Watts value (kIOPSPowerAdapterWattsKey).
        guard let details = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
              let watts = details["Watts"] as? NSNumber, CFGetTypeID(watts) != CFBooleanGetTypeID() else { return [:] }
        return ["Watts": watts]
    }

    /// One lookup of the battery service serves the battery values and the power telemetry.
    /// Each top-level value is requested by name, so the entry's other properties (a serial
    /// number among them) are never copied into this process.
    private static func registry(packTemperatureNeeded: Bool) -> (values: [String: Any], telemetry: [String: Any], errors: [BatteryReadError]) {
        var values: [String: Any] = [:]
        var telemetry: [String: Any] = [:]
        var errors: [BatteryReadError] = []
        var iterator: io_iterator_t = 0
        let status = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"), &iterator)
        if status != KERN_SUCCESS {
            errors.append(.registryUnavailable)
        } else {
            defer { IOObjectRelease(iterator) }
            let service = IOIteratorNext(iterator)
            if service != IO_OBJECT_NULL {
                defer { IOObjectRelease(service) }
                // VirtualTemperature is not requested: the decoder never substitutes it.
                for key in ["BatteryInstalled", "DesignCapacity", "AppleRawMaxCapacity", "MaxCapacity", "NominalChargeCapacity",
                            "CycleCount", "Temperature", "Voltage", "Amperage"] {
                    values[key] = property(service, key)
                }
                // The container is copied only when a top-level capacity is missing (newer
                // systems publish the nominal charge capacity only inside it).
                if BatteryDecoder.needsBatteryData(registry: values) || values["NominalChargeCapacity"] == nil {
                    let data = numericFields(service, container: "BatteryData",
                                             keys: ["FullChargeCapacity", "DesignCapacity", "NominalChargeCapacity"])
                    if !data.isEmpty { values["BatteryData"] = data }
                }
                // Missing optional temperature is not an error. A matched service with no
                // readable allowlisted properties is unavailable, not evidence of no battery.
                if values.isEmpty { errors.append(.registryUnavailable) }
                // Whole-system power lives on the same service. It is kept apart from `values`
                // so that it can never be what makes a battery look present.
                telemetry = numericFields(service, container: "PowerTelemetryData", keys: PowerTelemetryDecoder.fields)
                if !telemetry.isEmpty, let updated = property(service, PowerTelemetryDecoder.updateTimeKey) as? NSNumber,
                   CFGetTypeID(updated) != CFBooleanGetTypeID() {
                    telemetry[PowerTelemetryDecoder.updateTimeKey] = updated
                }
            }
        }

        // Newer macOS versions expose temperature on this separate service. Match its
        // fixed name, read only BatteryData, and immediately discard everything but Temperature.
        // Reference: https://github.com/exelban/stats/blob/master/Modules/Battery/readers.swift
        // Skipped when IOPowerSources already supplied a valid temperature, which the decoder prefers.
        if packTemperatureNeeded {
            let pack = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceNameMatching("AppleSmartBatteryPack"))
            if pack != IO_OBJECT_NULL {
                defer { IOObjectRelease(pack) }
                let data = numericFields(pack, container: "BatteryData", keys: ["Temperature"])
                if !data.isEmpty { values["BatteryPackData"] = data }
            }
        }
        return (values, telemetry, errors)
    }

    /// The battery's power alone, for a chart that samples it every few seconds: Voltage ×
    /// Amperage of the battery service, as in `BatterySnapshot.powerWatts`, and nothing else
    /// (two properties, about 17 µs on an M2). Watts, positive while the battery charges; nil
    /// without a battery or without a valid pair of values. Any thread.
    public static func readPower() -> Double? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        return power(voltage: property(service, "Voltage"), amperage: property(service, "Amperage"))
    }

    /// Voltage [mV] × Amperage [mA] / 1e6 with the decoder's checks: a voltage of 0...30 000 mV
    /// and a whole, signed amperage within ±30 000 mA. Booleans are not numbers.
    static func power(voltage: Any?, amperage: Any?) -> Double? {
        func number(_ value: Any?) -> Double? {
            guard let value = value as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite else { return nil }
            return value.doubleValue
        }
        guard let volts = number(voltage), (0...30_000).contains(volts),
              let amps = number(amperage), amps.rounded() == amps, abs(amps) <= 30_000 else { return nil }
        return volts * amps / 1_000_000
    }

    private static func property(_ service: io_registry_entry_t, _ key: String) -> CFTypeRef? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func numericFields(_ service: io_registry_entry_t, container: String, keys: [String]) -> [String: Any] {
        // IOKit cannot fetch a nested field independently. Never enumerate, log, persist,
        // or forward the container; copy only numeric fields from the explicit allowlist.
        guard let data = property(service, container) as? [String: Any] else { return [:] }
        var result: [String: Any] = [:]
        for key in keys {
            if let number = data[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() { result[key] = number }
        }
        return result
    }
}
