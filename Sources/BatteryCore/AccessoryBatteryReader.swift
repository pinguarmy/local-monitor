import Foundation
import IOKit
import IOKit.ps
import Darwin

// EXPERIMENTAL: THIS FILE USES ONE UNDOCUMENTED SYSTEM FUNCTION.
//
// The battery levels of wireless accessories (AirPods, Magic Keyboard, Mouse and Trackpad)
// are kept by the system's power daemon, but the public IOPowerSources list contains only
// the Mac's own battery. The list with accessories comes from IOPSCopyPowerSourcesByType,
// which IOKit exports and no public header declares. It is resolved at run time with dlsym:
// there is no link-time dependency, and when a macOS release drops it this reader reports
// that it is unavailable and nothing else is affected. Its result is read with the public
// IOPowerSources functions. Bluetooth is not used and no permission is asked for.
//
// PRIVACY. An accessory's description contains its name, which usually includes the owner's
// first name, and identifiers that are stable across Macs. Only the fields in
// `AccessoryBatteryDecoder.allowedFields` are ever copied out of a description: what kind
// of thing it is, its name, its charge and whether it is charging. The name is shown (the
// app replaces it with the kind when names are hidden; `hidingNames()` drops it).
// "Accessory Identifier", "Group Identifier", serial numbers, addresses, vendor and product
// numbers are never copied, stored, logged or returned, and every other string is only ever
// compared with fixed words, never passed on.

/// What an accessory is, as far as the system's own category says. Never a product name.
public enum AccessoryKind: String, Codable, Sendable, CaseIterable {
    case headphones, chargingCase, keyboard, mouse, trackpad, gameController, speaker
    /// Something with a battery whose category this reader does not know.
    case accessory
}

/// Which earbud a part is.
public enum AccessorySide: String, Codable, Sendable {
    case left, right
}

/// One half of a pair that reports its halves separately (earbuds).
public struct AccessoryBatteryPart: Codable, Sendable, Equatable {
    public let side: AccessorySide
    /// Charge in percent, 0...100.
    public let percent: Int
    /// Nil when the accessory does not say.
    public let isCharging: Bool?

    public init(side: AccessorySide, percent: Int, isCharging: Bool? = nil) {
        self.side = side
        self.percent = percent
        self.isCharging = isCharging
    }
}

/// One battery the system knows about besides the Mac's own.
///
/// Earbuds and their case arrive as two entries (`headphones` with `parts`, and
/// `chargingCase`); the field that ties them together is an identifier and is not read, so
/// they are not joined here. They usually carry the same name, which the app joins them by.
public struct AccessoryBattery: Codable, Sendable, Equatable, Identifiable {
    /// Kind plus position among entries of that kind ("headphones-1"). Stable while the set
    /// of accessories does not change; it is not a device identifier.
    public let id: String
    public let kind: AccessoryKind
    /// Charge in percent, 0...100. For earbuds this is the system's combined figure (the
    /// lower of the two); nil when the accessory reports none.
    public let percent: Int?
    /// Nil when the accessory does not say.
    public let isCharging: Bool?
    /// Left and right for earbuds that report them; empty otherwise.
    public let parts: [AccessoryBatteryPart]
    /// The name the accessory carries ("Jordan's AirPods Pro"), cleaned: control characters
    /// removed, at most 64 characters. Nil when it has none, and after `hidingName()`.
    public let name: String?

    public init(id: String, kind: AccessoryKind, percent: Int? = nil, isCharging: Bool? = nil, parts: [AccessoryBatteryPart] = [],
                name: String? = nil) {
        self.id = id
        self.kind = kind
        self.percent = percent
        self.isCharging = isCharging
        self.parts = parts
        self.name = name
    }

    /// The same accessory without its name.
    public func hidingName() -> AccessoryBattery {
        AccessoryBattery(id: id, kind: kind, percent: percent, isCharging: isCharging, parts: parts)
    }
}

/// One reading of the accessory list.
public struct AccessoryBatterySnapshot: Codable, Sendable, Equatable {
    public let timestamp: Date
    /// False when this macOS does not offer the list (the function is gone or returned
    /// nothing). True with an empty `accessories` means: asked, and nothing is connected.
    public let isAvailable: Bool
    /// Ordered by kind, then in the system's order.
    public let accessories: [AccessoryBattery]
    public let limitations: [String]

    public init(timestamp: Date = Date(), isAvailable: Bool, accessories: [AccessoryBattery] = [], limitations: [String] = []) {
        self.timestamp = timestamp
        self.isAvailable = isAvailable
        self.accessories = accessories
        self.limitations = limitations
    }

    /// The same reading with every accessory's name removed.
    public func hidingNames() -> AccessoryBatterySnapshot {
        AccessoryBatterySnapshot(timestamp: timestamp, isAvailable: isAvailable,
                                 accessories: accessories.map { $0.hidingName() }, limitations: limitations)
    }
}

/// Reads the accessory list. See the warning at the top of this file.
///
/// Stateless, like `BatteryReader`: any thread, but keep it off the main thread (one round
/// trip to the power daemon: measured on an M2, 0.2 ms back to back and about 1 ms at a slow
/// cadence; the first call in a process about 5 ms). Levels change slowly: read when the view
/// appears and then every 30 to 60 seconds while it is visible.
public struct AccessoryBatteryReader: Sendable {
    public static let limitations: [String] = [
        "Experimental: accessory batteries come from IOPSCopyPowerSourcesByType, an undocumented IOKit function resolved at run time. It can stop working in any macOS release, in which case isAvailable is false.",
        "Only the kind of accessory, its name, its charge and its charging state are read. Identifiers are never read, so earbuds and their case are separate entries. --hide-names removes the names."
    ]

    public init() {}

    public func read() -> AccessoryBatterySnapshot {
        let timestamp = Date()
        guard let copy = AccessoryPowerSourceLibrary.copyByType,
              let blob = copy(AccessoryPowerSourceLibrary.accessorySources)?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else {
            return AccessoryBatterySnapshot(timestamp: timestamp, isAvailable: false, limitations: Self.limitations)
        }
        var sources: [[String: Any]] = []
        for item in list.prefix(64) {
            // The description is owned by `blob`. It is looked into by key only, so the values
            // of other fields (the name among them) are never converted or copied; nothing but
            // the allowed fields leaves this loop.
            guard let description = IOPSGetPowerSourceDescription(blob, item)?.takeUnretainedValue() as? NSDictionary else { continue }
            sources.append(AccessoryBatteryDecoder.allowed(description))
        }
        return AccessoryBatterySnapshot(timestamp: timestamp, isAvailable: true,
                                        accessories: AccessoryBatteryDecoder.decode(sources), limitations: Self.limitations)
    }
}

/// The one undocumented function, resolved at run time.
enum AccessoryPowerSourceLibrary {
    /// CFTypeRef IOPSCopyPowerSourcesByType(int type): a power-source blob for the public
    /// IOPSCopyPowerSourcesList and IOPSGetPowerSourceDescription, following the Copy rule.
    typealias CopyByType = @convention(c) (Int32) -> Unmanaged<CFTypeRef>?

    /// The type that selects accessories. Checked on macOS 27: 0 returned every source,
    /// 1 the internal battery only, 4 the accessories only.
    static let accessorySources: Int32 = 4
    static let path = "/System/Library/Frameworks/IOKit.framework/IOKit"
    static let symbolName = "IOPSCopyPowerSourcesByType"
    /// Resolved once per process. Nil when IOKit no longer exports the function.
    static let copyByType: CopyByType? = resolve()

    static func resolve(path: String = AccessoryPowerSourceLibrary.path,
                        lookup: (UnsafeMutableRawPointer, String) -> UnsafeMutableRawPointer? = { dlsym($0, $1) }) -> CopyByType? {
        // IOKit is already part of the process; this only looks the image up.
        guard let handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL), let address = lookup(handle, symbolName) else { return nil }
        return unsafeBitCast(address, to: CopyByType.self)
    }
}

/// Pure decoding of accessory descriptions, so the rules are tested with made-up dictionaries.
enum AccessoryBatteryDecoder {
    /// Every field that may be copied out of a description. Nothing else is looked at.
    static let allowedFields = [
        "Type", "Transport Type", "Is Present", "Accessory Category", "Part Identifier",
        "Current Capacity", "Max Capacity", "Is Charging", "Combined Parts", "Name"
    ]
    /// The most characters of a name that are kept.
    static let maximumNameLength = 64
    /// The fields kept from each entry of "Combined Parts".
    static let allowedPartFields = ["Part Identifier", "Current Capacity", "Max Capacity", "Is Charging"]

    /// A description reduced to the allowed fields, each looked up by its key. Strings are
    /// kept only when short (a category or part word, never free text), numbers only as numbers.
    static func allowed(_ description: NSDictionary) -> [String: Any] {
        var result = allowedValues(description, fields: allowedFields)
        if let parts = description["Combined Parts"] as? NSArray {
            var kept: [[String: Any]] = []
            for part in parts.prefix(8) {
                if let part = part as? NSDictionary { kept.append(allowedValues(part, fields: allowedPartFields)) }
            }
            result["Combined Parts"] = kept
        }
        return result
    }

    private static func allowedValues(_ dictionary: NSDictionary, fields: [String]) -> [String: Any] {
        var result: [String: Any] = [:]
        for field in fields where field != "Combined Parts" {
            if field == "Name" {
                // Free text the user chose: cleaned and kept as a name, never compared or parsed.
                if let name = cleanName(dictionary[field]) { result[field] = name }
                continue
            }
            if let text = dictionary[field] as? String {
                if text.count <= 32 { result[field] = text }
            } else if let number = dictionary[field] as? NSNumber {
                result[field] = number
            }
        }
        return result
    }

    /// A name as it may be shown: a string, control characters and line breaks turned into
    /// spaces, runs of white space collapsed, at most `maximumNameLength` characters.
    static func cleanName(_ value: Any?) -> String? {
        guard let text = value as? String else { return nil }
        var result = ""
        var pendingSpace = false
        var kept = 0
        for character in text.prefix(512) {
            let isControl = character.unicodeScalars.contains { $0.properties.generalCategory == .control }
            if character.isWhitespace || isControl {
                pendingSpace = !result.isEmpty
                continue
            }
            if pendingSpace {
                result.append(" ")
                kept += 1
                pendingSpace = false
            }
            guard kept < maximumNameLength else { break }
            result.append(character)
            kept += 1
        }
        let trimmed = result.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// One entry per present accessory source, ordered by kind and then as given.
    static func decode(_ sources: [[String: Any]]) -> [AccessoryBattery] {
        var entries: [(kind: AccessoryKind, percent: Int?, isCharging: Bool?, parts: [AccessoryBatteryPart], name: String?)] = []
        for source in sources {
            // The Mac's own battery and a UPS are not accessories, whatever list they arrive in.
            if let type = source["Type"] as? String, type == "InternalBattery" || type == "UPS" { continue }
            if (source["Transport Type"] as? String) == "Internal" { continue }
            if boolean(source["Is Present"]) == false { continue }
            var parts: [AccessoryBatteryPart] = []
            for part in source["Combined Parts"] as? [[String: Any]] ?? [] {
                guard let side = Self.side(part["Part Identifier"]), !parts.contains(where: { $0.side == side }),
                      let partPercent = Self.percent(current: part["Current Capacity"], maximum: part["Max Capacity"]) else { continue }
                parts.append(AccessoryBatteryPart(side: side, percent: partPercent, isCharging: boolean(part["Is Charging"])))
            }
            parts.sort { $0.side == .left && $1.side == .right }
            let percent = Self.percent(current: source["Current Capacity"], maximum: source["Max Capacity"])
            // An entry with no charge at all tells the user nothing.
            guard percent != nil || !parts.isEmpty else { continue }
            let kind = Self.kind(category: source["Accessory Category"] as? String, part: source["Part Identifier"] as? String, hasSides: !parts.isEmpty)
            entries.append((kind, percent, boolean(source["Is Charging"]), parts, cleanName(source["Name"])))
        }
        let order = AccessoryKind.allCases
        let sorted = entries.enumerated().sorted { first, second in
            let firstRank = order.firstIndex(of: first.element.kind) ?? order.count
            let secondRank = order.firstIndex(of: second.element.kind) ?? order.count
            return firstRank != secondRank ? firstRank < secondRank : first.offset < second.offset
        }
        var counts: [AccessoryKind: Int] = [:]
        return sorted.map { entry in
            let number = counts[entry.element.kind, default: 0] + 1
            counts[entry.element.kind] = number
            return AccessoryBattery(id: "\(entry.element.kind.rawValue)-\(number)", kind: entry.element.kind,
                                    percent: entry.element.percent, isCharging: entry.element.isCharging, parts: entry.element.parts,
                                    name: entry.element.name)
        }
    }

    /// The kind, from the system's category word. Seen on macOS 27 with AirPods: "Headset"
    /// for the earbuds and "Audio Battery Case" for their case. The other words are the
    /// obvious ones and were not available to verify; a category this does not recognise is
    /// `.accessory`, never a guess. Without a category, the part says whether it is a case
    /// or a pair of earbuds.
    static func kind(category: String?, part: String?, hasSides: Bool) -> AccessoryKind {
        let word = category?.lowercased() ?? ""
        if word.contains("case") { return .chargingCase }
        if word.contains("headset") || word.contains("headphone") || word.contains("earbud") || word.contains("earphone") { return .headphones }
        if word.contains("keyboard") { return .keyboard }
        if word.contains("mouse") { return .mouse }
        if word.contains("trackpad") { return .trackpad }
        if word.contains("game") { return .gameController }
        if word.contains("speaker") { return .speaker }
        guard word.isEmpty else { return .accessory }
        let partWord = part?.lowercased() ?? ""
        if partWord == "case" { return .chargingCase }
        if hasSides || partWord == "left" || partWord == "right" { return .headphones }
        return .accessory
    }

    static func side(_ value: Any?) -> AccessorySide? {
        switch (value as? String)?.lowercased() {
        case "left": return .left
        case "right": return .right
        default: return nil
        }
    }

    /// Accessories report charge as "Current Capacity" out of "Max Capacity", which is 100.
    /// Where the maximum is missing the current value is taken as the percentage it is
    /// defined to be; anything outside 0...100 is dropped.
    static func percent(current: Any?, maximum: Any?) -> Int? {
        guard let current = number(current), current >= 0 else { return nil }
        var percent = current
        if let maximum = number(maximum) {
            guard maximum > 0, current <= maximum else { return nil }
            percent = current / maximum * 100
        }
        return percent <= 100 ? Int(percent.rounded()) : nil
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        return double.isFinite ? double : nil
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber else { return nil }
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
        if number == 0 { return false }
        if number == 1 { return true }
        return nil
    }
}
