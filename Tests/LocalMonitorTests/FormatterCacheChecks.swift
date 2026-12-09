import Foundation

// The cached byte-count and time formatters: same output as a formatter built per call, built
// once, and rebuilt after a locale or time zone change.

@MainActor
func runFormatterCacheChecks(_ check: (Bool, String) -> Void) {
    func freshBytes(_ value: Int64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .binary
        formatter.allowsNonnumericFormatting = false
        return formatter.string(fromByteCount: value)
    }
    func freshTime(_ date: Date) -> String {
        DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .short)
    }
    let gib: Int64 = 1024 * 1024 * 1024
    let center = NotificationCenter()
    let cache = FormatterCache(notificationCenter: center)
    check(cache.buildCount == 0, "nothing is built before the first use")
    let byteCounts: [Int64] = [0, 1, 1023, 1024, 1536 * 1024, 8 * gib, 460 * gib, Int64.max]
    for value in byteCounts {
        check(cache.byteCount(value) == freshBytes(value), "cached byte formatting matches a fresh formatter at \(value)")
    }
    check(cache.buildCount == 1, "one byte formatter serves every call")
    let dates = [Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 1_700_000_000), Date(timeIntervalSince1970: 1_700_043_210), Date()]
    for date in dates {
        check(cache.shortTime(date) == freshTime(date), "cached time formatting matches a fresh formatter")
    }
    check(cache.buildCount == 2, "one time formatter serves every call")

    // A locale or time zone change drops both; they are rebuilt on the next use.
    center.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
    check(cache.shortTime(dates[1]) == freshTime(dates[1]) && cache.byteCount(gib) == freshBytes(gib) && cache.buildCount == 4,
          "a locale change rebuilds both formatters")
    center.post(name: .NSSystemTimeZoneDidChange, object: nil)
    check(cache.shortTime(dates[2]) == freshTime(dates[2]) && cache.buildCount == 5, "a time zone change rebuilds the time formatter")
    cache.invalidate()
    _ = cache.byteCount(1)
    _ = cache.byteCount(2)
    check(cache.buildCount == 6, "explicit invalidation rebuilds once")
    NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
    _ = cache.byteCount(3)
    check(cache.buildCount == 6, "a cache listens only to its own notification center")

    // The display helpers go through the shared cache and keep their output.
    let before = FormatterCache.shared.buildCount
    check(MonitorFormat.bytes(UInt64(8 * gib)) == freshBytes(8 * gib) && MonitorFormat.bytes(UInt64.max) == freshBytes(Int64.max),
          "MonitorFormat.bytes output is unchanged")
    L10n.language = .english
    check(MonitorFormat.bytesPerSecond(1_250_000) == freshBytes(1_250_000) + "/s"
            && MonitorFormat.bytesPerSecond(-5) == freshBytes(0) + "/s"
            && MonitorFormat.bytesPerSecond(Double.nan) == freshBytes(0) + "/s", "bytesPerSecond output is unchanged")
    check(L10n.updated(at: dates[1]) == "Updated " + freshTime(dates[1]), "en updated caption uses the short time")
    L10n.language = .simplifiedChinese
    check(L10n.updated(at: dates[1]) == "更新于 " + freshTime(dates[1]), "zh updated caption uses the short time")
    for _ in 0..<50 {
        _ = MonitorFormat.bytes(123_456_789)
        _ = L10n.updated(at: dates[0])
    }
    check(FormatterCache.shared.buildCount - before <= 2, "repeated formatting does not build new formatters")
    L10n.language = .english
}
