import Foundation

/// The time formatter the panel uses for "updated 14:32:08", created once and reused.
///
/// `DateFormatter.localizedString(from:dateStyle:timeStyle:)` builds a formatter per call,
/// which costs far more than the formatting itself. The time follows the user's locale
/// (12/24-hour time), so the cached instance is dropped whenever the locale or the time zone
/// changes and rebuilt on the next use.
///
/// A formatter is not thread-safe; a lock makes the cache usable from any thread, so
/// the pure display rules that call it need no actor isolation.
final class FormatterCache: @unchecked Sendable {
    static let shared = FormatterCache()

    private let lock = NSLock()
    private var timeFormatter: DateFormatter?
    private var shortTimeFormatter: DateFormatter?
    private var builds = 0
    private let center: NotificationCenter
    private var observers: [NSObjectProtocol] = []

    /// `center` is where locale and time zone changes are announced; tests pass their own.
    init(notificationCenter center: NotificationCenter = .default) {
        self.center = center
        let changes: [Notification.Name] = [NSLocale.currentLocaleDidChangeNotification, .NSSystemTimeZoneDidChange]
        for name in changes {
            observers.append(center.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.invalidate()
            })
        }
    }

    deinit {
        for observer in observers { center.removeObserver(observer) }
    }

    /// Formatters created so far (tests): stays put while the cache is reused.
    var buildCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return builds
    }

    /// Drops the cached formatter; the next call rebuilds it for the current locale.
    func invalidate() {
        lock.lock()
        timeFormatter = nil
        shortTimeFormatter = nil
        lock.unlock()
    }

    /// Time of day with seconds in the user's locale ("14:32:08"), like
    /// `DateFormatter.localizedString(from:dateStyle:timeStyle:)` with `.none` / `.medium`.
    func mediumTime(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        let formatter: DateFormatter
        if let cached = timeFormatter {
            formatter = cached
        } else {
            formatter = DateFormatter()
            formatter.dateStyle = .none
            formatter.timeStyle = .medium
            timeFormatter = formatter
            builds += 1
        }
        return formatter.string(from: date)
    }

    /// Time of day without seconds ("14:32"): the minute buckets of the 24-hour charts.
    func shortTime(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        let formatter: DateFormatter
        if let cached = shortTimeFormatter {
            formatter = cached
        } else {
            formatter = DateFormatter()
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            shortTimeFormatter = formatter
            builds += 1
        }
        return formatter.string(from: date)
    }
}
