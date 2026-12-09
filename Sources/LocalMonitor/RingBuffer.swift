import Foundation
import SystemCore

/// A fixed-capacity buffer that keeps the most recent `capacity` elements, oldest first.
/// Appending to a full buffer overwrites the oldest element in place, so memory stays bounded
/// and an append never moves the other elements. A pure value type: no locking, no I/O.
struct RingBuffer<Element> {
    /// At least 1; a non-positive request is raised to 1 so `append` never traps.
    let capacity: Int
    private var storage: [Element] = []
    /// Index in `storage` of the oldest element once the buffer is full.
    private var head = 0

    init(capacity: Int) {
        // `Swift.max`: inside a collection type a bare `max` is the instance method.
        self.capacity = Swift.max(1, capacity)
        storage.reserveCapacity(self.capacity)
    }

    var isFull: Bool { storage.count == capacity }

    mutating func append(_ element: Element) {
        if storage.count < capacity {
            storage.append(element)
        } else {
            storage[head] = element
            head = (head + 1) % capacity
        }
    }

    /// Empties the buffer and keeps its capacity.
    mutating func removeAll() {
        storage.removeAll(keepingCapacity: true)
        head = 0
    }

    /// Every element, oldest first.
    var elements: [Element] { Array(self) }
}

/// Position 0 is the oldest element and `count - 1` the newest.
extension RingBuffer: RandomAccessCollection {
    var startIndex: Int { 0 }
    var endIndex: Int { storage.count }

    subscript(position: Int) -> Element {
        precondition(position >= 0 && position < storage.count, "RingBuffer index out of range")
        return storage[(head + position) % storage.count]
    }
}

extension RingBuffer: Equatable where Element: Equatable {
    /// Same capacity and the same elements in the same order, wherever they sit internally.
    static func == (lhs: RingBuffer, rhs: RingBuffer) -> Bool {
        lhs.capacity == rhs.capacity && lhs.elementsEqual(rhs)
    }
}

/// One point of a metric's trace. `value` is nil for a gap: the sample was taken but this
/// metric was not available in it (for example CPU usage on the first sample after the panel
/// opens). A gap is never recorded as zero, so a chart can break its line there.
struct MetricSample: Equatable {
    let timestamp: Date
    let value: Double?
}

typealias MetricHistory = RingBuffer<MetricSample>

/// The recent trace of every System tab metric that can be drawn as a sparkline. In memory
/// only: nothing is written to disk and each trace holds at most `capacity` samples (two
/// minutes at the 2 s sampling interval). `SystemStore` appends one sample per trace for every
/// system sample it publishes and keeps the traces across panel closes, so a reopened panel
/// shows the earlier trace; timestamps tell where the panel was closed in between.
struct SystemHistory: Equatable {
    static let defaultCapacity = 60

    /// CPU usage, 0...100.
    private(set) var cpuUsagePercent: MetricHistory
    /// Memory used / total, 0...1.
    private(set) var memoryUsedFraction: MetricHistory
    /// GPU utilization, 0...100.
    private(set) var gpuUtilizationPercent: MetricHistory
    /// Bytes per second.
    private(set) var networkDownloadBytesPerSecond: MetricHistory
    private(set) var networkUploadBytesPerSecond: MetricHistory

    init(capacity: Int = SystemHistory.defaultCapacity) {
        cpuUsagePercent = MetricHistory(capacity: capacity)
        memoryUsedFraction = MetricHistory(capacity: capacity)
        gpuUtilizationPercent = MetricHistory(capacity: capacity)
        networkDownloadBytesPerSecond = MetricHistory(capacity: capacity)
        networkUploadBytesPerSecond = MetricHistory(capacity: capacity)
    }

    /// Appends one sample to every trace, so all traces stay aligned. Pass the snapshot as it
    /// was measured: a value that is missing (or not finite) becomes a gap, never a zero and
    /// never a value carried over from an earlier sample.
    mutating func append(_ snapshot: SystemSnapshot) {
        let time = snapshot.timestamp
        func sample(_ value: Double?) -> MetricSample {
            MetricSample(timestamp: time, value: value.flatMap { $0.isFinite ? $0 : nil })
        }
        cpuUsagePercent.append(sample(snapshot.cpu?.usagePercent))
        memoryUsedFraction.append(sample(snapshot.memory.flatMap { memory in
            memory.totalBytes > 0 ? min(Double(memory.usedBytes) / Double(memory.totalBytes), 1) : nil
        }))
        gpuUtilizationPercent.append(sample(snapshot.gpu?.utilizationPercent))
        networkDownloadBytesPerSecond.append(sample(snapshot.network?.downloadBytesPerSecond))
        networkUploadBytesPerSecond.append(sample(snapshot.network?.uploadBytesPerSecond))
    }

    /// Drops every trace. The stores never call this on close; it exists for an explicit reset.
    mutating func removeAll() {
        cpuUsagePercent.removeAll()
        memoryUsedFraction.removeAll()
        gpuUtilizationPercent.removeAll()
        networkDownloadBytesPerSecond.removeAll()
        networkUploadBytesPerSecond.removeAll()
    }
}
