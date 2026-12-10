import Foundation
import Combine
import SystemCore

/// What the sampling queue should be doing, sent from the main actor on every change.
private struct LoadSamplingPlan: Sendable {
    let generation: Int
    let metric: MenuBarMetric
    /// Nil stops sampling.
    let interval: TimeInterval?
    /// Forget the CPU baseline before the first read (and take the early reads after it).
    let resetsBaseline: Bool
}

/// The half of `LoadSampler` that lives on its serial queue: the readers, the timer and the
/// decision whether a read is worth waking the main thread for. Everything except the
/// counters is touched only on `queue`.
private final class LoadSamplingEngine: @unchecked Sendable {
    let queue = DispatchQueue(label: "local.monitor.menubar-load", qos: .utility)
    private let injectedLoad: (() -> SystemLoadSample)?
    private let injectedCores: (() -> PerCoreLoadSample)?
    private let injectedRates: (() -> InterfaceRateSample)?
    /// Each reader is created by its first use, on this queue, so a style that never needs a
    /// reader never pays for its one-time lookups.
    private lazy var loadReader = SystemLoadReader()
    private lazy var coreReader = PerCoreLoadReader()
    private lazy var rateReader = InterfaceRateReader()
    private var builder = MenuBarReadingBuilder()
    private var timer: DispatchSourceTimer?
    /// The early reads of the current plan that have not run yet.
    private var earlyReads: [DispatchWorkItem] = []
    private var plan = LoadSamplingPlan(generation: 0, metric: .iconOnly, interval: nil, resetsBaseline: false)
    /// False until the current plan has delivered its first read.
    private var hasDelivered = false
    /// The reading the main actor was last told about.
    private var delivered: MenuBarReading?
    private let countLock = NSLock()
    private var reads = 0
    private var readNanoseconds: UInt64 = 0
    /// Called on `queue` with a reading that differs from the previous one.
    var deliver: (@Sendable (MenuBarReading, _ generation: Int) -> Void)?

    init(read: (() -> SystemLoadSample)?, readCores: (() -> PerCoreLoadSample)?,
         readRates: (() -> InterfaceRateSample)?) {
        injectedLoad = read
        injectedCores = readCores
        injectedRates = readRates
    }

    /// Reads taken so far; safe to call from any thread.
    var readCount: Int {
        countLock.lock()
        defer { countLock.unlock() }
        return reads
    }

    /// Mean time of one read on the sampling queue, in milliseconds; nil before the first.
    var meanReadMilliseconds: Double? {
        countLock.lock()
        defer { countLock.unlock() }
        return reads == 0 ? nil : Double(readNanoseconds) / Double(reads) / 1_000_000
    }

    private func resetBaseline(for metric: MenuBarMetric) {
        switch metric.reader {
        case .load: if injectedLoad == nil { loadReader.resetBaseline() }
        case .cores: if injectedCores == nil { coreReader.resetBaseline() }
        case .network: if injectedRates == nil { rateReader.resetBaseline() }
        case .none: break
        }
    }

    func apply(_ plan: LoadSamplingPlan) {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            earlyReads.forEach { $0.cancel() }
            earlyReads = []
            if plan.metric != self.plan.metric || plan.interval == nil { builder.reset() }
            self.plan = plan
            hasDelivered = false
            guard let interval = plan.interval else { return }
            if plan.resetsBaseline { resetBaseline(for: plan.metric) }
            readOnce(generation: plan.generation)
            if plan.resetsBaseline {
                // A CPU percentage needs two reads. The second is taken early, and a third
                // replaces its number, which mostly measures the app's own launch
                // (`SamplingPolicy.earlyReadDelays`). Both are counted from the first read,
                // on the reader's own queue, so they can never run back to back with it.
                earlyReads = SamplingPolicy.earlyReadDelays(interval: interval).map { delay in
                    let work = DispatchWorkItem { [weak self] in self?.readOnce(generation: plan.generation) }
                    queue.asyncAfter(deadline: .now() + delay, execute: work)
                    return work
                }
            }
            let source = DispatchSource.makeTimerSource(queue: queue)
            // The leeway lets macOS coalesce this wake-up with others; see `SamplingPolicy.tolerance`.
            source.schedule(deadline: .now() + interval, repeating: interval,
                            leeway: .milliseconds(Int(SamplingPolicy.tolerance(interval: interval) * 1000)))
            source.setEventHandler { [weak self] in self?.readOnce(generation: plan.generation) }
            source.resume()
            timer = source
        }
    }

    /// One extra read right now, if sampling is on (tests).
    func readNow() {
        queue.async { [self] in
            guard plan.interval != nil else { return }
            readOnce(generation: plan.generation)
        }
    }

    /// Runs on `queue`, so reads never overlap. The main thread is woken only for the first
    /// read of a plan and when what the menu bar draws for the selected style changes.
    private func readOnce(generation: Int) {
        guard generation == plan.generation, plan.interval != nil else { return }
        let start = DispatchTime.now().uptimeNanoseconds
        let reading: MenuBarReading
        switch plan.metric.reader {
        case .load:
            reading = builder.reading(metric: plan.metric, load: injectedLoad?() ?? loadReader.read())
        case .cores:
            reading = builder.reading(metric: plan.metric, cores: injectedCores?() ?? coreReader.read())
        case .network:
            reading = builder.reading(metric: plan.metric, rates: injectedRates?() ?? rateReader.read())
        case .none:
            return
        }
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        countLock.lock()
        reads += 1
        readNanoseconds += elapsed
        countLock.unlock()
        if hasDelivered, delivered == reading { return }
        hasDelivered = true
        delivered = reading
        deliver?(reading, generation)
    }
}

/// Background sampling for the menu bar item. Runs only while the selected style needs it
/// (`SamplingPolicy.menuBarInterval`), pauses across sleep and while the screens are off or
/// locked, and never runs two reads at once. Battery and icon-only modes leave it idle. Each
/// style reads with the cheapest reader that has its data (`MenuBarMetric.reader`).
///
/// The timer and the reads live on a utility queue, not on the main run loop. Each read is
/// reduced there to what the menu bar would draw (`MenuBarReading`), and the main actor is
/// woken only when that changes. A sample that would redraw the same title never reaches the
/// main thread, so in memory mode (and on an idle Mac in CPU mode) most ticks cost a few
/// microseconds on an efficiency core instead of a status item redraw.
@MainActor
final class LoadSampler: ObservableObject {
    /// What the menu bar shows: the first read of a sampling session and then every read
    /// that draws something different. Nil until the first read of the session, and whenever
    /// sampling is off for the selected style.
    @Published private(set) var reading: MenuBarReading?
    private let engine: LoadSamplingEngine
    private var metric: MenuBarMetric = .iconOnly
    private var sleeping = false
    private var stopped = false
    /// The CPU baseline must be reset before the next session's first read: set initially and
    /// whenever sampling is switched off by the metric, so a stale baseline never averages
    /// over the time the menu bar showed something else. Sleep and Low Power Mode keep it.
    private var needsBaselineReset = true
    private var generation = 0
    /// The interval of this sampler's own reads; nil while it reads nothing itself (also
    /// while the recorder feeds it).
    private(set) var interval: TimeInterval?
    /// With the background recorder on, the menu bar takes the recorder's samples
    /// (`MenuBarFeed`) instead of reading: no timer and no reader of its own.
    private var recorder: SystemRecorder?
    private(set) var isFed = false

    /// `read`, `readCores` and `readRates` replace the readers in tests; they are called on the
    /// sampling queue.
    init(read: (() -> SystemLoadSample)? = nil, readCores: (() -> PerCoreLoadSample)? = nil,
         readRates: (() -> InterfaceRateSample)? = nil) {
        engine = LoadSamplingEngine(read: read, readCores: readCores, readRates: readRates)
        engine.deliver = { [weak self] reading, generation in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.receive(reading, generation: generation) }
            }
        }
    }

    var isRunning: Bool { interval != nil }

    /// Reads taken on the sampling queue so far, including those that changed nothing.
    var readCount: Int { engine.readCount }
    var meanReadMilliseconds: Double? { engine.meanReadMilliseconds }

    func update(metric: MenuBarMetric) {
        guard metric != self.metric else { return }
        let previous = self.metric
        self.metric = metric
        // A reading of another style means nothing to this one.
        reading = nil
        if !metric.needsLoadSampling || metric.reader != previous.reader { needsBaselineReset = true }
        reconfigure()
    }

    /// Feeds the menu bar from `recorder` (nil: reads on its own, as without the recorder).
    func setRecorder(_ recorder: SystemRecorder?) {
        guard recorder !== self.recorder else { return }
        if let previous = self.recorder {
            previous.setMenuBarFeed(metric: nil, generation: generation) { _, _ in }
            // The own readers' baselines are as old as the time the recorder fed the menu bar.
            needsBaselineReset = true
        }
        self.recorder = recorder
        reconfigure()
    }

    func setSleeping(_ sleeping: Bool) {
        guard sleeping != self.sleeping else { return }
        self.sleeping = sleeping
        reconfigure()
    }

    /// Low Power Mode changed: the interval may have changed.
    func powerStateChanged() { reconfigure() }

    /// Final stop at termination; nothing restarts afterwards.
    func stop() {
        stopped = true
        reconfigure()
    }

    /// Asks for one extra read now, if sampling is on. Used by tests to step the sampler.
    func readNow() { engine.readNow() }

    private func reconfigure() {
        generation += 1
        let wanted = stopped ? nil : SamplingPolicy.menuBarInterval(
            metric: metric, isSleeping: sleeping, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        let fed = wanted != nil && recorder != nil
        let interval = fed ? nil : wanted
        self.interval = interval
        isFed = fed
        let resetsBaseline = interval != nil && needsBaselineReset
        if resetsBaseline { needsBaselineReset = false }
        engine.apply(LoadSamplingPlan(generation: generation, metric: metric, interval: interval,
                                      resetsBaseline: resetsBaseline))
        recorder?.setMenuBarFeed(metric: fed ? metric : nil, generation: generation) { [weak self] reading, generation in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.receive(reading, generation: generation) }
            }
        }
    }

    /// A result from before a restart or metric change is discarded.
    private func receive(_ reading: MenuBarReading, generation: Int) {
        guard generation == self.generation, interval != nil || isFed else { return }
        self.reading = reading
    }
}
