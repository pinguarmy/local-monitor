import Foundation
import SystemCore

// The in-memory store behind the System, Memory and battery power charts: up to 24 hours at
// three resolutions, nothing written to disk. Pure values: the recorder owns one on its queue
// and hands copies to the main actor, the checks drive one directly.

/// What the charts draw, in the order the tiers store it.
enum RecordedMetric: Int, CaseIterable {
    case cpu, memoryUsed, gpu, download, upload, diskRead, diskWrite, batteryPower
}

/// One recorded moment: the charted values of a snapshot, as measured. A value that was not
/// read (or is not finite) is nil, never zero. A point with nothing in it is a gap marker.
struct RecordedPoint: Equatable {
    var time: Date
    var cpu: Double?
    /// Per-core usage in kernel CPU order (nil: that core had no reading); empty: no per-core read.
    var cores: [Double?] = []
    var memoryUsed: Double?
    var gpu: Double?
    var download: Double?
    var upload: Double?
    var diskRead: Double?
    var diskWrite: Double?
    /// The battery's power in watts, positive while it charges (`BatteryReader.readPower`).
    var batteryPower: Double?

    init(time: Date, cpu: Double? = nil, cores: [Double?] = [], memoryUsed: Double? = nil, gpu: Double? = nil,
         download: Double? = nil, upload: Double? = nil, diskRead: Double? = nil, diskWrite: Double? = nil,
         batteryPower: Double? = nil) {
        self.time = time
        self.cpu = Self.finite(cpu)
        self.cores = cores.map(Self.finite)
        self.memoryUsed = Self.finite(memoryUsed)
        self.gpu = Self.finite(gpu)
        self.download = Self.finite(download)
        self.upload = Self.finite(upload)
        self.diskRead = Self.finite(diskRead)
        self.diskWrite = Self.finite(diskWrite)
        self.batteryPower = Self.finite(batteryPower)
    }

    /// The same values `SystemHistory.append` records for a snapshot, and the battery's power
    /// read with it.
    init(_ snapshot: SystemSnapshot, batteryPower: Double? = nil) {
        let cores = (snapshot.cpu?.cores ?? []).sorted { $0.index < $1.index }.map { $0.usagePercent }
        self.init(time: snapshot.timestamp, cpu: snapshot.cpu?.usagePercent, cores: cores,
                  memoryUsed: snapshot.memory.map { Double($0.usedBytes) }, gpu: snapshot.gpu?.utilizationPercent,
                  download: snapshot.network?.downloadBytesPerSecond, upload: snapshot.network?.uploadBytesPerSecond,
                  diskRead: snapshot.diskIO?.readBytesPerSecond, diskWrite: snapshot.diskIO?.writeBytesPerSecond,
                  batteryPower: batteryPower)
    }

    static func gap(at time: Date) -> RecordedPoint { RecordedPoint(time: time) }

    /// Nothing measured: a gap marker, or a sample in which nothing could be read.
    var isGap: Bool {
        RecordedMetric.allCases.allSatisfy { value($0) == nil } && cores.allSatisfy { $0 == nil }
    }

    func value(_ metric: RecordedMetric) -> Double? {
        switch metric {
        case .cpu: return cpu
        case .memoryUsed: return memoryUsed
        case .gpu: return gpu
        case .download: return download
        case .upload: return upload
        case .diskRead: return diskRead
        case .diskWrite: return diskWrite
        case .batteryPower: return batteryPower
        }
    }

    mutating func set(_ metric: RecordedMetric, _ value: Double?) {
        let value = Self.finite(value)
        switch metric {
        case .cpu: cpu = value
        case .memoryUsed: memoryUsed = value
        case .gpu: gpu = value
        case .download: download = value
        case .upload: upload = value
        case .diskRead: diskRead = value
        case .diskWrite: diskWrite = value
        case .batteryPower: batteryPower = value
        }
    }

    private static func finite(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return value
    }
}

/// The finest tier: one entry per sample, 2 s apart (5 s in Low Power Mode), and gap markers
/// where nothing was measured. A fixed ring of 32-bit floats (NaN for no reading), so an append
/// never allocates and the size is known in advance.
struct FineTier: Equatable {
    static let metricCount = RecordedMetric.allCases.count
    let capacity: Int
    private(set) var count = 0
    /// Index of the oldest entry.
    private var head = 0
    private var times: [Double]
    private var values: [Float]
    /// Width of each per-core row; set by the first sample with per-core values.
    private(set) var coreWidth = 0
    private var cores: [Float] = []

    init(capacity: Int) {
        self.capacity = max(2, capacity)
        times = [Double](repeating: 0, count: self.capacity)
        values = [Float](repeating: .nan, count: self.capacity * Self.metricCount)
    }

    var isEmpty: Bool { count == 0 }

    mutating func append(_ point: RecordedPoint) {
        if !point.cores.isEmpty, point.cores.count != coreWidth {
            // The first per-core sample, or a different core count (never while a Mac runs):
            // rows of the old width mean nothing now, so they become gaps.
            coreWidth = point.cores.count
            cores = [Float](repeating: .nan, count: capacity * coreWidth)
        }
        let slot: Int
        if count < capacity {
            slot = (head + count) % capacity
            count += 1
        } else {
            slot = head
            head = (head + 1) % capacity
        }
        times[slot] = point.time.timeIntervalSinceReferenceDate
        for metric in RecordedMetric.allCases {
            values[slot * Self.metricCount + metric.rawValue] = point.value(metric).map { Float($0) } ?? .nan
        }
        if coreWidth > 0 {
            for core in 0..<coreWidth {
                let value = core < point.cores.count ? point.cores[core] : nil
                cores[slot * coreWidth + core] = value.map { Float($0) } ?? .nan
            }
        }
    }

    /// Entry `index`, 0 the oldest.
    func point(_ index: Int) -> RecordedPoint {
        let slot = (head + index) % capacity
        var point = RecordedPoint(time: Date(timeIntervalSinceReferenceDate: times[slot]))
        for metric in RecordedMetric.allCases {
            let stored = values[slot * Self.metricCount + metric.rawValue]
            point.set(metric, stored.isNaN ? nil : Double(stored))
        }
        if coreWidth > 0 {
            point.cores = (0..<coreWidth).map { core in
                let stored = cores[slot * coreWidth + core]
                return stored.isNaN ? nil : Double(stored)
            }
        }
        return point
    }

    /// The newest `limit` entries, oldest first.
    func suffix(_ limit: Int) -> [RecordedPoint] {
        let taken = min(max(0, limit), count)
        return (count - taken..<count).map(point)
    }

    var lastTime: Date? { count == 0 ? nil : point(count - 1).time }

    static func == (lhs: FineTier, rhs: FineTier) -> Bool {
        lhs.capacity == rhs.capacity && lhs.count == rhs.count && lhs.suffix(lhs.count) == rhs.suffix(rhs.count)
    }

    /// Bytes the tier holds at `coreCount` per-core values per entry.
    static func footprintBytes(capacity: Int, coreCount: Int) -> Int {
        capacity * (MemoryLayout<Double>.stride + (metricCount + coreCount) * MemoryLayout<Float>.stride)
    }
}

/// A coarse tier: one bucket per `step` seconds of wall-clock time (bucket n covers
/// n·step ..< (n+1)·step since the reference date), the mean of each metric over the samples
/// measured in it. A bucket that holds no measured sample of a metric is a gap for that metric;
/// time in which nothing was recorded (sleep, the recorder off) is such a bucket. The newest
/// bucket is still filling: the window shows its mean so far.
struct BucketTier: Equatable {
    let step: TimeInterval
    /// Buckets in a window, the filling one included.
    let capacity: Int
    /// Bucket number of the filling bucket; nil before the first sample.
    private(set) var newest: Int64?
    /// The `capacity - 1` buckets before it, oldest first, NaN for no measured sample.
    private var closed: RingBuffer<BucketMeans>
    private var sums = [Double](repeating: 0, count: FineTier.metricCount)
    private var counts = [Int32](repeating: 0, count: FineTier.metricCount)

    /// One closed bucket: a mean per metric.
    struct BucketMeans: Equatable {
        var cpu: Float = .nan, memoryUsed: Float = .nan, gpu: Float = .nan
        var download: Float = .nan, upload: Float = .nan, diskRead: Float = .nan, diskWrite: Float = .nan
        var batteryPower: Float = .nan

        static let empty = BucketMeans()

        subscript(metric: RecordedMetric) -> Float {
            get {
                switch metric {
                case .cpu: return cpu
                case .memoryUsed: return memoryUsed
                case .gpu: return gpu
                case .download: return download
                case .upload: return upload
                case .diskRead: return diskRead
                case .diskWrite: return diskWrite
                case .batteryPower: return batteryPower
                }
            }
            set {
                switch metric {
                case .cpu: cpu = newValue
                case .memoryUsed: memoryUsed = newValue
                case .gpu: gpu = newValue
                case .download: download = newValue
                case .upload: upload = newValue
                case .diskRead: diskRead = newValue
                case .diskWrite: diskWrite = newValue
                case .batteryPower: batteryPower = newValue
                }
            }
        }

        static func == (lhs: BucketMeans, rhs: BucketMeans) -> Bool {
            RecordedMetric.allCases.allSatisfy { metric in
                let (a, b) = (lhs[metric], rhs[metric])
                return a == b || (a.isNaN && b.isNaN)
            }
        }
    }

    init(step: TimeInterval, capacity: Int) {
        self.step = step
        self.capacity = max(2, capacity)
        closed = RingBuffer(capacity: self.capacity - 1)
    }

    var isEmpty: Bool { newest == nil }

    func bucket(of time: Date) -> Int64 {
        let seconds = time.timeIntervalSinceReferenceDate / step
        guard seconds.isFinite else { return newest ?? 0 }
        return Int64(seconds.rounded(.down))
    }

    /// Adds a measured sample. A sample from before the filling bucket (the clock was set
    /// back) counts in the filling bucket; one in a later bucket closes it and leaves the
    /// buckets in between empty.
    mutating func add(_ point: RecordedPoint) {
        let number = bucket(of: point.time)
        if let current = newest, number > current {
            closed.append(currentMeans)
            let skipped = min(number - current - 1, Int64(capacity - 1))
            if skipped > 0 {
                for _ in 0..<skipped { closed.append(.empty) }
            }
            sums = [Double](repeating: 0, count: FineTier.metricCount)
            counts = [Int32](repeating: 0, count: FineTier.metricCount)
            newest = number
        } else if newest == nil {
            newest = number
        }
        for metric in RecordedMetric.allCases {
            guard let value = point.value(metric) else { continue }
            sums[metric.rawValue] += value
            counts[metric.rawValue] += 1
        }
    }

    /// The filling bucket's means so far.
    private var currentMeans: BucketMeans {
        var means = BucketMeans()
        for metric in RecordedMetric.allCases where counts[metric.rawValue] > 0 {
            means[metric] = Float(sums[metric.rawValue] / Double(counts[metric.rawValue]))
        }
        return means
    }

    /// The window: `capacity` buckets ending with the filling one, oldest first, each with its
    /// start time. Buckets before the first sample are gaps.
    func window() -> [RecordedPoint] {
        guard let newest else { return [] }
        let means = [BucketMeans](repeating: .empty, count: capacity - 1 - closed.count) + closed.elements + [currentMeans]
        return means.enumerated().map { offset, bucket in
            let number = newest - Int64(capacity - 1 - offset)
            var point = RecordedPoint(time: Date(timeIntervalSinceReferenceDate: Double(number) * step))
            for metric in RecordedMetric.allCases {
                let mean = bucket[metric]
                point.set(metric, mean.isNaN ? nil : Double(mean))
            }
            return point
        }
    }

    static func footprintBytes(capacity: Int) -> Int {
        capacity * MemoryLayout<BucketMeans>.stride + FineTier.metricCount * (MemoryLayout<Double>.stride + MemoryLayout<Int32>.stride)
    }
}

/// The recorded history: the fine tier (10 minutes at 2 s) and two coarse tiers (1 hour of
/// 10 s buckets, 24 hours of 1 minute buckets). Every sample goes to all three; per-core
/// values are kept in the fine tier only.
struct RecordedHistory: Equatable {
    static let fineCapacity = 300
    static let tenSecondStep: TimeInterval = 10
    static let tenSecondCapacity = 360
    static let minuteStep: TimeInterval = 60
    static let minuteCapacity = 1440

    private(set) var fine: FineTier
    private(set) var tenSeconds: BucketTier
    private(set) var minutes: BucketTier
    /// Bumped by every append, so a cache built from one state knows when it is stale.
    private(set) var revision = 0

    init(fineCapacity: Int = RecordedHistory.fineCapacity) {
        fine = FineTier(capacity: fineCapacity)
        tenSeconds = BucketTier(step: Self.tenSecondStep, capacity: Self.tenSecondCapacity)
        minutes = BucketTier(step: Self.minuteStep, capacity: Self.minuteCapacity)
    }

    /// A history seeded with the samples of a chart window (previews and checks): each sample
    /// as it is, gap samples as gap markers.
    init(_ history: SystemHistory, fineCapacity: Int = RecordedHistory.fineCapacity) {
        self.init(fineCapacity: fineCapacity)
        for index in history.cpuUsagePercent.indices {
            let point = history.point(index)
            if point.isGap {
                fine.append(point)
                revision += 1
            } else {
                append(point, startsSession: false)
            }
        }
    }

    var isEmpty: Bool { fine.isEmpty }

    /// Gap markers the fine tier gets before the first sample of a session: as many as the
    /// unmeasured time would have held at `interval`, so a 10-minute chart after a 3-minute
    /// sleep shows 3 minutes of nothing. At least one, so no line ever joins two sessions; at
    /// most the tier's capacity.
    static func gapMarkerCount(pause: TimeInterval, interval: TimeInterval, capacity: Int) -> Int {
        guard pause.isFinite, interval > 0 else { return 1 }
        let missed = (pause / interval).rounded() - 1
        return Int(min(Double(max(1, capacity)), max(1, missed)))
    }

    /// Records one sample in every tier. `startsSession`: nothing was recorded since the
    /// previous sample (sleep, a locked screen, the recorder off with the panel closed,
    /// launch); the fine tier gets gap markers first (`gapMarkerCount`), the coarse tiers need none.
    mutating func append(_ point: RecordedPoint, startsSession: Bool, interval: TimeInterval = 2) {
        if startsSession, let last = fine.lastTime {
            let pause = point.time.timeIntervalSince(last)
            let markers = Self.gapMarkerCount(pause: pause, interval: interval, capacity: fine.capacity)
            let spacing = pause > 0 ? pause / Double(markers + 1) : 0
            for index in 1...markers {
                fine.append(.gap(at: last.addingTimeInterval(spacing * Double(index))))
            }
        }
        fine.append(point)
        tenSeconds.add(point)
        minutes.add(point)
        revision += 1
    }

    /// The window a chart draws for `range`: the newest fine entries the range holds at the
    /// sampling `interval` (`ChartRange.capacity`), or the coarse tier's buckets.
    func window(_ range: ChartRange, interval: TimeInterval) -> SystemHistory {
        let points: [RecordedPoint]
        let capacity: Int
        switch range {
        case .twoMinutes, .tenMinutes:
            capacity = range.capacity(interval: interval, fineCapacity: fine.capacity)
            points = fine.suffix(capacity)
        case .oneHour:
            capacity = tenSeconds.capacity
            points = tenSeconds.window()
        case .oneDay:
            capacity = minutes.capacity
            points = minutes.window()
        }
        var history = SystemHistory(capacity: capacity)
        for point in points { history.append(point) }
        return history
    }

    /// The per-core window of the heat strip: the 2-minute window for that range, else the
    /// longest the fine tier holds (10 minutes); the coarse tiers keep no per-core values.
    func coreWindow(_ range: ChartRange, interval: TimeInterval) -> SystemHistory {
        window(range == .twoMinutes ? .twoMinutes : .tenMinutes, interval: interval)
    }

    /// What the three tiers hold in memory, with `coreCount` per-core values per fine entry.
    static func footprintBytes(fineCapacity: Int = RecordedHistory.fineCapacity, coreCount: Int) -> Int {
        FineTier.footprintBytes(capacity: fineCapacity, coreCount: coreCount)
            + BucketTier.footprintBytes(capacity: tenSecondCapacity) + BucketTier.footprintBytes(capacity: minuteCapacity)
    }

    var footprintBytes: Int { Self.footprintBytes(fineCapacity: fine.capacity, coreCount: fine.coreWidth) }
}

/// The ranges of the System and Memory charts.
enum ChartRange: Int, CaseIterable {
    case twoMinutes, tenMinutes, oneHour, oneDay

    var seconds: TimeInterval {
        switch self {
        case .twoMinutes: return 120
        case .tenMinutes: return 600
        case .oneHour: return 3600
        case .oneDay: return 86_400
        }
    }

    /// Seconds per bucket of a coarse range; nil for the ranges drawn from single samples.
    var bucketSeconds: TimeInterval? {
        switch self {
        case .twoMinutes, .tenMinutes: return nil
        case .oneHour: return RecordedHistory.tenSecondStep
        case .oneDay: return RecordedHistory.minuteStep
        }
    }

    /// Samples across a chart of this range: the range over the sampling interval (60 for
    /// 2 minutes at 2 s), at most what the fine tier holds; the bucket count of a coarse range.
    func capacity(interval: TimeInterval, fineCapacity: Int = RecordedHistory.fineCapacity) -> Int {
        switch self {
        case .twoMinutes, .tenMinutes:
            guard interval > 0, interval.isFinite else { return min(fineCapacity, 60) }
            return max(2, min(fineCapacity, Int((seconds / interval).rounded())))
        case .oneHour: return RecordedHistory.tenSecondCapacity
        case .oneDay: return RecordedHistory.minuteCapacity
        }
    }

    /// `--chart-range 2m|10m|1h|24h`.
    init?(argument: String) {
        switch argument {
        case "2m": self = .twoMinutes
        case "10m": self = .tenMinutes
        case "1h": self = .oneHour
        case "24h": self = .oneDay
        default: return nil
        }
    }

    /// The segment label: "2m", "10m", "1h", "24h".
    var label: String { L10n.chartRangeLabel(self) }

    /// The labels under the chart: "−2 min · −1 min · now" … "−24 h · −12 h · now".
    var axis: DSTimeAxis {
        switch self {
        case .twoMinutes: return .twoMinutes
        case .tenMinutes:
            return DSTimeAxis(labels: [L10n.timeAgo(L10n.windowMinutes(10)), L10n.timeAgo(L10n.windowMinutes(5)), DSStrings.axisNow],
                              spokenWindow: L10n.lastMinutes(10))
        case .oneHour:
            return DSTimeAxis(labels: [L10n.timeAgo(L10n.windowHours(1)), L10n.timeAgo(L10n.windowMinutes(30)), DSStrings.axisNow],
                              spokenWindow: L10n.lastHour)
        case .oneDay:
            return DSTimeAxis(labels: [L10n.timeAgo(L10n.windowHours(24)), L10n.timeAgo(L10n.windowHours(12)), DSStrings.axisNow],
                              spokenWindow: L10n.lastHours(24))
        }
    }
}

/// Fewer columns than samples: the GPU dot matrix and the heat strip show a long window in
/// their fixed number of columns.
enum ChartWindow {
    /// `values` in `columns` consecutive groups of about equal size, newest last: each group's
    /// mean, nil only when the group has no value. Fewer values than columns stay as they are.
    static func bin(_ values: [Double?], columns: Int) -> [Double?] {
        let count = values.count
        guard columns > 0, count > columns else { return values }
        return (0..<columns).map { column -> Double? in
            let start = column * count / columns
            let end = (column + 1) * count / columns
            var sum = 0.0
            var measured = 0
            for index in start..<end {
                guard let value = values[index], value.isFinite else { continue }
                sum += value
                measured += 1
            }
            return measured > 0 ? sum / Double(measured) : nil
        }
    }
}
