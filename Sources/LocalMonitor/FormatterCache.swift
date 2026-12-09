import Foundation

/// The two Foundation formatters the panel uses on every sample, created once and reused.
///
/// `ByteCountFormatter()` and `DateFormatter.localizedString(from:dateStyle:timeStyle:)` build
/// a formatter per call, which costs far more than the formatting itself; the System tab asks
/// for about ten byte counts every 2 s. Both follow the user's locale (decimal separator, unit
/// names, 12/24-hour time), so the cached instances are dropped whenever the locale or the
/// time zone changes and rebuilt on the next use.
///
/// Formatter objects are not thread-safe; a lock makes the cache usable from any thread, so
/// the pure display rules that call it need no actor isolation.
final class FormatterCache: @unchecked Sendable {
    static let shared = FormatterCache()

    private let lock = NSLock()
    private var byteFormatter: ByteCountFormatter?
    private var timeFormatter: DateFormatter?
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

    /// Drops the cached formatters; the next call rebuilds them for the current locale.
    func invalidate() {
        lock.lock()
        byteFormatter = nil
        timeFormatter = nil
        lock.unlock()
    }

    /// Binary byte count ("8 GB", "512 MB"), always numeric.
    func byteCount(_ bytes: Int64) -> String {
        lock.lock()
        defer { lock.unlock() }
        let formatter: ByteCountFormatter
        if let cached = byteFormatter {
            formatter = cached
        } else {
            formatter = ByteCountFormatter()
            formatter.countStyle = .binary
            formatter.allowsNonnumericFormatting = false
            byteFormatter = formatter
            builds += 1
        }
        return formatter.string(fromByteCount: bytes)
    }

    /// Short time of day in the user's locale, like
    /// `DateFormatter.localizedString(from:dateStyle:timeStyle:)` with `.none` / `.short`.
    func shortTime(_ date: Date) -> String {
        lock.lock()
        defer { lock.unlock() }
        let formatter: DateFormatter
        if let cached = timeFormatter {
            formatter = cached
        } else {
            formatter = DateFormatter()
            formatter.dateStyle = .none
            formatter.timeStyle = .short
            timeFormatter = formatter
            builds += 1
        }
        return formatter.string(from: date)
    }
}
