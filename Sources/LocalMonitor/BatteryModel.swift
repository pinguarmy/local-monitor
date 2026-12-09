import Foundation
import Combine
import BatteryCore

/// Carries the injected read closure to the model's serial queue. The closure itself is not
/// `Sendable`; after `init` it is only ever called from one place at a time (the queue, or the
/// main actor when the model has no queue).
private final class BatteryReadBox: @unchecked Sendable {
    let read: () -> BatterySnapshot
    init(_ read: @escaping () -> BatterySnapshot) { self.read = read }
}

/// Mac battery state. AppDelegate refreshes it on power events, wake, panel open and manual
/// refresh; MonitorModel also refreshes it on a timer while the Battery tab is visible
/// (`SamplingPolicy.batteryInterval`).
///
/// A battery read is two IOKit round trips (power sources and the battery registry entry), so
/// the app's model reads on a utility queue and publishes the result on the main actor:
/// `refresh()` returns at once and a click on the menu bar item never waits for IOKit. Only
/// the first read, in `init`, is synchronous: the status item and the menu bar default need a
/// value before the first frame. Without `readsInBackground` (previews, tests) every read is
/// synchronous on the main actor.
@MainActor
final class BatteryModel: ObservableObject {
    @Published private(set) var snapshot: BatterySnapshot
    private let reader: BatteryReadBox
    private let queue: DispatchQueue?
    /// Reads issued so far, counted when they are requested (the initial read is the first).
    private(set) var readCount = 1
    /// At most one background read runs at a time.
    private var inFlight = false
    /// A refresh was requested during a read; one more read follows it, so the published value
    /// is never older than the latest request.
    private var refreshPending = false

    init(read: @escaping () -> BatterySnapshot = { BatteryReader().read() }, readsInBackground: Bool = false) {
        reader = BatteryReadBox(read)
        queue = readsInBackground ? DispatchQueue(label: "local.monitor.battery", qos: .utility) : nil
        snapshot = read()
    }

    /// True while a background read is running or queued.
    var isRefreshing: Bool { inFlight }

    /// Re-reads the battery. With background reads the new snapshot is published a moment
    /// later; requests made while a read is running are folded into one follow-up read.
    func refresh() {
        guard let queue else {
            readCount += 1
            snapshot = reader.read()
            return
        }
        guard !inFlight else {
            refreshPending = true
            return
        }
        inFlight = true
        readCount += 1
        queue.async { [reader, weak self] in
            let result = reader.read()
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.inFlight = false
                    self.snapshot = result
                    if self.refreshPending {
                        self.refreshPending = false
                        self.refresh()
                    }
                }
            }
        }
    }

    var status: String { BatteryPresentation.status(snapshot) }
    /// Kept for the smoke-test marker; "—" when no percentage was read.
    var percentage: String { BatteryPresentation.percentage(snapshot) ?? "—" }
}
