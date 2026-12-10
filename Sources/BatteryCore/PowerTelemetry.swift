import Foundation
import CoreFoundation

/// Power of the whole Mac as its battery driver measures it. Apple Silicon portables publish
/// it; where the driver does not (desktop Macs, and probably Intel), there is no value.
///
/// It answers what `BatterySnapshot.powerWatts` cannot: how much the Mac is drawing in total,
/// and how much of that comes from the adapter. A Mac on AC power is not always fed by the
/// adapter alone: `adapterInputWatts` near zero with a negative `batteryWatts` means the
/// battery is carrying the load although a charger is attached.
///
/// NOT a live reading. The driver refreshes these values together, at its own pace: every
/// 13 to 60 seconds on the Mac this was measured on, and no faster under load. Reading more
/// often returns the same numbers; `updatedAt` says how old they are. Show them as a slow
/// value, not as a per-second graph.
///
/// The three power values were checked against each other on real samples: system load =
/// adapter input - battery power, to the milliwatt, and adapter input = input voltage x
/// input current within rounding. They were not compared with an external meter.
public struct SystemPowerTelemetry: Codable, Sendable, Equatable {
    /// What the whole Mac consumes, in watts (the driver's SystemLoad, milliwatts / 1000).
    public let systemLoadWatts: Double?
    /// What the power adapter delivers to the Mac, in watts (SystemPowerIn). 0 on battery
    /// power. This is measured power, not the adapter's rating (`BatterySnapshot.adapterWatts`).
    public let adapterInputWatts: Double?
    /// Power into the battery, in watts (BatteryPower): positive while it charges, negative
    /// while it supplies the Mac, 0 when it is full and idle.
    public let batteryWatts: Double?
    /// Voltage at the power input, in volts (SystemVoltageIn). 0 with nothing attached.
    public let adapterInputVoltageVolts: Double?
    /// Current at the power input, in milliamperes (SystemCurrentIn).
    public let adapterInputCurrentMA: Double?
    /// When the driver last refreshed its values (its UpdateTime). Nil when it does not say.
    public let updatedAt: Date?

    public init(systemLoadWatts: Double? = nil, adapterInputWatts: Double? = nil, batteryWatts: Double? = nil,
                adapterInputVoltageVolts: Double? = nil, adapterInputCurrentMA: Double? = nil, updatedAt: Date? = nil) {
        self.systemLoadWatts = systemLoadWatts
        self.adapterInputWatts = adapterInputWatts
        self.batteryWatts = batteryWatts
        self.adapterInputVoltageVolts = adapterInputVoltageVolts
        self.adapterInputCurrentMA = adapterInputCurrentMA
        self.updatedAt = updatedAt
    }
}

/// Pure decoding of the allowlisted fields of AppleSmartBattery's "PowerTelemetryData".
enum PowerTelemetryDecoder {
    /// The only fields the reader copies out of the container. All are plain measurements.
    /// The container's other fields are running totals and counters, and one
    /// (AdapterEfficiencyLoss) whose sign and meaning could not be established from the data:
    /// on one Mac on one 30 W adapter it read from -132 to +104 mW, negative at 0.7 to 4.3 W
    /// of input, zero or positive at 7.5 to 10.6 W. None of them is copied.
    static let fields = ["SystemLoad", "SystemPowerIn", "BatteryPower", "SystemVoltageIn", "SystemCurrentIn"]
    /// Where the reader puts the driver's top-level UpdateTime (seconds since 1970).
    static let updateTimeKey = "UpdateTime"

    /// Nil when none of the three power values is present and in range: no telemetry, not a
    /// row of zeros. A value outside its range is dropped on its own.
    static func decode(_ telemetry: [String: Any], now: Date) -> SystemPowerTelemetry? {
        // The driver publishes milliwatts, millivolts and milliamperes as integers.
        let load = integer(telemetry["SystemLoad"], in: 0...1_000_000)
        let input = integer(telemetry["SystemPowerIn"], in: 0...1_000_000)
        let battery = integer(telemetry["BatteryPower"], in: -1_000_000...1_000_000)
        guard load != nil || input != nil || battery != nil else { return nil }
        // USB Power Delivery ends at 48 V and 5 A; the ranges leave room above that.
        let voltage = integer(telemetry["SystemVoltageIn"], in: 0...60_000)
        let current = integer(telemetry["SystemCurrentIn"], in: 0...20_000)
        var updated: Date?
        // 978307200 = 2001-01-01. A time in the future (beyond a minute of clock slack) is not believed.
        if let seconds = integer(telemetry[updateTimeKey], in: 978_307_200...8_000_000_000) {
            let date = Date(timeIntervalSince1970: Double(seconds))
            if date <= now.addingTimeInterval(60) { updated = date }
        }
        return SystemPowerTelemetry(
            systemLoadWatts: load.map { Double($0) / 1000 }, adapterInputWatts: input.map { Double($0) / 1000 },
            batteryWatts: battery.map { Double($0) / 1000 }, adapterInputVoltageVolts: voltage.map { Double($0) / 1000 },
            adapterInputCurrentMA: current.map { Double($0) }, updatedAt: updated)
    }

    /// An integer NSNumber within `range`. The registry stores signed values as 64-bit
    /// patterns that tools print unsigned (18446744073709542576 for -9040); `int64Value`
    /// reads the pattern back as the signed number it is. Booleans and fractions are not
    /// measurements and are rejected.
    private static func integer(_ value: Any?, in range: ClosedRange<Int64>) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), !CFNumberIsFloatType(number as CFNumber) else { return nil }
        let signed = number.int64Value
        return range.contains(signed) ? signed : nil
    }
}
