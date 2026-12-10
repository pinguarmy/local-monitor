import Foundation
import Combine
import SystemCore
import BatteryCore
import DeviceCore

// Each kind of data the panel shows lives in its own observable store, so a new sample
// re-evaluates only the views that draw it. `MonitorModel` owns the stores and is their only
// writer (timers and readers live there); views read them.

/// System sampling: the latest snapshot and the in-memory history of the System and Memory
/// tabs (`RecordedHistory`, up to 24 hours) with the chart windows built from it.
@MainActor
final class SystemStore: ObservableObject {
    /// The latest snapshot, exactly as the reader returned it.
    @Published private(set) var snapshot: SystemSnapshot?
    /// Delta values (CPU, per-core, network, disk, memory activity) to show where `snapshot` has
    /// none yet: set for the first
    /// snapshot of a sampling session, from what was on screen before (`SnapshotContinuity`),
    /// and empty for every later one. Not `@Published` on its own: it only changes together
    /// with `snapshot` and is written first. `history` never contains carried values.
    private(set) var carried = DeltaValues.none
    /// True while the System or Memory tab is being sampled on a timer.
    @Published private(set) var isSampling = false
    /// The same flag in an object of its own, for a view that needs only it (the header's
    /// live state), so it is not re-evaluated by every sample.
    let sampling = SamplingFlag()
    /// Everything recorded, as measured. Not `@Published` on its own: it only changes together
    /// with `snapshot` and is updated first, so an observer woken by `snapshot` always reads
    /// the matching history (`showRecorded` is the one change without a snapshot, and says so
    /// itself). Kept when the panel closes, bounded by its tiers.
    private(set) var recorded: RecordedHistory
    /// False until the current sampling session has published its first snapshot.
    private var sessionHasSnapshot = false
    /// The chart window last built, for the range and sampling interval it was built for.
    private var windowCache: (revision: Int, range: ChartRange, interval: TimeInterval, history: SystemHistory)?

    /// `initialSnapshot` seeds preview renders; it is displayed but not recorded in `history`.
    /// `initialHistory` / `initialRecorded` seed the traces of a preview. `historyCapacity`
    /// is the fine tier's (the checks use small ones).
    init(initialSnapshot: SystemSnapshot? = nil, initialHistory: SystemHistory? = nil,
         initialRecorded: RecordedHistory? = nil, historyCapacity: Int = RecordedHistory.fineCapacity) {
        snapshot = initialSnapshot
        recorded = initialRecorded ?? initialHistory.map { RecordedHistory($0, fineCapacity: historyCapacity) }
            ?? RecordedHistory(fineCapacity: historyCapacity)
    }

    /// The 2-minute window at the current sampling interval: what the charts showed before
    /// they had ranges.
    var history: SystemHistory { window(.twoMinutes) }

    /// The samples a chart of `range` draws (`RecordedHistory.window`), built once per
    /// recorded change, range and sampling interval.
    /// One window is kept: a 24-hour window is about 280 KB of samples, and only the selected
    /// range is drawn.
    func window(_ range: ChartRange, interval: TimeInterval = SamplingPolicy.systemSampleInterval) -> SystemHistory {
        if let cache = windowCache, cache.revision == recorded.revision, cache.range == range, cache.interval == interval {
            return cache.history
        }
        let history = recorded.window(range, interval: interval)
        windowCache = (recorded.revision, range, interval, history)
        return history
    }

    /// The heat strip's per-core window for `range` (`RecordedHistory.coreWindow`): the chart
    /// window itself at 2 minutes and at 10 minutes, the 10-minute window otherwise.
    func coreWindow(_ range: ChartRange, interval: TimeInterval = SamplingPolicy.systemSampleInterval) -> SystemHistory {
        range == .twoMinutes || range == .tenMinutes
            ? window(range, interval: interval) : recorded.coreWindow(range, interval: interval)
    }

    /// Sampling started or stopped. Every start begins a new session, whose first snapshot
    /// has no CPU or network deltas of its own.
    func setSampling(_ sampling: Bool) {
        if sampling { sessionHasSnapshot = false }
        // Assigning an unchanged value would still notify every observer.
        if isSampling != sampling { isSampling = sampling }
        self.sampling.set(sampling)
    }

    /// Records a measured sample and publishes it unchanged; called for every sample of a
    /// session while the recorder is off. Only the first one gets carried values next to it,
    /// and a gap in the history before it when an earlier session left samples there.
    func publish(_ measured: SystemSnapshot) {
        let isFirstOfSession = !sessionHasSnapshot
        recorded.append(RecordedPoint(measured), startsSession: isFirstOfSession)
        finishPublishing(measured, isFirstOfSession: isFirstOfSession)
    }

    /// Publishes a sample the recorder has already recorded, with its history as of that
    /// sample (`SystemRecorder.readForPanel`).
    func publish(_ measured: SystemSnapshot, recorded: RecordedHistory) {
        self.recorded = recorded
        finishPublishing(measured, isFirstOfSession: !sessionHasSnapshot)
    }

    /// Shows the recorder's history without a new snapshot: the panel opens on the charts as
    /// recorded, before its first read is back.
    func showRecorded(_ recorded: RecordedHistory) {
        objectWillChange.send()
        self.recorded = recorded
    }

    private func finishPublishing(_ measured: SystemSnapshot, isFirstOfSession: Bool) {
        sessionHasSnapshot = true
        carried = isFirstOfSession
            ? SnapshotContinuity.carried(for: measured,
                                         previouslyDisplayed: SnapshotContinuity.displayed(snapshot, carried: carried))
            : .none
        snapshot = measured
    }
}

/// Whether the System or Memory tab is sampled (`SystemStore.sampling`).
@MainActor
final class SamplingFlag: ObservableObject {
    @Published private(set) var isOn = false

    func set(_ on: Bool) {
        if on != isOn { isOn = on }
    }
}

/// The process list (Memory tab, and the System tab's "Top" lines) and what reading it cost.
@MainActor
final class ProcessStore: ObservableObject {
    @Published private(set) var snapshot: ProcessSnapshot?
    /// Sweep cost, measured on the process queue around each `ProcessReader.read`.
    private(set) var cost = ProcessSweepCost()
    /// Counts published snapshots, so a page can keep what it built from one snapshot until
    /// the next arrives instead of comparing snapshots of a few hundred processes.
    private(set) var revision = 0
    /// CPU per group id as shown before, for a snapshot that has none yet: the first sweep of
    /// a session is the reader's baseline, and without these the CPU column, the CPU sort and
    /// the System tab's CPU "Top" line would vanish on every open until the settled read a
    /// second later (`SnapshotContinuity` does the same for the system values). Empty for
    /// every other snapshot; never recorded anywhere.
    private(set) var carriedCPU: [String: Double] = [:]

    init(initialSnapshot: ProcessSnapshot? = nil) {
        snapshot = initialSnapshot
    }

    func publish(_ snapshot: ProcessSnapshot, milliseconds: Double) {
        cost.record(milliseconds)
        carriedCPU = Self.carriedCPU(for: snapshot, previous: self.snapshot, previouslyCarried: carriedCPU)
        revision += 1
        self.snapshot = snapshot
    }

    /// What to carry under `snapshot`: the CPU shown before for each group, when no group of
    /// `snapshot` has a CPU value of its own (a baseline sweep); nothing otherwise.
    nonisolated static func carriedCPU(for snapshot: ProcessSnapshot, previous: ProcessSnapshot?,
                                       previouslyCarried: [String: Double]) -> [String: Double] {
        guard let previous, !snapshot.groups.contains(where: { $0.cpuPercent != nil }) else { return [:] }
        var carried: [String: Double] = [:]
        for group in previous.groups {
            if let cpu = group.cpuPercent ?? previouslyCarried[group.id], cpu.isFinite { carried[group.id] = cpu }
        }
        return carried
    }
}

/// Running statistics of the process sweep, for the bench line.
struct ProcessSweepCost: Equatable {
    private(set) var reads = 0
    private(set) var totalMilliseconds: Double = 0
    private(set) var maximumMilliseconds: Double = 0

    var meanMilliseconds: Double { reads > 0 ? totalMilliseconds / Double(reads) : 0 }

    mutating func record(_ milliseconds: Double) {
        guard milliseconds.isFinite, milliseconds >= 0 else { return }
        reads += 1
        totalMilliseconds += milliseconds
        maximumMilliseconds = max(maximumMilliseconds, milliseconds)
    }
}

/// Devices tab data: the latest device read and whether a read is showing progress.
@MainActor
final class DeviceStore: ObservableObject {
    @Published private(set) var snapshot: DeviceSnapshot?
    /// Progress for the current read ("Reading…"). Only manual refresh and the very first read
    /// show it; reads after an attach, a detach or the slow timer are silent.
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

/// The signed battery power history of the Power tab: one sample per battery read taken while
/// the tab is visible (every 5 s, 10 s in Low Power Mode), in memory only.
@MainActor
final class PowerStore: ObservableObject {
    nonisolated static let capacity = 60
    @Published private(set) var history: MetricHistory
    private var sessionHasSample = false

    init(initialHistory: MetricHistory? = nil) {
        history = initialHistory ?? MetricHistory(capacity: Self.capacity)
    }

    /// A new session of battery reads starts: its first sample is preceded by a gap.
    func beginSession() { sessionHasSample = false }

    /// Records a battery read of the session. A read taken less than `minimumSpacing` after the
    /// session's previous sample is not recorded: opening the tab, ⌘R and power events add
    /// reads between the timer's, and a sample milliseconds after another would make the
    /// trace's spacing uneven (the chart places samples by position, one interval apart).
    func record(_ snapshot: BatterySnapshot, minimumSpacing: TimeInterval = 0) {
        guard snapshot.availability == .present else { return }
        if sessionHasSample, let last = history.last,
           snapshot.timestamp.timeIntervalSince(last.timestamp) < minimumSpacing { return }
        var next = history
        if !sessionHasSample, !next.isEmpty { next.record(nil, at: snapshot.timestamp) }
        sessionHasSample = true
        next.record(snapshot.powerWatts, at: snapshot.timestamp)
        history = next
    }
}

/// Readings from the part B readers (see `ExtraReadings`), written by `ExtrasSampler` and by
/// `MonitorModel` (whole-Mac power, from the battery snapshot).
@MainActor
final class ExtrasStore: ObservableObject {
    @Published private(set) var readings: ExtraReadings

    init(readings: ExtraReadings = .none) {
        self.readings = readings
    }

    func publish(_ readings: ExtraReadings) {
        if readings != self.readings { self.readings = readings }
    }

    /// Changes some fields and publishes only when that changed anything.
    func update(_ change: (inout ExtraReadings) -> Void) {
        var next = readings
        change(&next)
        publish(next)
    }
}

/// The live values in the tab strip. Published only when a shown value changes (they are
/// whole numbers), so a sample that moves CPU from 23.2 % to 23.4 % redraws nothing.
@MainActor
final class TabValuesStore: ObservableObject {
    @Published private(set) var values: PanelTabValues

    init(values: PanelTabValues = PanelTabValues()) {
        self.values = values
    }

    func update(_ values: PanelTabValues) {
        if values != self.values { self.values = values }
    }
}
