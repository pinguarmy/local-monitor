import Foundation
import Darwin

/// Facts about this Mac that do not change while the app runs: core counts by kind, the
/// installed memory, the chip's name, the model identifier and the macOS version, read once
/// with a few sysctls (microseconds, no root) so the header chip has them before the first
/// system sample. Nothing else about the machine is read here.
struct MachineFacts: Equatable {
    var performanceCores: Int?
    var efficiencyCores: Int?
    var logicalCores: Int?
    var memoryBytes: UInt64?
    /// "Apple M2" (`machdep.cpu.brand_string`). Only an Apple chip's name is kept: an Intel
    /// brand string is a long marketing line that does not fit the header chip.
    var chipName: String?
    /// "Mac14,2" (`hw.model`).
    var modelIdentifier: String?
    /// "27.0.1": major.minor, and .patch when it is not 0.
    var osVersion: String?
    /// "25A123" (`kern.osversion`).
    var osBuild: String?

    static let current = MachineFacts.read()

    static func read() -> MachineFacts {
        func int(_ name: String) -> Int? {
            var value: Int32 = 0
            var size = MemoryLayout<Int32>.size
            guard sysctlbyname(name, &value, &size, nil, 0) == 0, value > 0 else { return nil }
            return Int(value)
        }
        let levels = int("hw.nperflevels") ?? 0
        // Level 0 is the fastest. Only a two-level layout is described as P + E.
        let performance = levels == 2 ? int("hw.perflevel0.logicalcpu") : nil
        let efficiency = levels == 2 ? int("hw.perflevel1.logicalcpu") : nil
        let memory = ProcessInfo.processInfo.physicalMemory
        return MachineFacts(performanceCores: performance, efficiencyCores: efficiency,
                            logicalCores: ProcessInfo.processInfo.processorCount,
                            memoryBytes: memory > 0 ? memory : nil,
                            chipName: appleChipName(string("machdep.cpu.brand_string")),
                            modelIdentifier: string("hw.model"),
                            osVersion: osVersionText(ProcessInfo.processInfo.operatingSystemVersion),
                            osBuild: string("kern.osversion"))
    }

    /// A short sysctl string, trimmed; nil when the kernel does not answer or the text is empty.
    static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 1, size <= 256 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0 else { return nil }
        let bytes = buffer.prefix { $0 != 0 }
        let text = String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// "Apple M2" stays; anything that is not an Apple chip's name is dropped.
    static func appleChipName(_ brand: String?) -> String? {
        guard let brand, brand.hasPrefix("Apple "), brand.count <= 32 else { return nil }
        return brand
    }

    /// "27.0.1", or "15.1" when the patch level is 0.
    static func osVersionText(_ version: OperatingSystemVersion) -> String? {
        guard version.majorVersion > 0 else { return nil }
        let base = "\(version.majorVersion).\(version.minorVersion)"
        return version.patchVersion > 0 ? base + ".\(version.patchVersion)" : base
    }

    /// "27.0.1 (25A123)": what the machine summary says after "macOS".
    var osSummary: String? {
        guard let osVersion else { return nil }
        return osBuild.map { "\(osVersion) (\($0))" } ?? osVersion
    }
}

// MARK: - Inputs that the host-info / telemetry work (part B of the core rework) will provide

/// Every reading below comes from part B of the core work, which is not in the app yet. Each
/// is an optional input of the page models (`SystemPageModel`, `PowerPageModel`,
/// `DevicesPageModel`, `PanelChromeModel`), nil today, so wiring a reader in later means
/// writing a value into `ExtrasStore`, not changing a view. Field meanings follow the
/// FINAL-SPEC sections named on each type.
struct HostSummary: Equatable {
    /// "Apple M2" (FINAL-SPEC O3 header chip).
    var chipName: String?
    /// The one-line summary the header chip copies when clicked (chip, cores, RAM, macOS
    /// version and build, model id); nil: the chip is not a button.
    var copyText: String?
}

/// Wi-Fi link quality for the Network header meta (O3): never a network name.
struct WiFiLinkReading: Equatable {
    var rssiDBm: Int?
    var transmitRateMbps: Double?
    var channel: Int?
}

/// Experimental sensor readings for the machine tiles (O3); a tile exists only with a value.
struct TemperatureReadings: Equatable {
    var socCelsius: Double?
    var ssdCelsius: Double?
}

/// Whole-system power telemetry for the power-flow schematic (O3 Power tab).
struct SystemPowerReading: Equatable {
    /// Whole-system draw in watts.
    var systemWatts: Double?
    /// When the telemetry was read: it refreshes slowly, so the section says "updated hh:mm:ss".
    var updatedAt: Date?
}

/// One Bluetooth accessory for the Devices tab (O3): its KIND only ("AirPods", "Keyboard"),
/// never a user-assigned name, and one gauge per part (L / R / case, or none).
struct AccessoryReading: Equatable, Identifiable {
    struct Part: Equatable {
        /// "L", "R", "C", or nil for a device with one battery.
        var key: String?
        var percent: Double
    }
    let id: String
    var kind: String
    var parts: [Part]
}

/// All part B inputs together. `none` is what the app has today.
struct ExtraReadings: Equatable {
    var host: HostSummary?
    var wifi: WiFiLinkReading?
    var temperatures: TemperatureReadings?
    var systemPower: SystemPowerReading?
    /// Nil: accessories are not read at all (the section is absent); empty: read, none found.
    var accessories: [AccessoryReading]?

    static let none = ExtraReadings()
}
