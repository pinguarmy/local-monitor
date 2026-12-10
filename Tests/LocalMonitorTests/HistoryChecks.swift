import Foundation
import SystemCore

// The ring buffer behind the sparkline history and the history itself: wrap-around, ordering,
// clearing, gaps for missing values and the fixed bound.

/// A system snapshot for checks: every group present unless switched off, values as given.
func makeSystemSnapshot(at seconds: TimeInterval, usage: Double?, download: Double? = nil, upload: Double? = nil,
                      memoryUsed: UInt64? = 4, gpu: Double? = nil, received: UInt64 = 100,
                      hasCPU: Bool = true, hasNetwork: Bool = true) -> SystemSnapshot {
    SystemSnapshot(
        timestamp: Date(timeIntervalSince1970: seconds),
        cpu: hasCPU ? CPUStats(logicalCoreCount: 8, physicalCoreCount: 4, usagePercent: usage,
                               loadAverage1: 1.5, loadAverage5: nil, loadAverage15: 0.8) : nil,
        gpu: GPUStats(name: "Test GPU", utilizationPercent: gpu),
        memory: memoryUsed.map { MemoryStats(totalBytes: 8, usedBytes: $0, availableBytes: 8 - $0, compressedBytes: 1,
                                             swapUsedBytes: nil, pressure: .normal) },
        disk: DiskStats(totalBytes: 100, freeBytes: 40, availableBytes: 30),
        network: hasNetwork ? NetworkStats(receivedBytes: received, sentBytes: 50, downloadBytesPerSecond: download,
                                           uploadBytesPerSecond: upload,
                                           intervalSeconds: download == nil && upload == nil ? nil : 2) : nil,
        thermalState: .nominal, isLowPowerModeEnabled: false, uptimeSeconds: seconds, limitations: ["note"])
}

func runRingBufferChecks(_ check: (Bool, String) -> Void) {
    var buffer = RingBuffer<Int>(capacity: 3)
    check(buffer.isEmpty && buffer.count == 0 && !buffer.isFull && buffer.capacity == 3, "new buffer is empty")
    check(buffer.first == nil && buffer.last == nil && buffer.elements == [], "empty buffer has no first or last")
    buffer.append(1)
    buffer.append(2)
    check(buffer.elements == [1, 2] && buffer.count == 2 && !buffer.isFull, "appends keep order below capacity")
    buffer.append(3)
    check(buffer.elements == [1, 2, 3] && buffer.isFull, "full at capacity")
    buffer.append(4)
    check(buffer.elements == [2, 3, 4] && buffer.count == 3, "the oldest element is overwritten first")
    buffer.append(5)
    buffer.append(6)
    buffer.append(7)
    check(buffer.elements == [5, 6, 7], "order survives wrapping past the end more than once")
    check(buffer.first == 5 && buffer.last == 7 && buffer[0] == 5 && buffer[1] == 6 && buffer[2] == 7,
          "index 0 is the oldest element and the last index the newest")
    check(Array(buffer.reversed()) == [7, 6, 5] && buffer.map { $0 * 2 } == [10, 12, 14] && Array(buffer.suffix(2)) == [6, 7],
          "collection operations see the logical order")
    check(buffer.indices == 0..<3 && buffer.startIndex == 0 && buffer.endIndex == 3, "indices are 0..<count")

    var other = RingBuffer<Int>(capacity: 3)
    for value in [5, 6, 7] { other.append(value) }
    check(buffer == other, "buffers with the same elements are equal wherever they wrapped")
    other.append(8)
    check(buffer != other, "different elements are not equal")
    var wider = RingBuffer<Int>(capacity: 4)
    for value in [5, 6, 7] { wider.append(value) }
    check(buffer != wider, "a different capacity is not equal")

    buffer.removeAll()
    check(buffer.isEmpty && buffer.elements == [] && buffer.capacity == 3 && !buffer.isFull, "removeAll empties and keeps capacity")
    for value in 10...14 { buffer.append(value) }
    check(buffer.elements == [12, 13, 14], "usable and still bounded after clearing")

    var single = RingBuffer<String>(capacity: 1)
    single.append("a")
    single.append("b")
    check(single.elements == ["b"], "capacity 1 keeps only the newest element")
    var invalid = RingBuffer<Int>(capacity: 0)
    invalid.append(1)
    invalid.append(2)
    check(invalid.capacity == 1 && invalid.elements == [2], "a non-positive capacity is raised to 1")
    check(RingBuffer<Int>(capacity: -5).capacity == 1, "a negative capacity is raised to 1")

    var large = RingBuffer<Int>(capacity: 60)
    for value in 0..<1000 { large.append(value) }
    check(large.count == 60 && large.first == 940 && large.last == 999 && large.elements == Array(940..<1000),
          "a long run stays bounded and ordered")
}

func runSystemHistoryChecks(_ check: (Bool, String) -> Void) {
    var history = SystemHistory()
    check(SystemHistory.defaultCapacity == 60 && history.cpuUsagePercent.capacity == 60
            && history.memoryUsedBytes.capacity == 60 && history.gpuUtilizationPercent.capacity == 60
            && history.coreUsagePercent.capacity == 60 && history.diskReadBytesPerSecond.capacity == 60
            && history.networkDownloadBytesPerSecond.capacity == 60 && history.networkUploadBytesPerSecond.capacity == 60,
          "every trace holds 60 samples by default")
    check(history.cpuUsagePercent.isEmpty && history.networkUploadBytesPerSecond.isEmpty, "history starts empty")

    // The first sample of a session has no deltas: gaps, not zeros.
    history.append(makeSystemSnapshot(at: 10, usage: nil, gpu: nil))
    check(history.cpuUsagePercent.elements == [MetricSample(timestamp: Date(timeIntervalSince1970: 10), value: nil)],
          "missing CPU usage is a gap")
    check(history.networkDownloadBytesPerSecond.last?.value == nil && history.networkUploadBytesPerSecond.last?.value == nil,
          "missing network rates are gaps")
    check(history.gpuUtilizationPercent.last?.value == nil, "missing GPU utilization is a gap")
    check(history.memoryUsedBytes.last?.value == 4, "memory trace records used bytes")

    history.append(makeSystemSnapshot(at: 12, usage: 37.5, download: 2048, upload: 512, memoryUsed: 6, gpu: 12))
    check(history.cpuUsagePercent.map { $0.value } == [nil, 37.5], "CPU trace in order")
    check(history.networkDownloadBytesPerSecond.last?.value == 2048 && history.networkUploadBytesPerSecond.last?.value == 512,
          "network traces record bytes per second")
    check(history.gpuUtilizationPercent.last?.value == 12 && history.memoryUsedBytes.last?.value == 6, "GPU and memory traces")
    check(history.cpuUsagePercent.last?.timestamp == Date(timeIntervalSince1970: 12), "samples carry the snapshot's timestamp")

    // Whole groups missing, a zero total and non-finite values are gaps too; a real zero is a value.
    history.append(makeSystemSnapshot(at: 14, usage: nil, memoryUsed: nil, hasCPU: false, hasNetwork: false))
    check(history.cpuUsagePercent.last?.value == nil && history.memoryUsedBytes.last?.value == nil
            && history.networkDownloadBytesPerSecond.last?.value == nil, "a group that was not read is a gap")
    history.append(makeSystemSnapshot(at: 16, usage: Double.nan, download: Double.infinity, upload: 0))
    check(history.cpuUsagePercent.last?.value == nil && history.networkDownloadBytesPerSecond.last?.value == nil,
          "non-finite values are gaps")
    check(history.networkUploadBytesPerSecond.last?.value == 0, "a measured zero stays a zero")
    let noMemoryTotal = SystemSnapshot(
        timestamp: Date(timeIntervalSince1970: 18), cpu: nil, gpu: nil,
        memory: MemoryStats(totalBytes: 0, usedBytes: 0, availableBytes: 0, compressedBytes: 0, swapUsedBytes: nil, pressure: .unknown),
        disk: nil, network: nil, thermalState: .unknown, isLowPowerModeEnabled: false, uptimeSeconds: 18, limitations: [])
    history.append(noMemoryTotal)
    check(history.memoryUsedBytes.last?.value == 0 && history.gpuUtilizationPercent.last?.value == nil,
          "a reading of zero bytes is a value; no GPU is a gap")
    let counts = [history.cpuUsagePercent.count, history.memoryUsedBytes.count, history.coreUsagePercent.count, history.gpuUtilizationPercent.count,
                  history.networkDownloadBytesPerSecond.count, history.networkUploadBytesPerSecond.count]
    check(counts == [5, 5, 5, 5, 5, 5], "every trace gets one sample per snapshot, so they stay aligned")

    // Per-core loads, in core order; a session gap is a gap in every trace.
    var cores = SystemHistory(capacity: 4)
    let coreSnapshot = SystemSnapshot(
        timestamp: Date(timeIntervalSince1970: 1),
        cpu: CPUStats(logicalCoreCount: 2, physicalCoreCount: 2, usagePercent: 10, loadAverage1: nil, loadAverage5: nil,
                      loadAverage15: nil, cores: [CPUCoreStats(index: 1, kind: .efficiency, usagePercent: 5),
                                                  CPUCoreStats(index: 0, kind: .performance, usagePercent: .nan)]),
        gpu: nil, memory: nil, disk: nil, network: nil, thermalState: .nominal, isLowPowerModeEnabled: false,
        uptimeSeconds: 1, limitations: [])
    cores.append(coreSnapshot)
    cores.appendGap(at: Date(timeIntervalSince1970: 2))
    cores.append(coreSnapshot)
    check(cores.coreHistory(0) == [nil, nil, nil] && cores.coreHistory(1) == [5, nil, 5] && cores.coreHistory(7) == [nil, nil, nil],
          "per-core traces in index order, NaN and gaps as nil, unknown cores empty")
    check(cores.cpuUsagePercent.values == [10, nil, 10] && cores.memoryUsedBytes.values == [nil, nil, nil], "a gap in every trace")

    // Bounded: only the most recent samples are kept.
    var small = SystemHistory(capacity: 3)
    for index in 0..<10 { small.append(makeSystemSnapshot(at: Double(index), usage: Double(index))) }
    check(small.cpuUsagePercent.map { $0.value } == [7, 8, 9] && small.memoryUsedBytes.count == 3,
          "history keeps the newest samples up to its capacity")
    var full = SystemHistory()
    for index in 0..<200 { full.append(makeSystemSnapshot(at: Double(index), usage: Double(index % 100))) }
    check(full.cpuUsagePercent.count == 60 && full.cpuUsagePercent.first?.timestamp == Date(timeIntervalSince1970: 140),
          "default history is bounded at 60 samples")

    small.removeAll()
    check(small.cpuUsagePercent.isEmpty && small.memoryUsedBytes.isEmpty && small.coreUsagePercent.isEmpty && small.gpuUtilizationPercent.isEmpty
            && small.networkDownloadBytesPerSecond.isEmpty && small.networkUploadBytesPerSecond.isEmpty
            && small == SystemHistory(capacity: 3), "removeAll clears every trace")
}
