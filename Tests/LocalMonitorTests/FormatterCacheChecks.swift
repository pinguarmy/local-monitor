import Foundation

// The cached clock formatter: same output as a formatter built per call, built once, and
// rebuilt after a locale or time zone change.

@MainActor
func runFormatterCacheChecks(_ check: (Bool, String) -> Void) {
    func freshTime(_ date: Date) -> String {
        DateFormatter.localizedString(from: date, dateStyle: .none, timeStyle: .medium)
    }
    let center = NotificationCenter()
    let cache = FormatterCache(notificationCenter: center)
    check(cache.buildCount == 0, "nothing is built before the first use")
    let dates = [Date(timeIntervalSince1970: 0), Date(timeIntervalSince1970: 1_700_000_000), Date(timeIntervalSince1970: 1_700_043_210), Date()]
    for date in dates {
        check(cache.mediumTime(date) == freshTime(date), "cached time formatting matches a fresh formatter")
    }
    check(cache.buildCount == 1, "one time formatter serves every call")

    // A locale or time zone change drops it; it is rebuilt on the next use.
    center.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
    check(cache.mediumTime(dates[1]) == freshTime(dates[1]) && cache.buildCount == 2, "a locale change rebuilds the formatter")
    center.post(name: .NSSystemTimeZoneDidChange, object: nil)
    check(cache.mediumTime(dates[2]) == freshTime(dates[2]) && cache.buildCount == 3, "a time zone change rebuilds the formatter")
    cache.invalidate()
    _ = cache.mediumTime(dates[0])
    _ = cache.mediumTime(dates[1])
    check(cache.buildCount == 4, "explicit invalidation rebuilds once")
    NotificationCenter.default.post(name: NSLocale.currentLocaleDidChangeNotification, object: nil)
    _ = cache.mediumTime(dates[3])
    check(cache.buildCount == 4, "a cache listens only to its own notification center")

    // The display helpers go through the shared cache.
    let before = FormatterCache.shared.buildCount
    check(MonitorFormat.clock(dates[1]) == freshTime(dates[1]), "MonitorFormat.clock is the medium time")
    for language in AppLanguage.allCases {
        L10n.language = language
        check(L10n.updated(MonitorFormat.clock(dates[1])).contains(freshTime(dates[1])), "updated caption (\(language.rawValue))")
    }
    for _ in 0..<50 { _ = MonitorFormat.clock(dates[0]) }
    check(FormatterCache.shared.buildCount - before <= 1, "repeated formatting does not build new formatters")
    L10n.language = .english
}
