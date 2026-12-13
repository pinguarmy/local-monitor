import Foundation

/// Number formatting of the page models, on top of `DSFormat` (which formats what the
/// components draw). Digits and units read the same in both languages, except the units of a
/// duration, which are words (`L10n`); a value that is not a finite number has no text, so the
/// caller leaves its element out.
enum MonitorFormat {
    static func integerPercent(_ value: Int) -> String {
        "\(value)%"
    }

    /// "62" without the unit, for a readout whose "%" is drawn apart.
    static func wholeNumber(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        return String(format: "%.0f", value)
    }

    /// "89.4%": a ratio that keeps its decimal.
    static func percentOneDecimal(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        return String(format: "%.1f%%", value)
    }

    static func loadAverage(_ value: Double) -> String? {
        guard value.isFinite, value >= 0 else { return nil }
        return String(format: "%.2f", value)
    }

    /// "31.4"; the unit (°C) is drawn apart.
    static func oneDecimal(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        return String(format: "%.1f", value)
    }

    /// "12.48": volts.
    static func twoDecimals(_ value: Double) -> String? {
        guard value.isFinite else { return nil }
        return String(format: "%.2f", value)
    }

    /// "4,563" or "+1,490": thousands grouped with a comma in both languages.
    static func grouped(_ value: Int, signed: Bool = false) -> String {
        let digits = String(abs(value))
        var result = ""
        for (offset, character) in digits.enumerated() {
            if offset > 0, (digits.count - offset) % 3 == 0 { result.append(",") }
            result.append(character)
        }
        if value < 0 { return DSStrings.minus + result }
        return signed && value > 0 ? "+" + result : result
    }

    /// Installed memory as macOS states it: "8 GB", "16 GB", "1.5 GB".
    static func installedMemory(_ bytes: UInt64) -> String {
        let gigabytes = Double(bytes) / 1_073_741_824
        let rounded = (gigabytes * 10).rounded() / 10
        let number = rounded == rounded.rounded() ? String(format: "%.0f", rounded) : String(format: "%.1f", rounded)
        return "\(number) GB"
    }

    /// "−52": a signed whole number with a true minus sign.
    static func signedInteger(_ value: Int) -> String {
        value < 0 ? DSStrings.minus + String(-value) : String(value)
    }

    /// Volume sizes in decimal gigabytes (10^9 bytes), the unit Finder and `df -H` use:
    /// "245", "9.5", "2,000". The used part counts what `df` counts, so it can read a little
    /// above Finder's, which also subtracts purgeable space.
    static func diskGigabytes(_ bytes: UInt64) -> String {
        let value = Double(bytes) / 1_000_000_000
        return value >= 99.5 ? grouped(Int(value.rounded())) : String(format: "%.1f", value)
    }

    /// "1.21 GB": a byte count with its unit (three significant digits from gigabytes up).
    static func bytes(_ value: Double) -> String? {
        DSFormat.memory(value)?.spaced
    }

    /// "2.41 MB/s".
    static func rate(_ bytesPerSecond: Double) -> String? {
        DSFormat.rate(bytesPerSecond)?.spaced
    }

    /// A disk rate for a half-column cell, in decimal units like the volume sizes beside it
    /// (and Finder): one decimal below 10 ("3.1 MB/s"), whole numbers from 10 up ("66 KB/s",
    /// "184 KB/s"), so a value never needs more than eight characters.
    static func cellRate(_ bytesPerSecond: Double) -> String? {
        guard bytesPerSecond.isFinite, bytesPerSecond >= 0 else { return nil }
        let units = ["B/s", "KB/s", "MB/s", "GB/s", "TB/s"]
        var value = bytesPerSecond
        var index = 0
        while index < units.count - 1, value >= 999.5 {
            value /= 1000
            index += 1
        }
        let number = index > 0 && value < 9.95 ? String(format: "%.1f", value) : String(format: "%.0f", value)
        return number + " " + units[index]
    }

    /// "14:32:08" in the user's 24-hour or 12-hour style.
    static func clock(_ date: Date) -> String {
        FormatterCache.shared.mediumTime(date)
    }

    /// "14:32" in the user's 24-hour or 12-hour style.
    static func shortClock(_ date: Date) -> String {
        FormatterCache.shared.shortTime(date)
    }

    /// "48 min", "12 h 34 min", "2 h" ("48 分钟", "12 小时 34 分钟"): a duration in minutes, in
    /// words, so it never reads as a time of day; nil when there is none.
    static func duration(minutes: Int) -> String? {
        guard minutes > 0 else { return nil }
        let hours = minutes / 60
        let rest = minutes % 60
        if hours == 0 { return L10n.windowMinutes(rest) }
        return rest == 0 ? L10n.windowHours(hours) : L10n.windowHours(hours) + " " + L10n.windowMinutes(rest)
    }

    /// Uptime as tile parts: "3" "d " "04" "h " "12" "m", in Chinese "3" "天" "04" "时" "12" "分"
    /// (days only when there are any; see `L10n.uptimeShowsMinutes` for the minutes).
    static func uptimeParts(_ seconds: Double) -> [DSReadingPart]? {
        guard seconds.isFinite, seconds >= 0, let total = Int(exactly: seconds.rounded(.towardZero)) else { return nil }
        let days = total / 86400
        let hours = (total % 86400) / 3600
        let minutes = (total % 3600) / 60
        var parts: [DSReadingPart] = []
        if days > 0 {
            parts += [DSReadingPart(text: "\(days)"), DSReadingPart(text: L10n.uptimeDays, isUnit: true),
                      DSReadingPart(text: String(format: "%02d", hours))]
        } else {
            parts.append(DSReadingPart(text: "\(hours)"))
        }
        parts.append(DSReadingPart(text: L10n.uptimeHours, isUnit: true))
        guard L10n.uptimeShowsMinutes(days: days) else { return parts }
        parts += [DSReadingPart(text: String(format: "%02d", minutes)), DSReadingPart(text: L10n.uptimeMinutes, isUnit: true)]
        return parts
    }

    /// "2 min", "5 min", "1 h": the time a chart window spans, in whole minutes below 90
    /// minutes and whole hours from there. nil for a span that is not positive.
    static func window(seconds: TimeInterval) -> String? {
        guard seconds.isFinite, seconds > 0 else { return nil }
        let minutes = max(1, Int((seconds / 60).rounded()))
        if minutes < 90 { return L10n.windowMinutes(minutes) }
        return L10n.windowHours(max(2, Int((seconds / 3600).rounded())))
    }
}
