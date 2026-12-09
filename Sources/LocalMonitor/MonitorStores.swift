import Foundation
import Combine
import SystemCore
import DeviceCore

/// System tab data, published separately from the rest of the panel.
///
/// A system sample arrives every 2 s while the tab is shown. Only views that display system
/// data observe this object, so a sample re-evaluates the System tab and nothing else: not the
/// title, the tab picker, the other tabs or the "more" menu. `MonitorModel` owns the store and
/// is its only writer (sampling lifecycle, timers and the reader live there); views read it.
@MainActor
final class SystemStore: ObservableObject {
    /// The snapshot to display. The first snapshot of a sampling session may carry CPU usage
    /// and network rates over from the previous one (`SnapshotContinuity`); `history` never does.
    @Published private(set) var snapshot: SystemSnapshot?
    /// True while the System tab is being sampled on a timer.
    @Published private(set) var isSampling = false
    /// Recent traces for sparklines, as measured. Not `@Published` on its own: it only changes
    /// together with `snapshot` and is updated first, so an observer woken by `snapshot`
    /// always reads the matching history. Kept when the panel closes, bounded by its capacity.
    private(set) var history: SystemHistory
    /// False until the current sampling session has published its first snapshot.
    private var sessionHasSnapshot = false

    /// `initialSnapshot` seeds preview renders; it is displayed but not recorded in `history`.
    init(initialSnapshot: SystemSnapshot? = nil, historyCapacity: Int = SystemHistory.defaultCapacity) {
        snapshot = initialSnapshot
        history = SystemHistory(capacity: historyCapacity)
    }

    /// Sampling started or stopped. Every start begins a new session, whose first snapshot
    /// has no CPU or network deltas of its own.
    func setSampling(_ sampling: Bool) {
        if sampling { sessionHasSnapshot = false }
        // Assigning an unchanged value would still notify every observer.
        if isSampling != sampling { isSampling = sampling }
    }

    /// Records a measured sample and publishes it; called for every sample of a session.
    func publish(_ measured: SystemSnapshot) {
        history.append(measured)
        let isFirstOfSession = !sessionHasSnapshot
        sessionHasSnapshot = true
        snapshot = isFirstOfSession ? SnapshotContinuity.carryingForward(measured, from: snapshot) : measured
    }
}

/// Devices tab data: the latest device read and whether a read is showing progress. Observed
/// by the Devices tab, the Refresh button and the scroll position rule only.
@MainActor
final class DeviceStore: ObservableObject {
    @Published private(set) var snapshot: DeviceSnapshot?
    /// Progress for the current read ("Reading…", Refresh disabled). Only manual refresh and
    /// the very first read show it; tab-open and timer reads are silent.
    @Published private(set) var showsProgress = false

    /// `initialSnapshot` seeds preview renders without starting a read.
    init(initialSnapshot: DeviceSnapshot? = nil) {
        snapshot = initialSnapshot
    }

    func setShowsProgress(_ shows: Bool) {
        if showsProgress != shows { showsProgress = shows }
    }

    /// A read finished: publishes its result and ends any progress display.
    func publish(_ result: DeviceSnapshot) {
        snapshot = result
        setShowsProgress(false)
    }
}
