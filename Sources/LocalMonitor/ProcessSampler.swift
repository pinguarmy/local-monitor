import Foundation
import SystemCore

/// The process reader and its serial queue. `ProcessReader` is not thread-safe: it is created
/// on the queue by the first read and touched nowhere else.
fileprivate final class SerialProcessReader: @unchecked Sendable {
    private let injected: (() -> ProcessSnapshot)?
    private lazy var reader = ProcessReader()
    /// The sampler's generation as of its latest `stop()`, set on the main thread before the
    /// reset is queued; a joined sweep of an older generation is not taken (`JoinedProcessRead`).
    private let lock = NSLock()
    private var liveGeneration = 0

    init(read: (() -> ProcessSnapshot)?) { injected = read }

    func setLiveGeneration(_ generation: Int) {
        lock.lock()
        liveGeneration = generation
        lock.unlock()
    }

    func isLive(_ generation: Int) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return liveGeneration == generation
    }

    func read() -> ProcessSnapshot {
        if let injected { return injected() }
        // Every group, with all its members: the table needs the "Other apps" total and the
        // per-app process groups, the context menu every pid. The sweep reads all of them
        // anyway; listing them costs a sort of a few hundred entries.
        return reader.read(limit: ProcessSampler.groupLimit, membersPerGroup: ProcessSampler.memberLimit, order: .memory)
    }

    func reset() {
        if injected == nil { reader.reset() }
    }
}

/// A process read that `MonitorModel` runs on the system sampling queue right after the system
/// read of the same tick, so both results reach the main thread in one turn: the panel then
/// updates once (one SwiftUI transaction, one Core Animation commit) instead of twice.
struct JoinedProcessRead: Sendable {
    fileprivate let reader: SerialProcessReader
    fileprivate let queue: DispatchQueue
    fileprivate let generation: Int

    /// The sweep, on the process queue (the reader is touched nowhere else); the caller's
    /// queue waits for it. Never call this on the main thread.
    ///
    /// Nil, without sweeping, when the sampler stopped after this read began: `stop()` queues
    /// the reader's reset before this sweep reaches the process queue (it waits behind the
    /// system read), and a sweep after the reset would leave the reader a fresh baseline and
    /// name cache while nothing is shown, which the next session's first read would then
    /// measure against.
    func run() -> (snapshot: ProcessSnapshot, milliseconds: Double)? {
        queue.sync {
            guard reader.isLive(generation) else { return nil }
            let start = DispatchTime.now().uptimeNanoseconds
            let snapshot = reader.read()
            return (snapshot, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        }
    }
}

/// Reads the current user's processes on its own utility queue when asked to and publishes
/// each result with what the sweep cost. It has no timer: `MonitorModel` asks for a read on
/// the system ticks of the tabs that show processes (`SamplingPolicy.processTickDivisor`),
/// joined to that tick's system read (`beginJoinedRead`), and calls `stop()` when they are
/// hidden, which also makes the reader forget its names and its baseline.
@MainActor
final class ProcessSampler {
    nonisolated static let groupLimit = 1000
    nonisolated static let memberLimit = 1000

    private let queue = DispatchQueue(label: "local.monitor.processes", qos: .utility)
    private let reader: SerialProcessReader
    private let store: ProcessStore
    private var generation = 0
    private var inFlight = false
    private(set) var isActive = false
    private(set) var readCount = 0

    init(store: ProcessStore, read: (() -> ProcessSnapshot)? = nil) {
        self.store = store
        reader = SerialProcessReader(read: read)
    }

    /// One read now; skipped while a read is still running (the next tick asks again).
    func read() {
        isActive = true
        guard !inFlight else { return }
        inFlight = true
        let requestGeneration = generation
        queue.async { [reader, weak self] in
            let start = DispatchTime.now().uptimeNanoseconds
            let snapshot = reader.read()
            let milliseconds = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.inFlight = false
                self.readCount += 1
                guard self.generation == requestGeneration, self.isActive else { return }
                self.store.publish(snapshot, milliseconds: milliseconds)
            }
        }
    }

    /// Starts a read whose sweep the caller runs (`JoinedProcessRead.run`) and whose result it
    /// hands back with `finishJoinedRead` in the same main-thread turn as its own. Nil while a
    /// read is still running: the tick then reads the system only, as `read()` would skip.
    func beginJoinedRead() -> JoinedProcessRead? {
        isActive = true
        guard !inFlight else { return nil }
        inFlight = true
        return JoinedProcessRead(reader: reader, queue: queue, generation: generation)
    }

    /// Publishes a joined read, unless the tabs were hidden (or the session restarted) since it
    /// began. `result` is nil when the sweep was skipped for that reason (`JoinedProcessRead.run`).
    func finishJoinedRead(_ read: JoinedProcessRead, result: (snapshot: ProcessSnapshot, milliseconds: Double)?) {
        inFlight = false
        guard let result else { return }
        readCount += 1
        guard generation == read.generation, isActive else { return }
        store.publish(result.snapshot, milliseconds: result.milliseconds)
    }

    /// The tabs that show processes are hidden: a read in flight is discarded and the reader
    /// drops its baseline and its cache of names. A joined sweep that has not reached the
    /// process queue yet is not taken at all.
    func stop() {
        guard isActive else { return }
        isActive = false
        generation += 1
        reader.setLiveGeneration(generation)
        queue.async { [reader] in reader.reset() }
    }
}
