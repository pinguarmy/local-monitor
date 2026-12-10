import Foundation
import SystemCore

/// The process reader and its serial queue. `ProcessReader` is not thread-safe: it is created
/// on the queue by the first read and touched nowhere else.
private final class SerialProcessReader: @unchecked Sendable {
    private let injected: (() -> ProcessSnapshot)?
    private lazy var reader = ProcessReader()

    init(read: (() -> ProcessSnapshot)?) { injected = read }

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

/// Reads the current user's processes on its own utility queue when asked to and publishes
/// each result with what the sweep cost. It has no timer: `MonitorModel` asks for a read on
/// the system ticks of the tabs that show processes (`SamplingPolicy.processTickDivisor`), and
/// calls `stop()` when they are hidden, which also makes the reader forget its names and its
/// baseline.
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

    /// The tabs that show processes are hidden: a read in flight is discarded and the reader
    /// drops its baseline and its cache of names.
    func stop() {
        guard isActive else { return }
        isActive = false
        generation += 1
        queue.async { [reader] in reader.reset() }
    }
}
