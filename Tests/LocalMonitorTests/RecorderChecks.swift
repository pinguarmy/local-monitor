import Foundation
import AppKit
import Combine
import SystemCore
import BatteryCore

// The system sampler: the in-memory tiers (downsampling, rollover, gap rules, windows,
// footprint), the chart ranges, the recorder's plan and what it reads for the history, the menu
// bar and the open panel (fake readers), the menu bar's share of its samples, and the model.

@MainActor
func runRecorderChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    runFineTierChecks(check)
    runBucketTierChecks(check)
    runRecordedHistoryChecks(check)
    runChartRangeChecks(check)
    runRecorderPolicyChecks(check)
    runMenuBarFeedChecks(check)
    runAwayFeedChecks(check)
    runRecorderEngineChecks(check)
    runRecorderPartsChecks(check)
    runFedQuietChecks(check)
    runMenuBarEarlyReadChecks(check)
    runMenuBarModelChecks(check)
    runRecordedModelChecks(check)
    runRecorderSettingsChecks(check)
    L10n.language = .english
}

/// A point at `seconds` after the reference date, so bucket numbers are easy to work out.
private func point(_ seconds: Double, cpu: Double?, memory: Double? = 4, cores: [Double?] = []) -> RecordedPoint {
    RecordedPoint(time: Date(timeIntervalSinceReferenceDate: seconds), cpu: cpu, cores: cores, memoryUsed: memory)
}

// MARK: - Tiers

private func runFineTierChecks(_ check: (Bool, String) -> Void) {
    var fine = FineTier(capacity: 4)
    check(fine.isEmpty && fine.suffix(10).isEmpty && fine.lastTime == nil, "a new fine tier is empty")
    for index in 0..<6 { fine.append(point(Double(index) * 2, cpu: Double(index) + 0.5)) }
    check(fine.count == 4 && fine.suffix(10).map { $0.cpu } == [2.5, 3.5, 4.5, 5.5], "the fine tier keeps the newest entries in order")
    check(fine.suffix(2).map { $0.time.timeIntervalSinceReferenceDate } == [8, 10] && fine.lastTime?.timeIntervalSinceReferenceDate == 10,
          "entries keep their timestamps")
    fine.append(point(12, cpu: nil, memory: nil))
    check(fine.suffix(1).first?.isGap == true && fine.suffix(1).first?.cpu == nil, "a missing value stays missing, never zero")
    fine.append(RecordedPoint(time: Date(timeIntervalSinceReferenceDate: 14), cpu: .nan, memoryUsed: .infinity))
    check(fine.suffix(1).first?.cpu == nil && fine.suffix(1).first?.memoryUsed == nil, "values that are not finite are gaps")

    var cores = FineTier(capacity: 3)
    cores.append(point(0, cpu: 1, cores: [10, nil, 30]))
    cores.append(point(2, cpu: 1))
    check(cores.coreWidth == 3 && cores.suffix(2).map { $0.cores } == [[10, nil, 30], [nil, nil, nil]],
          "per-core rows in kernel order; a sample without them has an empty row")
    cores.append(point(4, cpu: 1, cores: [5, 6]))
    check(cores.coreWidth == 2 && cores.suffix(3).map { $0.cores } == [[nil, nil], [nil, nil], [5, 6]],
          "another core count drops the rows of the old width")
}

private func runBucketTierChecks(_ check: (Bool, String) -> Void) {
    var tier = BucketTier(step: 10, capacity: 4)
    check(tier.isEmpty && tier.window().isEmpty, "a new bucket tier has no window")
    tier.add(point(100, cpu: 10))
    tier.add(point(105, cpu: 20))
    var window = tier.window()
    check(window.count == 4 && window.map { $0.cpu } == [nil, nil, nil, 15], "the filling bucket shows its mean so far")
    check(window.map { $0.time.timeIntervalSinceReferenceDate } == [70, 80, 90, 100], "buckets are aligned to their step")
    tier.add(point(112, cpu: 40))
    tier.add(point(145, cpu: 50))
    window = tier.window()
    check(window.map { $0.cpu } == [40, nil, nil, 50] && window.first?.time.timeIntervalSinceReferenceDate == 110,
          "a later bucket closes the filling one; the buckets nothing was recorded in are gaps")
    tier.add(point(150, cpu: nil, memory: 4))
    window = tier.window()
    check(window.last?.cpu == nil && window.last?.memoryUsed == 4,
          "a bucket is a gap for a metric only when it holds no measured sample of it")
    tier.add(point(151, cpu: 30, memory: nil))
    check(tier.window().last?.cpu == 30 && tier.window().last?.memoryUsed == 4, "a missing value is not averaged in as zero")
    tier.add(point(120, cpu: 60))
    check(tier.window().last?.cpu == 45 && tier.newest == 15, "a sample from a clock set back counts in the filling bucket")
    tier.add(point(1_000_000, cpu: 7))
    window = tier.window()
    check(window.count == 4 && window.dropLast().allSatisfy { $0.isGap } && window.last?.cpu == 7,
          "a long pause leaves the whole window empty but the new bucket")

    // Downsampling a regular 2 s series: 5 samples per 10 s bucket, the mean of each.
    var tens = BucketTier(step: 10, capacity: 6)
    for index in 0..<30 { tens.add(point(Double(index) * 2, cpu: Double(index))) }
    check(tens.window().map { $0.cpu } == [2, 7, 12, 17, 22, 27], "each bucket averages the samples it holds")
}

@MainActor
private func runRecordedHistoryChecks(_ check: (Bool, String) -> Void) {
    // Gap markers before a session.
    check(RecordedHistory.gapMarkerCount(pause: 120, interval: 2, capacity: 300) == 59,
          "a 2-minute pause at 2 s leaves the 59 samples it would have held")
    check(RecordedHistory.gapMarkerCount(pause: 3, interval: 2, capacity: 300) == 1
            && RecordedHistory.gapMarkerCount(pause: -5, interval: 2, capacity: 300) == 1,
          "at least one gap marker, also for a clock set back")
    check(RecordedHistory.gapMarkerCount(pause: 86_400, interval: 2, capacity: 300) == 300,
          "at most the fine tier's capacity")
    check(RecordedHistory.gapMarkerCount(pause: .nan, interval: 2, capacity: 300) == 1, "one marker for an unknown pause")

    var history = RecordedHistory()
    history.append(point(0, cpu: 1), startsSession: true, interval: 2)
    check(history.fine.count == 1, "the first sample ever has nothing to separate")
    for index in 1...10 { history.append(point(Double(index) * 2, cpu: 10), startsSession: false) }
    history.append(point(140, cpu: 20), startsSession: true, interval: 2)
    let entries = history.fine.suffix(300)
    let markers = entries.filter { $0.isGap }
    let markerTimes = markers.map { $0.time.timeIntervalSinceReferenceDate }
    check(entries.count == 71 && markers.count == 59, "a sleep of 2 minutes adds 59 gap markers")
    check(markerTimes.first.map { $0 > 20 } == true && markerTimes.last.map { $0 < 140 } == true
            && zip(markerTimes, markerTimes.dropFirst()).allSatisfy { $0 < $1 }, "markers are spread over the pause, in order")
    let hour = history.window(.oneHour, interval: 2)
    let hourValues = hour.cpuUsagePercent.values
    check(hour.cpuUsagePercent.capacity == 360 && hourValues.count == 360 && hourValues.last == 20 && hourValues[hourValues.count - 8] == nil,
          "the coarse tiers get no markers: the paused buckets are empty")
    check(hour.cpuUsagePercent.timestamps.allSatisfy { $0.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10) == 0 },
          "hour buckets start on 10-second boundaries")

    // The battery's power is one more trace, in every tier, signed, never zero for missing.
    var power = RecordedHistory()
    for index in 0..<6 {
        let watts: Double? = index == 2 ? nil : (index < 3 ? -4.5 : 18.5)
        let sample = RecordedPoint(time: Date(timeIntervalSinceReferenceDate: Double(index) * 2), cpu: 5, batteryPower: watts)
        power.append(sample, startsSession: false)
    }
    check(power.window(.twoMinutes, interval: 2).batteryPower.values.suffix(6) == [-4.5, -4.5, nil, 18.5, 18.5, 18.5],
          "the battery trace keeps its sign and its gap")
    check(power.window(.oneHour, interval: 2).batteryPower.values.suffix(2) == [7, 18.5],
          "a bucket averages the measured watts only")
    check(RecordedPoint(time: Date(), batteryPower: .nan).isGap && !RecordedPoint(time: Date(), batteryPower: 0).isGap,
          "no battery reading is a gap; zero watts is a reading")

    // Windows at the sampling interval.
    var long = RecordedHistory()
    for index in 0..<400 { long.append(point(Double(index) * 2, cpu: Double(index % 50)), startsSession: false) }
    check(long.window(.twoMinutes, interval: 2).cpuUsagePercent.capacity == 60
            && long.window(.twoMinutes, interval: 2).cpuUsagePercent.count == 60, "2 minutes at 2 s: 60 samples")
    check(long.window(.tenMinutes, interval: 2).cpuUsagePercent.count == 300
            && long.window(.tenMinutes, interval: 2).cpuUsagePercent.last?.timestamp == Date(timeIntervalSinceReferenceDate: 798),
          "10 minutes at 2 s: the whole fine tier, ending with the newest sample")
    check(long.window(.twoMinutes, interval: 5).cpuUsagePercent.capacity == 24
            && long.window(.tenMinutes, interval: 5).cpuUsagePercent.capacity == 120, "Low Power Mode: the same minutes at 5 s")
    check(long.window(.oneDay, interval: 2).cpuUsagePercent.capacity == 1440
            && long.window(.oneDay, interval: 2).cpuUsagePercent.values.compactMap { $0 }.count == 14,
          "24 hours: minute buckets, gaps before the first sample")
    check(long.coreWindow(.oneDay, interval: 2).cpuUsagePercent.capacity == 300
            && long.coreWindow(.twoMinutes, interval: 2).cpuUsagePercent.capacity == 60,
          "the heat strip's window: 2 minutes, else the 10 minutes per-core values are kept")

    // Seeded from a chart window: samples and gaps as they were.
    var window = SystemHistory(capacity: 5)
    window.append(makeSystemSnapshot(at: 1, usage: 5))
    window.appendGap(at: Date(timeIntervalSince1970: 2))
    window.append(makeSystemSnapshot(at: 3, usage: 7))
    let seeded = RecordedHistory(window)
    check(seeded.window(.twoMinutes, interval: 2).cpuUsagePercent.values == [5, nil, 7], "a seeded history keeps samples and gaps")

    // Footprint: fixed by the capacities, far under a megabyte even with many cores.
    check(MemoryLayout<BucketTier.BucketMeans>.stride == 32, "a closed bucket is eight 32-bit means")
    let eightCores = RecordedHistory.footprintBytes(coreCount: 8)
    let manyCores = RecordedHistory.footprintBytes(coreCount: 64)
    check(eightCores < 100 * 1024 && manyCores < 256 * 1024,
          "24 hours in memory: \(eightCores / 1024) KB with 8 cores, \(manyCores / 1024) KB with 64")
    var cores = RecordedHistory()
    cores.append(point(0, cpu: 1, cores: [1, 2, 3, 4, 5, 6, 7, 8]), startsSession: false)
    check(cores.footprintBytes == eightCores, "the store's own footprint follows its core count")
}

// MARK: - Ranges

@MainActor
private func runChartRangeChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    check(ChartRange.allCases.map { $0.capacity(interval: 2) } == [60, 300, 360, 1440], "samples across each range at 2 s")
    check(ChartRange.twoMinutes.capacity(interval: 5) == 24 && ChartRange.tenMinutes.capacity(interval: 5) == 120
            && ChartRange.twoMinutes.capacity(interval: 0) == 60, "Low Power Mode and an unknown interval")
    check(["2m", "10m", "1h", "24h"].compactMap { ChartRange(argument: $0) } == ChartRange.allCases
            && ChartRange(argument: "5m") == nil, "--chart-range values")
    check(ChartRange.allCases.map { $0.label } == ["2m", "10m", "1h", "24h"], "segment labels")
    check(ChartRange.twoMinutes.axis == .twoMinutes, "2 minutes keeps the axis it always had")
    check(ChartRange.tenMinutes.axis.labels == ["\u{2212}10 min", "\u{2212}5 min", "now"]
            && ChartRange.oneHour.axis.labels == ["\u{2212}1 h", "\u{2212}30 min", "now"]
            && ChartRange.oneDay.axis.labels == ["\u{2212}24 h", "\u{2212}12 h", "now"], "axis labels say the range")
    check(ChartRange.oneHour.axis.spokenWindow == "last hour" && ChartRange.oneDay.axis.spokenWindow == "last 24 hours",
          "spoken windows")
    let english = ChartRange.allCases.map { $0.axis.labels + [$0.label, L10n.chartRangeSpoken($0)] }
    check(L10n.recordInBackground == "Record in Background" && L10n.historySection == "History", "en recorder strings")
    L10n.language = .simplifiedChinese
    let chinese = ChartRange.allCases.map { $0.axis.labels + [$0.label, L10n.chartRangeSpoken($0)] }
    check(L10n.recordInBackground == "后台记录" && containsCJK(L10n.historySection) && containsCJK(L10n.historyRecorded)
            && containsCJK(L10n.historyPanelOnly) && containsCJK(L10n.lastHour), "zh recorder strings")
    check(zip(english.dropFirst(), chinese.dropFirst()).allSatisfy { $0 != $1 }
            && ChartRange.oneDay.axis.labels.first == "\u{2212}24 小时", "every range is translated")
    check(ChartRange.allCases.map { $0.label } == ["2 分钟", "10 分钟", "1 小时", "24 小时"],
          "zh segment labels space number and unit like the axis")
    L10n.language = .english

    // Hover times: the sample's age on the fine ranges, the bucket's time of day on the others.
    let times = [0.0, 2, 4].map { Date(timeIntervalSince1970: $0) }
    check(ChartTime.timeText(samplesAgo: 1, times: times, range: .tenMinutes) == "\u{2212}2 s", "a fine sample's age")
    let bucket = Date(timeIntervalSinceReferenceDate: 600_000)
    let buckets = [bucket, bucket.addingTimeInterval(60)]
    check(ChartTime.timeText(samplesAgo: 1, times: buckets, range: .oneDay) == MonitorFormat.shortClock(bucket)
            && ChartTime.timeText(samplesAgo: 0, times: buckets, range: .oneHour) == MonitorFormat.clock(buckets[1]),
          "a bucket's time of day")
    check(ChartTime.timeText(samplesAgo: 5, times: buckets, range: .oneDay) == nil, "no time without a bucket")
    let reading = DSChartReading(index: 0, samplesAgo: 1, values: [61])
    let items = ChartTime.readoutItems(reading, times: buckets, unit: .percent, range: .oneDay)
    check(items.first == .note(MonitorFormat.shortClock(bucket)) && items.count == 2, "the read-out leads with the bucket time")

    // Binning a long window into fixed columns.
    check(ChartWindow.bin([1, 2, 3, 4, nil, nil], columns: 3) == [1.5, 3.5, nil], "a column is the mean of its group, a gap when empty")
    check(ChartWindow.bin([nil, 4, 6, nil], columns: 2) == [4, 6], "missing values are not averaged in")
    check(ChartWindow.bin([1, 2], columns: 5) == [1, 2] && ChartWindow.bin([1, 2], columns: 0) == [1, 2],
          "fewer values than columns stay as they are")
    let binned = ChartWindow.bin((0..<1440).map { Double($0) }, columns: 46)
    check(binned.count == 46 && binned.allSatisfy { $0 != nil }, "a day in the 46 columns of the GPU matrix")

    // The page models draw the selected range.
    let store = SystemStore(initialSnapshot: PreviewFixtures.system, initialRecorded: PreviewFixtures.recorded)
    for range in ChartRange.allCases {
        let page = SystemPageModel.make(snapshot: store.snapshot, carried: .none, history: store.window(range, interval: 2),
                                        tops: .empty, extras: .none, range: range,
                                        coreHistory: store.coreWindow(range, interval: 2))
        let memory = MemoryPageModel.make(snapshot: store.snapshot, history: store.window(range, interval: 2), processes: nil,
                                          apps: [], range: range)
        check(page.cpu?.capacity == range.capacity(interval: 2) && page.cpu?.axis == range.axis
                && page.network?.capacity == range.capacity(interval: 2) && memory.header?.capacity == range.capacity(interval: 2),
              "\(range.label): every chart takes the range's window")
        check(page.cpu?.heatPerformance.first?.count == 60 && page.gpu.map { $0.samples.count <= 60 } == true,
              "\(range.label): the heat strip and the GPU matrix keep their columns")
        check((page.cpu?.samples.compactMap { $0 }.count ?? 0) > range.capacity(interval: 2) / 2,
              "\(range.label): the fixture fills the window")
    }
    let longPage = SystemPageModel.make(snapshot: store.snapshot, carried: .none, history: store.window(.oneDay, interval: 2),
                                        tops: .empty, extras: .none, range: .oneDay, coreHistory: store.coreWindow(.oneDay, interval: 2))
    check(longPage.cpu?.historyLabel == "10 min", "beyond 10 minutes the heat strip says the 10 minutes it shows")
    check(longPage.cpu?.samples.contains(where: { $0 == nil }) == true, "the fixture's night is a gap in the day")
}

// MARK: - Policy

private func runRecorderPolicyChecks(_ check: (Bool, String) -> Void) {
    func plan(enabled: Bool = false, suspended: Bool = false, away: Bool = false, open: Bool = false, sampling: Bool = false,
              menuBar: MenuBarMetric = .battery, battery: Bool = true, lowPower: Bool = false) -> RecorderPlan {
        SamplingPolicy.recorderPlan(enabled: enabled, suspended: suspended, away: away, panelOpen: open, panelSampling: sampling,
                                    menuBar: [menuBar], hasBattery: battery, lowPower: lowPower)
    }
    check(plan() == .stopped && plan(menuBar: .iconOnly) == .stopped,
          "off, the panel closed, a battery or icon-only menu bar: nothing reads")
    check(plan(enabled: true, suspended: true, open: true, menuBar: .cpu) == .stopped,
          "asleep: nothing reads")
    let away = plan(enabled: true, away: true, open: true, sampling: true, menuBar: .cpu)
    check(away.interval == 2 && away.records && away.parts == .background && away.battery && away.away
            && !away.panelOpen && !away.panelSampling,
          "display asleep or locked: the background recording goes on, for no panel")
    check(plan(away: true, open: true, sampling: true, menuBar: .cpu) == .stopped,
          "display asleep or locked with the recorder off: nothing reads, for the menu bar or a pinned panel")
    let recording = plan(enabled: true)
    check(recording.interval == 2 && plan(enabled: true, lowPower: true).interval == 5 && recording.parts == .background
            && recording.records && recording.battery && !recording.panelOpen,
          "recording: every 2 s (5 s in Low Power Mode), counters and statistics and the battery's power")
    check(!plan(enabled: true, battery: false).battery, "no battery read on a Mac without one")
    let open = plan(open: true)
    check(open.interval == 2 && open.records && open.parts == .background && open.panelOpen && !open.panelSampling,
          "the recorder off, the panel open: the history is kept while it is open")
    check(plan(open: true, sampling: true).panelSampling && !plan(sampling: true).panelSampling,
          "only an open panel samples")
    let menu = plan(menuBar: .cpu)
    check(menu.interval == 3 && plan(menuBar: .cpu, lowPower: true).interval == 6 && menu.parts == [.cpu, .memory]
            && !menu.records && !menu.battery,
          "the menu bar alone: what the style shows at its cadence, nothing recorded")
    check(plan(menuBar: .cores).parts == .cpu && plan(menuBar: .network).parts == .network
            && plan(menuBar: .cpuMemory).parts == [.cpu, .memory] && plan(menuBar: .cpuGraph).parts == [.cpu, .memory],
          "each style reads only what it draws")
    check(MenuBarMetric.allCases.allSatisfy { $0.parts.isSubset(of: .background) }, "a menu bar style never reads volumes")
    check(SamplingPolicy.recorderLeeway(interval: 2, panelSampling: false) == 1
            && abs(SamplingPolicy.recorderLeeway(interval: 2, panelSampling: true) - 0.4) < 1e-9,
          "a generous leeway while nothing is shown, the usual one while the panel samples")
    check(SamplingPolicy.menuBarTickDivisor(recorderInterval: 2, lowPower: false) == 2
            && SamplingPolicy.menuBarTickDivisor(recorderInterval: 5, lowPower: true) == 1
            && SamplingPolicy.menuBarTickDivisor(recorderInterval: 3, lowPower: false) == 1
            && SamplingPolicy.menuBarTickDivisor(recorderInterval: 0, lowPower: false) == 1,
          "the menu bar takes every other tick (4 s), every tick at 5 s and at its own cadence")
}

// MARK: - Menu bar feed

private func coreSnapshot(at seconds: Double, usage: Double?, cores: [Double?]) -> SystemSnapshot {
    let list = cores.enumerated().map { CPUCoreStats(index: $0.offset, kind: .performance, usagePercent: $0.element) }
    return SystemSnapshot(
        timestamp: Date(timeIntervalSince1970: seconds),
        cpu: CPUStats(logicalCoreCount: cores.count, physicalCoreCount: cores.count, usagePercent: usage, loadAverage1: nil,
                      loadAverage5: nil, loadAverage15: nil, cores: list, performanceCoreCount: cores.count, efficiencyCoreCount: 0),
        gpu: nil, memory: nil, disk: nil, network: nil, thermalState: .nominal, isLowPowerModeEnabled: false,
        uptimeSeconds: seconds, limitations: [])
}

private func runMenuBarFeedChecks(_ check: (Bool, String) -> Void) {
    var feed = MenuBarFeed(metrics: [.cpu], generation: 1)
    var cpu: [Int?] = []
    func take(_ usage: Double?, _ read: RecorderRead, divisor: Int = 2) -> Bool {
        guard let readings = feed.consume(makeSystemSnapshot(at: 0, usage: usage), read: read, divisor: divisor) else { return false }
        cpu.append(readings[0].cpuPercent)
        return true
    }
    check(take(nil, .first) && take(19, .early) && take(2, .early), "the first and the early reads of a session are taken at once")
    check(!take(10, .tick) && take(20, .tick) && cpu.last == 15, "then one reading every other tick, averaged over both")
    check(!take(30, .extra) && !take(30, .tick) && take(30, .tick) && cpu.last == 30,
          "an extra read (panel open, ⌘R) counts in the average but is never delivered by itself")
    check(!take(30, .tick) && !take(30, .tick), "a reading that draws the same is not delivered")
    check(take(50, .tick, divisor: 1) && cpu == [nil, 19, 2, 15, 30, 50], "every tick at a divisor of 1")
    check(!take(90, .early) && take(30, .tick, divisor: 1) && cpu.last == 60,
          "after the first tick an early read (the panel's) is only averaged in: its window holds the app's own burst")
    check(take(nil, .first) && take(25, .early), "a new session warms up again")
    var late = MenuBarFeed(metrics: [.cpu], generation: 2)
    check(late.consume(makeSystemSnapshot(at: 0, usage: 7), read: .tick, divisor: 2)?.first?.cpuPercent == 7,
          "a feed's very first read is delivered whatever it is")

    var memory = MenuBarFeed(metrics: [.memory], generation: 1)
    check(memory.consume(makeSystemSnapshot(at: 0, usage: 5, memoryUsed: 6), read: .first, divisor: 2)?.first?.memoryPercent == 75,
          "memory comes from the latest sample")
    var cores = MenuBarFeed(metrics: [.cores], generation: 1)
    _ = cores.consume(coreSnapshot(at: 0, usage: nil, cores: [nil, nil]), read: .first, divisor: 2)
    _ = cores.consume(coreSnapshot(at: 2, usage: 20, cores: [10, 30]), read: .tick, divisor: 2)
    let bars = cores.consume(coreSnapshot(at: 4, usage: 40, cores: [30, nil]), read: .tick, divisor: 2)?.first
    check(bars?.graphic == .cores(DSMenuBarCoreBars(performance: [20, 30], efficiency: [])) && bars?.cpuPercent == 30,
          "core bars average each core over the ticks")
    var network = MenuBarFeed(metrics: [.network], generation: 1)
    _ = network.consume(makeSystemSnapshot(at: 0, usage: nil, download: 100, upload: 10), read: .tick, divisor: 2)
    _ = network.consume(makeSystemSnapshot(at: 2, usage: nil, download: 300, upload: 30), read: .tick, divisor: 2)
    let rates = network.consume(makeSystemSnapshot(at: 4, usage: nil, download: 500, upload: 50), read: .tick, divisor: 2)?.first
    check(rates?.graphic == .network(DSMenuBarNetwork(uploadBytesPerSecond: 40, downloadBytesPerSecond: 400)),
          "network rates are averaged over the ticks")
}

/// While nothing on screen can be seen the recorder records and the menu bar gets nothing; it
/// gets the latest read at once when it can be seen again.
@MainActor
private func runAwayFeedChecks(_ check: (Bool, String) -> Void) {
    let reads = Locked(0)
    let delivered = Locked<[Int?]>([])
    let queue = DispatchQueue(label: "local.monitor.tests.away", qos: .utility)
    let recorder = SystemRecorder(queue: queue, read: { _ in
        let count: Int = reads.update { $0 += 1; return $0 }
        return makeSystemSnapshot(at: Double(count) * 2, usage: Double(min(count, 90)))
    }, resetBaselines: { _ in })
    recorder.setMenuBarFeed(metrics: [.cpu], generation: 1) { readings, _ in delivered.update { $0.append(readings[0].cpuPercent) } }
    recorder.apply(RecorderPlan(interval: 0.2))
    check(pumpMainRunLoop(timeout: 3) { !delivered.get().isEmpty }, "in view: the menu bar is fed")
    recorder.apply(RecorderPlan(interval: 0.2, away: true))
    queue.sync {}
    let quiet = delivered.get().count
    let before = reads.get()
    // Long enough that a feed in view would have been due again.
    let due = SamplingPolicy.menuBarTickDivisor(recorderInterval: 0.2, lowPower: false) + 2
    check(pumpMainRunLoop(timeout: 12) { reads.get() >= before + due }, "out of view: the recorder goes on")
    queue.sync {}
    check(delivered.get().count == quiet, "and the menu bar is left alone")
    check(!recorder.currentHistory().fine.suffix(300).contains { $0.isGap }, "the time out of view is no gap")
    recorder.apply(RecorderPlan(interval: 60))
    queue.sync {}
    check(delivered.get().count == quiet + 1 && delivered.get().last == recorder.latestSnapshot?.cpu?.usagePercent.map { Int($0) },
          "in view again: the latest read is shown at once")
    recorder.apply(.stopped)
}

// MARK: - Recorder engine

@MainActor
private func runRecorderEngineChecks(_ check: (Bool, String) -> Void) {
    let parts = Locked<[SystemReadParts]>([])
    let resets = Locked<[SystemReadParts]>([])
    let panelTicks = Locked(0)
    let delivered = Locked<[Int?]>([])
    let readOnMainThread = Locked(false)
    let queue = DispatchQueue(label: "local.monitor.tests.recorder", qos: .utility)
    let recorder = SystemRecorder(queue: queue, read: { requested in
        if Thread.isMainThread { readOnMainThread.update { $0 = true } }
        parts.update { $0.append(requested) }
        return makeSystemSnapshot(at: Date().timeIntervalSince1970, usage: 5)
    }, resetBaselines: { reset in resets.update { $0.append(reset) } }, readBattery: { -4.5 })
    recorder.setPanelTick { panelTicks.update { $0 += 1 } }
    recorder.setMenuBarFeed(metrics: [.cpu], generation: 7) { readings, generation in
        if generation == 7 { delivered.update { $0.append(readings[0].cpuPercent) } }
    }
    let interval: TimeInterval = 0.3
    recorder.apply(RecorderPlan(interval: interval, battery: true))
    check(pumpMainRunLoop(timeout: 3) { parts.get().count >= 4 }, "the recorder reads on its own: first, early and regular reads")

    // Paused (sleep, locked screen): no read, and the next session starts after a gap.
    recorder.apply(.stopped)
    pumpMainRunLoop(timeout: 0.1) { false }
    let atStop = parts.get().count
    check(parts.get().allSatisfy { $0 == .background }, "while hidden it reads counters and statistics only")
    check(resets.get() == [.all] && recorder.hiddenReadCount == atStop && recorder.panelReadCount == 0,
          "one session, one baseline reset; every read counted as hidden")
    check(delivered.get().first == 5, "the menu bar gets the session's first read at once")
    let recorded = recorder.currentHistory().fine
    check(recorded.count == atStop && !recorded.suffix(1)[0].isGap && recorded.suffix(1)[0].batteryPower == -4.5,
          "every read is recorded, with the battery's power")
    check(recorder.menuReadCount == atStop && recorder.meanMenuReadMilliseconds != nil, "each read fed the menu bar, timed")
    check(recorder.latestSnapshot == nil, "a stopped recorder keeps no latest read")
    check(!readOnMainThread.get(), "the recorder never reads on the main thread")
    pumpMainRunLoop(timeout: 0.7) { false }
    check(parts.get().count == atStop, "nothing is read while the recorder is paused")
    recorder.apply(RecorderPlan(interval: interval, battery: true))
    check(pumpMainRunLoop(timeout: 2) { parts.get().count > atStop }, "it resumes")
    // The read is counted before it is recorded: wait for the history.
    check(pumpMainRunLoop(timeout: 2) { recorder.currentHistory().fine.suffix(300).contains { $0.isGap } }
            && resets.get().count == 2, "a resumed session resets the baselines and leaves a gap")

    // While the panel samples, a tick is the panel's: the recorder reads nothing itself.
    recorder.apply(RecorderPlan(interval: interval, battery: true, panelSampling: true, panelOpen: true))
    pumpMainRunLoop(timeout: 0.1) { false }
    let hiddenBefore = recorder.hiddenReadCount
    check(pumpMainRunLoop(timeout: 2) { panelTicks.get() >= 2 }, "ticks go to the panel while it samples")
    check(recorder.hiddenReadCount == hiddenBefore, "no hidden read while the panel samples")
    let panelRead = queue.sync { recorder.readForPanel(.tick) }
    check(parts.get().last == .all && panelRead?.history?.fine.count == recorder.currentHistory().fine.count
            && recorder.panelReadCount == 1 && panelRead?.reset == false,
          "the panel's read takes everything, keeps the baselines and is recorded with the rest")
    check(recorder.lastReadUptime.map { ProcessInfo.processInfo.systemUptime - $0 < 1 } == true, "the latest read's time is known")

    // Stopped: a panel read still queued reads nothing.
    recorder.apply(.stopped)
    let readsAtStop = queue.sync { parts.get().count }
    let late = queue.sync { recorder.readForPanel(.extra) }
    check(late == nil && parts.get().count == readsAtStop, "a panel read after the stop reads nothing")
    let ticksAtStop = panelTicks.get()
    pumpMainRunLoop(timeout: 0.7) { false }
    check(panelTicks.get() == ticksAtStop, "the timer stops with the recorder")
}

/// What the recorder reads, for whom: for the menu bar alone only the style's parts, nothing
/// recorded; parts the previous read left out (the panel opened with the recorder off) are read
/// at once, and only their baselines start over; the open panel gets each read; closed again,
/// back to the menu bar's parts.
@MainActor
private func runRecorderPartsChecks(_ check: (Bool, String) -> Void) {
    let parts = Locked<[SystemReadParts]>([])
    let resets = Locked<[SystemReadParts]>([])
    let samples = Locked(0)
    let batteryReads = Locked(0)
    let queue = DispatchQueue(label: "local.monitor.tests.recorder-parts", qos: .utility)
    let recorder = SystemRecorder(queue: queue, read: { requested in
        parts.update { $0.append(requested) }
        return makeSystemSnapshot(at: Date().timeIntervalSince1970, usage: 9)
    }, resetBaselines: { reset in resets.update { $0.append(reset) } }, readBattery: {
        batteryReads.update { $0 += 1 }
        return 12
    })
    recorder.setPanelSample { _ in samples.update { $0 += 1 } }
    let menu = RecorderPlan(interval: 0.3, parts: [.cpu, .memory], records: false)
    recorder.apply(menu)
    check(pumpMainRunLoop(timeout: 3) { parts.get().count >= 3 }, "the menu bar alone: first, early and regular reads")
    check(parts.get().allSatisfy { $0 == [.cpu, .memory] } && batteryReads.get() == 0, "only the style's parts, no battery")
    check(recorder.currentHistory().isEmpty && recorder.latestSnapshot != nil, "nothing recorded; the latest read is kept")
    check(samples.get() == 0, "a closed panel gets nothing")

    // The panel opens with the recorder off: what the history needs is read at once.
    let before = queue.sync { parts.get().count }
    let resetsBefore = resets.get().count
    recorder.apply(RecorderPlan(interval: 0.3, battery: true, panelOpen: true))
    check(pumpMainRunLoop(timeout: 1) { parts.get().count > before }, "the parts it lacked are read at once")
    check(Array(resets.get().suffix(from: resetsBefore)) == [SystemReadParts.background.subtracting([.cpu, .memory])],
          "only the baselines of the parts the previous read left out start over")
    check(pumpMainRunLoop(timeout: 2) { samples.get() >= 2 }, "the open panel gets each read")
    check(recorder.currentHistory().fine.suffix(1).first?.batteryPower == 12 && batteryReads.get() >= 2,
          "recorded, with the battery's power")

    // Closed again with the recorder off: the menu bar's parts, nothing recorded or delivered.
    recorder.apply(menu)
    let atClose = queue.sync { parts.get().count }
    let recordedAtClose = recorder.currentHistory().fine.count
    let samplesAtClose = samples.get()
    check(pumpMainRunLoop(timeout: 2) { parts.get().count > atClose + 1 }, "the menu bar's reads go on")
    check(parts.get().suffix(from: atClose).allSatisfy { $0 == [.cpu, .memory] }
            && recorder.currentHistory().fine.count == recordedAtClose && samples.get() == samplesAtClose,
          "hidden time with the recorder off is not recorded, and a closed panel gets nothing")
    recorder.apply(.stopped)
}

/// A number style whose number stays the same costs the main thread nothing: every tick is read
/// and recorded, but only a reading that draws something new is delivered. Memory is the style
/// this matters for: it is fed from the same samples as CPU, whose value moves on almost every tick.
@MainActor
private func runFedQuietChecks(_ check: (Bool, String) -> Void) {
    for metric in [MenuBarMetric.memory, .cpu] {
        let reads = Locked(0)
        let queue = DispatchQueue(label: "local.monitor.tests.fed-quiet", qos: .utility)
        let recorder = SystemRecorder(queue: queue, read: { _ in
            let count: Int = reads.update { $0 += 1; return $0 }
            // CPU moves by 7 points a read; memory stays at 6 of 8 bytes (75 %).
            return makeSystemSnapshot(at: Double(count), usage: Double(count * 7 % 90), memoryUsed: 6)
        }, resetBaselines: { _ in })
        let published = Locked<[MenuBarReading]>([])
        recorder.setMenuBarFeed(metrics: [metric], generation: 1) { readings, _ in published.update { $0.append(readings[0]) } }
        // A 2 s cadence with the panel sampling: its ticks are driven here, so the check does not
        // wait for them; the menu bar takes every other one.
        recorder.apply(RecorderPlan(interval: 2, panelSampling: true, panelOpen: true))
        for _ in 0..<12 { _ = queue.sync { recorder.readForPanel(.tick) } }
        recorder.apply(.stopped)
        queue.sync {}
        let tag = metric.rawValue
        check(reads.get() == 12, "the recorder read every tick for the menu bar (\(tag))")
        if metric == .memory {
            check(published.get().count == 1 && published.get().first?.memoryPercent == 75,
                  "memory: an unchanged number is delivered once, however much the CPU moves")
        } else {
            check(published.get().count >= 6, "cpu: a moving number is delivered again and again (the check above can fail)")
        }
    }
}

/// The menu bar's early reads after a session starts: the number measured over the app's own
/// launch is replaced before the first regular tick.
@MainActor
private func runMenuBarEarlyReadChecks(_ check: (Bool, String) -> Void) {
    let returned = Locked<[TimeInterval]>([])
    let delivered = Locked<[Int?]>([])
    let queue = DispatchQueue(label: "local.monitor.tests.early", qos: .utility)
    let recorder = SystemRecorder(queue: queue, read: { _ in
        let count = returned.update { times -> Int in
            times.append(ProcessInfo.processInfo.systemUptime)
            return times.count
        }
        // No percentage on the first read, the launch burst in the warm-up window, then the real load.
        let usage: Double? = count == 1 ? nil : (count == 2 ? 19 : 2)
        return makeSystemSnapshot(at: Double(count), usage: usage)
    }, resetBaselines: { _ in })
    recorder.setMenuBarFeed(metrics: [.cpu], generation: 1) { readings, _ in delivered.update { $0.append(readings[0].cpuPercent) } }
    let plan = SamplingPolicy.recorderPlan(enabled: false, suspended: false, panelOpen: false, panelSampling: false,
                                           menuBar: [.cpu], hasBattery: false, lowPower: false)
    let started = ProcessInfo.processInfo.systemUptime
    recorder.apply(plan)
    check(pumpMainRunLoop { delivered.get().count >= 3 }, "the first read and both early reads are delivered")
    let times = returned.get()
    // Scheduled on the recorder's queue from the first read; 5 ms for the clock read in between.
    if times.count >= 3, let interval = plan.interval {
        check(times[1] - times[0] >= SamplingPolicy.minimumDeltaWindow - 0.005, "the warm-up read comes a quarter second after the first")
        check(times[2] - times[0] >= SamplingPolicy.settledReadDelay - 0.005, "a second early read is scheduled after a reset")
        check(times[2] - started < interval, "and precedes the first regular tick")
    } else {
        check(false, "three reads were recorded")
    }
    check(Array(delivered.get().prefix(3)) == [nil, 19, 2], "placeholder, the launch-window value, then the settled value")
    recorder.apply(.stopped)
}

/// The model's menu bar: with the recorder off and the panel closed the recorder reads only what
/// the style shows and records nothing; battery and icon only read nothing; a new style shows the
/// latest read at once; nothing reads while the Mac sleeps or after the app quits.
@MainActor
private func runMenuBarModelChecks(_ check: (Bool, String) -> Void) {
    let parts = Locked<[SystemReadParts]>([])
    let monitor = MonitorModel(processRead: { emptyProcesses() }, usesDeviceMonitor: false, systemReadParts: { requested in
        parts.update { $0.append(requested) }
        return makeSystemSnapshot(at: Date().timeIntervalSince1970, usage: 42, memoryUsed: 6)
    })
    monitor.setMenuBarMetric(.battery)
    pumpMainRunLoop(timeout: 0.4) { false }
    check(parts.get().isEmpty && monitor.menuBar.reading == nil, "battery: nothing is read")
    monitor.setMenuBarMetric(.cpu)
    check(pumpMainRunLoop(timeout: 3) { monitor.menuBar.reading?.cpuPercent == 42 }, "cpu: the menu bar shows the recorder's read")
    check(parts.get().allSatisfy { $0 == [.cpu, .memory] } && monitor.recorder.currentHistory().isEmpty,
          "the recorder off and the panel closed: CPU and memory only, nothing recorded")
    monitor.setMenuBarMetric(.memory)
    check(monitor.menuBar.reading == nil, "a new style drops the old style's reading")
    check(pumpMainRunLoop(timeout: 1) { monitor.menuBar.reading?.memoryPercent == 75 }, "and shows the latest read at once")
    let loadReads = parts.get().count
    monitor.setMenuBarMetric(.network)
    check(pumpMainRunLoop(timeout: 2) { parts.get().count > loadReads } && parts.get().last == .network,
          "network reads the interface counters only, at once")
    monitor.setMenuBarMetric(.cores)
    check(pumpMainRunLoop(timeout: 2) { parts.get().last == .cpu }, "core bars read the CPU ticks only")
    monitor.setRecorderSuspended(true)
    pumpMainRunLoop(timeout: 0.1) { false }
    let asleep = parts.get().count
    pumpMainRunLoop(timeout: 0.5) { false }
    check(parts.get().count == asleep, "nothing reads while the Mac sleeps")
    monitor.setRecorderSuspended(false)
    check(pumpMainRunLoop(timeout: 2) { parts.get().count > asleep }, "the reads resume on wake")
    // Locked with the panel closed by it: `stop` must not take the lock for over.
    monitor.updateVisibility(true, sleeping: true)
    monitor.stop()
    pumpMainRunLoop(timeout: 0.1) { false }
    let hiddenReads = parts.get().count
    pumpMainRunLoop(timeout: 0.5) { false }
    monitor.setMenuBarMetric(.cpu)
    pumpMainRunLoop(timeout: 0.5) { false }
    check(parts.get().count == hiddenReads, "nothing reads for a menu bar behind a locked screen")
    monitor.updateVisibility(false)
    check(pumpMainRunLoop(timeout: 2) { monitor.menuBar.reading?.cpuPercent == 42 }, "it is fed again once unlocked")
    monitor.setMenuBarMetric(.iconOnly)
    pumpMainRunLoop(timeout: 0.1) { false }
    let iconOnly = parts.get().count
    pumpMainRunLoop(timeout: 0.5) { false }
    check(parts.get().count == iconOnly && monitor.menuBar.reading == nil, "icon only stops the reads and clears the value")
    monitor.setMenuBarMetric(.cpu)
    monitor.stopRecorder()
    pumpMainRunLoop(timeout: 0.1) { false }
    let quit = parts.get().count
    monitor.setMenuBarMetric(.memory)
    pumpMainRunLoop(timeout: 0.5) { false }
    check(parts.get().count == quit, "nothing reads again after the app quits")
}

// MARK: - Model

@MainActor
private func runRecordedModelChecks(_ check: (Bool, String) -> Void) {
    let parts = Locked<[SystemReadParts]>([])
    let processReads = Locked(0)
    let calls = Locked<[String]>([])
    func note(_ name: String) { calls.update { $0.append(name) } }
    let sources = ExtraSources(host: { note("host"); return PreviewFixtures.host },
                               wifi: { note("wifi"); return PreviewFixtures.wifi },
                               temperatures: { note("temperatures"); return PreviewFixtures.temperatures },
                               resetTemperatures: {},
                               accessories: { note("accessories"); return PreviewFixtures.accessories })
    let monitor = MonitorModel(processRead: {
        processReads.update { $0 += 1 }
        return emptyProcesses()
    }, extraSources: sources, usesDeviceMonitor: false, systemReadParts: { requested in
        parts.update { $0.append(requested) }
        return makeSystemSnapshot(at: Date().timeIntervalSince1970, usage: 12)
    }, batteryPowerRead: { -4.5 })
    let battery = BatteryModel(read: { BatterySnapshot(isPresent: true, percentage: 50, powerSource: "Battery Power") })
    monitor.battery = battery
    check(!monitor.recorderEnabled && parts.get().isEmpty, "nothing reads until something needs it")
    monitor.setRecording(true)
    check(pumpMainRunLoop(timeout: 3) { parts.get().count >= 3 }, "on: it records with the panel closed")
    check(parts.get().allSatisfy { $0 == .background } && processReads.get() == 0 && calls.get().isEmpty,
          "hidden: no process sweep, no host, Wi-Fi, temperature or accessory read")
    check(monitor.systemReadCount == 0 && !monitor.isSampling, "the panel takes no read of its own while closed")
    check(pumpMainRunLoop(timeout: 1) { monitor.recorder.currentHistory().fine.suffix(1).first?.batteryPower == -4.5 },
          "the battery's power is recorded with every read")

    // Opening the panel shows what was recorded at once, then reads everything.
    let recorded = monitor.recorder.currentHistory().fine.count
    monitor.updateVisibility(true)
    check(monitor.systemStore.recorded.fine.count >= recorded && !monitor.systemStore.history.cpuUsagePercent.isEmpty,
          "a reopened panel shows the recorded history immediately")
    check(pumpMainRunLoop(timeout: 3) { monitor.systemReadCount >= 1 && monitor.system != nil }, "the panel's first read arrives")
    check(parts.get().last == .all && processReads.get() >= 1, "the panel reads everything its tab shows")
    let entries = monitor.systemStore.recorded.fine.suffix(300)
    check(!entries.contains { $0.isGap } && monitor.systemStore.history.cpuUsagePercent.last?.value == 12,
          "no gap and no first sample without a value when the panel opens")
    check(monitor.liveInterval == SamplingPolicy.systemSampleInterval, "the header's live interval is the recorder's")

    // The Power tab: the strip keeps the recorder's CPU and memory, and each battery read
    // redraws the battery chart with what the recorder recorded meanwhile.
    monitor.select(.power)
    check(monitor.tabValues.values.cpuPercent == 12 && monitor.tabValues.values.memoryPercent == 50,
          "the strip keeps the recorder's latest CPU and memory")
    let revision = monitor.systemStore.recorded.revision
    let readsBefore = monitor.recorder.hiddenReadCount
    _ = pumpMainRunLoop(timeout: 3) { monitor.recorder.hiddenReadCount > readsBefore }
    battery.refresh()
    check(pumpMainRunLoop(timeout: 2) { monitor.systemStore.recorded.revision > revision },
          "a battery read redraws the battery chart with the recorder's reads")

    // Closed again: the recorder carries on with its own reads, nothing else.
    monitor.stop()
    pumpMainRunLoop(timeout: 0.2) { false }
    let sweeps = processReads.get()
    let extraCalls = calls.get().count
    let hidden = monitor.recorder.hiddenReadCount
    check(pumpMainRunLoop(timeout: 3.5) { monitor.recorder.hiddenReadCount > hidden }, "the same timer records after the close")
    check(processReads.get() == sweeps && calls.get().count == extraCalls && parts.get().last == .background,
          "after the close: no process sweep, no Wi-Fi or temperature read, only the recorder's counters")
    check(monitor.tabValues.values.cpuPercent == nil, "a closed panel's strip keeps no CPU value")

    // Locked screen, the Mac awake: the recording goes on, without a gap.
    monitor.updateVisibility(false, sleeping: true)
    let locked = parts.get().count
    check(pumpMainRunLoop(timeout: 5) { parts.get().count >= locked + 2 } && parts.get().last == .background,
          "the recorder goes on behind a locked screen")
    check(!monitor.recorder.currentHistory().fine.suffix(300).contains { $0.isGap }, "the locked time is no gap")
    monitor.updateVisibility(false)

    // The Mac asleep: paused, and a gap when it resumes.
    monitor.setRecorderSuspended(true)
    pumpMainRunLoop(timeout: 0.1) { false }
    let paused = parts.get().count
    pumpMainRunLoop(timeout: 0.6) { false }
    check(parts.get().count == paused, "nothing is recorded while the Mac sleeps")
    monitor.setRecorderSuspended(false)
    check(pumpMainRunLoop(timeout: 2) { parts.get().count > paused }, "recording resumes when it wakes")
    check(pumpMainRunLoop(timeout: 2) { monitor.recorder.currentHistory().fine.suffix(300).contains { $0.isGap } },
          "the time asleep is a gap")

    // Off with the panel closed and an icon-only menu bar: no reads; what was recorded stays.
    let before = monitor.recorder.currentHistory().fine.count
    monitor.setRecording(false)
    pumpMainRunLoop(timeout: 0.1) { false }
    let atOff = parts.get().count
    pumpMainRunLoop(timeout: 0.6) { false }
    check(!monitor.recorderEnabled && parts.get().count == atOff, "off: no background read")
    let kept = monitor.recorder.currentHistory().fine.count
    check(kept >= before, "turning it off keeps what was recorded")

    // Off, the panel open: the history goes on while it is open, after a gap for the time it was closed.
    monitor.updateVisibility(true)
    check(pumpMainRunLoop(timeout: 2) { monitor.recorder.currentHistory().fine.count > kept + 1 },
          "the open panel records with the recorder off")
    check(monitor.recorder.currentHistory().fine.point(kept).isGap, "the time it was closed is a gap")
    monitor.stop()
    pumpMainRunLoop(timeout: 0.1) { false }
    let closed = parts.get().count
    pumpMainRunLoop(timeout: 0.6) { false }
    check(parts.get().count == closed, "closed again with the recorder off: nothing reads")
}

// MARK: - Settings and menu

@MainActor
private func runRecorderSettingsChecks(_ check: (Bool, String) -> Void) {
    let suite = "local.monitor.tests.recorder.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else {
        check(false, "a test defaults suite")
        return
    }
    defer { defaults.removePersistentDomain(forName: suite) }
    let settings = RecorderSettings(defaults: defaults)
    check(settings.enabled && defaults.object(forKey: RecorderSettings.defaultsKey) == nil, "on by default, nothing stored")
    settings.setEnabled(false)
    check(!settings.enabled && RecorderSettings(defaults: defaults).enabled == false, "an explicit choice is stored")
    let overridden = RecorderSettings(defaults: defaults, override: true)
    overridden.setEnabled(false)
    overridden.setEnabled(true)
    check(overridden.enabled && defaults.bool(forKey: RecorderSettings.defaultsKey) == false,
          "--recorder applies to one run and is never stored")
    check(HarnessOptions(arguments: ["app", "--recorder", "off"]).recorder == false
            && HarnessOptions(arguments: ["app", "--recorder", "on"]).recorder == true
            && HarnessOptions(arguments: ["app", "--recorder", "x"]).recorder == nil
            && HarnessOptions(arguments: ["app", "--chart-range", "24h"]).chartRange == .oneDay,
          "--recorder and --chart-range")

    L10n.language = .english
    let login = LaunchAtLogin(bundleIdentifier: nil)
    let menuBar = MenuBarSettings(defaults: defaults, hasBattery: true)
    let menu = MoreMenu.shared.makeMenu(launchAtLogin: login, menuBar: menuBar, recorder: RecorderSettings(defaults: defaults, override: true))
    let item = menu.items.first { $0.title == L10n.recordInBackground }
    check(item?.state == .on && item?.isEnabled == true, "the ⋯ menu has Record in Background, checked when on")
    let without = MoreMenu.shared.makeMenu(launchAtLogin: login, menuBar: menuBar)
    check(!without.items.contains { $0.title == L10n.recordInBackground }, "no item without the setting (previews)")

    let state = ChartRangeState()
    var changes = 0
    let observer = state.objectWillChange.sink { changes += 1 }
    state.select(.oneHour)
    state.select(.oneHour)
    state.setRecording(true)
    check(state.range == .oneHour && changes == 1, "the range is published only when it changes")
    observer.cancel()
}
