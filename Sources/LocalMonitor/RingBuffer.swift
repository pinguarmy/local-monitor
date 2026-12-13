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
/// opens), or it marks where the panel was closed. A gap is never recorded as zero, so a
/// chart breaks its line there.
struct MetricSample: Equatable {
    let timestamp: Date
    let value: Double?
}

typealias MetricHistory = RingBuffer<MetricSample>

extension RingBuffer where Element == MetricSample {
    /// The values oldest first, as the design-system charts take them (nil = gap).
    var values: [Double?] { map { $0.value } }

    /// When each sample was taken, oldest first, aligned with `values`.
    var timestamps: [Date] { map { $0.timestamp } }

    /// Appends `value` as measured: a value that is missing or not finite becomes a gap.
    mutating func record(_ value: Double?, at time: Date) {
        append(MetricSample(timestamp: time, value: value.flatMap { $0.isFinite ? $0 : nil }))
    }
}

/// One chart window of every metric the System, Memory and Power tabs draw: `capacity` samples, all
/// traces aligned, a gap sample (`appendGap`, or a point without values) wherever nothing was
/// measured so no line bridges it. `SystemStore` builds it for the selected range from the
/// recorded history (`RecordedHistory.window`); the default capacity is the 2-minute window at
/// the 2 s sampling interval.
struct SystemHistory: Equatable {
    static let defaultCapacity = 60

    /// CPU usage, 0...100.
    private(set) var cpuUsagePercent: MetricHistory
    /// Per-core usage, 0...100, one array per sample indexed by the kernel's CPU number (nil:
    /// that core had no reading). An empty array is a sample without per-core data.
    private(set) var coreUsagePercent: RingBuffer<[Double?]>
    /// Memory used in bytes (app + wired + compressed).
    private(set) var memoryUsedBytes: MetricHistory
    /// GPU utilization, 0...100.
    private(set) var gpuUtilizationPercent: MetricHistory
    /// Bytes per second.
    private(set) var networkDownloadBytesPerSecond: MetricHistory
    private(set) var networkUploadBytesPerSecond: MetricHistory
    private(set) var diskReadBytesPerSecond: MetricHistory
    private(set) var diskWriteBytesPerSecond: MetricHistory
    /// The battery's power in watts, positive while it charges (the Power tab's chart).
    private(set) var batteryPower: MetricHistory

    init(capacity: Int = SystemHistory.defaultCapacity) {
        cpuUsagePercent = MetricHistory(capacity: capacity)
        coreUsagePercent = RingBuffer(capacity: capacity)
        memoryUsedBytes = MetricHistory(capacity: capacity)
        gpuUtilizationPercent = MetricHistory(capacity: capacity)
        networkDownloadBytesPerSecond = MetricHistory(capacity: capacity)
        networkUploadBytesPerSecond = MetricHistory(capacity: capacity)
        diskReadBytesPerSecond = MetricHistory(capacity: capacity)
        diskWriteBytesPerSecond = MetricHistory(capacity: capacity)
        batteryPower = MetricHistory(capacity: capacity)
    }

    var isEmpty: Bool { cpuUsagePercent.isEmpty }

    /// Appends one sample to every trace, so all traces stay aligned. Pass the snapshot as it
    /// was measured: a value that is missing (or not finite) becomes a gap, never a zero and
    /// never a value carried over from an earlier sample.
    mutating func append(_ snapshot: SystemSnapshot) {
        let time = snapshot.timestamp
        cpuUsagePercent.record(snapshot.cpu?.usagePercent, at: time)
        coreUsagePercent.append((snapshot.cpu?.cores ?? []).sorted { $0.index < $1.index }.map { core in
            core.usagePercent.flatMap { $0.isFinite ? $0 : nil }
        })
        memoryUsedBytes.record(snapshot.memory.map { Double($0.usedBytes) }, at: time)
        gpuUtilizationPercent.record(snapshot.gpu?.utilizationPercent, at: time)
        networkDownloadBytesPerSecond.record(snapshot.network?.downloadBytesPerSecond, at: time)
        networkUploadBytesPerSecond.record(snapshot.network?.uploadBytesPerSecond, at: time)
        diskReadBytesPerSecond.record(snapshot.diskIO?.readBytesPerSecond, at: time)
        diskWriteBytesPerSecond.record(snapshot.diskIO?.writeBytesPerSecond, at: time)
        batteryPower.record(nil, at: time)
    }

    /// One sample with no value in any trace: where the panel was closed between two sessions.
    mutating func appendGap(at time: Date) {
        cpuUsagePercent.record(nil, at: time)
        coreUsagePercent.append([])
        memoryUsedBytes.record(nil, at: time)
        gpuUtilizationPercent.record(nil, at: time)
        networkDownloadBytesPerSecond.record(nil, at: time)
        networkUploadBytesPerSecond.record(nil, at: time)
        diskReadBytesPerSecond.record(nil, at: time)
        diskWriteBytesPerSecond.record(nil, at: time)
        batteryPower.record(nil, at: time)
    }

    /// Appends one recorded point (`RecordedHistory` windows): a value it lacks is a gap; a
    /// point without any value is a gap in every trace.
    mutating func append(_ point: RecordedPoint) {
        let time = point.time
        cpuUsagePercent.record(point.cpu, at: time)
        coreUsagePercent.append(point.cores)
        memoryUsedBytes.record(point.memoryUsed, at: time)
        gpuUtilizationPercent.record(point.gpu, at: time)
        networkDownloadBytesPerSecond.record(point.download, at: time)
        networkUploadBytesPerSecond.record(point.upload, at: time)
        diskReadBytesPerSecond.record(point.diskRead, at: time)
        diskWriteBytesPerSecond.record(point.diskWrite, at: time)
        batteryPower.record(point.batteryPower, at: time)
    }

    /// Sample `index` (0 the oldest) of every trace as one point.
    func point(_ index: Int) -> RecordedPoint {
        RecordedPoint(time: cpuUsagePercent[index].timestamp, cpu: cpuUsagePercent[index].value,
                      cores: coreUsagePercent[index], memoryUsed: memoryUsedBytes[index].value,
                      gpu: gpuUtilizationPercent[index].value, download: networkDownloadBytesPerSecond[index].value,
                      upload: networkUploadBytesPerSecond[index].value, diskRead: diskReadBytesPerSecond[index].value,
                      diskWrite: diskWriteBytesPerSecond[index].value, batteryPower: batteryPower[index].value)
    }

    /// The history of one core (kernel CPU number), oldest first, aligned with the other traces.
    func coreHistory(_ index: Int) -> [Double?] {
        coreUsagePercent.map { index < $0.count ? $0[index] : nil }
    }

    /// Drops every trace. The stores never call this on close; it exists for an explicit reset.
    mutating func removeAll() {
        cpuUsagePercent.removeAll()
        coreUsagePercent.removeAll()
        memoryUsedBytes.removeAll()
        gpuUtilizationPercent.removeAll()
        networkDownloadBytesPerSecond.removeAll()
        networkUploadBytesPerSecond.removeAll()
        diskReadBytesPerSecond.removeAll()
        diskWriteBytesPerSecond.removeAll()
        batteryPower.removeAll()
    }
}
