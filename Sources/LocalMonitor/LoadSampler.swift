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

/// The half of `LoadSampler` that lives on its serial queue: the reader, the timer and the
/// decision whether a read is worth waking the main thread for. Everything except `readCount`
/// is touched only on `queue`.
private final class LoadSamplingEngine: @unchecked Sendable {
    let queue = DispatchQueue(label: "local.monitor.menubar-load", qos: .utility)
    private let read: () -> SystemLoadSample
    private let resetBaseline: () -> Void
    private var timer: DispatchSourceTimer?
    /// The early reads of the current plan that have not run yet.
    private var earlyReads: [DispatchWorkItem] = []
    private var plan = LoadSamplingPlan(generation: 0, metric: .iconOnly, interval: nil, resetsBaseline: false)
    /// False until the current plan has delivered its first read.
    private var hasDelivered = false
    /// The displayed value the main actor was last told about (nil is the placeholder).
    private var deliveredPercent: Int?
    private let countLock = NSLock()
    private var reads = 0
    /// Called on `queue` with a sample whose displayed value differs from the previous one.
    var deliver: (@Sendable (SystemLoadSample, _ generation: Int) -> Void)?

    init(read: (() -> SystemLoadSample)?) {
        if let read {
            self.read = read
            resetBaseline = {}
        } else {
            let reader = SystemLoadReader()
            self.read = { reader.read() }
            resetBaseline = { reader.resetBaseline() }
        }
    }

    /// Reads taken so far; safe to call from any thread.
    var readCount: Int {
        countLock.lock()
        defer { countLock.unlock() }
        return reads
    }

    func apply(_ plan: LoadSamplingPlan) {
        queue.async { [self] in
            timer?.cancel()
            timer = nil
            earlyReads.forEach { $0.cancel() }
            earlyReads = []
            self.plan = plan
            hasDelivered = false
            guard let interval = plan.interval else { return }
            if plan.resetsBaseline { resetBaseline() }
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
    /// read of a plan and when the whole percent shown for the selected metric changes.
    private func readOnce(generation: Int) {
        guard generation == plan.generation, plan.interval != nil else { return }
        let sample = read()
        countLock.lock()
        reads += 1
        countLock.unlock()
        let displayed = StatusItemPresentation.displayedPercent(metric: plan.metric, load: sample)
        if hasDelivered, deliveredPercent == displayed { return }
        hasDelivered = true
        deliveredPercent = displayed
        deliver?(sample, generation)
    }
}

/// Background CPU / memory sampling for the menu bar title. Runs only while the selected
/// metric needs it (`SamplingPolicy.menuBarInterval`), pauses across sleep, and never runs two
/// reads at once. Battery and icon-only modes leave it idle.
///
/// The timer and the reads live on a utility queue, not on the main run loop. Each read is
/// reduced there to the whole percent the menu bar would show, and the main actor is woken
/// only when that number changes. A sample that would redraw the same title never reaches the
/// main thread, so in memory mode (and on an idle Mac in CPU mode) most ticks cost a few
/// microseconds on an efficiency core instead of a status item redraw.
@MainActor
final class LoadSampler: ObservableObject {
    /// The sample behind the value currently shown: the first read of a sampling session and
    /// then every read whose displayed percent differs from the previous one. Nil until the
    /// first read of the session, and whenever sampling is off for the selected metric.
    @Published private(set) var sample: SystemLoadSample?
    private let engine: LoadSamplingEngine
    private var metric: MenuBarMetric = .iconOnly
    private var sleeping = false
    private var stopped = false
    /// The CPU baseline must be reset before the next session's first read: set initially and
    /// whenever sampling is switched off by the metric, so a stale baseline never averages
    /// over the time the menu bar showed something else. Sleep and Low Power Mode keep it.
    private var needsBaselineReset = true
    private var generation = 0
    private(set) var interval: TimeInterval?

    /// `read` replaces the system reader in tests; it is called on the sampling queue.
    init(read: (() -> SystemLoadSample)? = nil) {
        engine = LoadSamplingEngine(read: read)
        engine.deliver = { [weak self] sample, generation in
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.receive(sample, generation: generation) }
            }
        }
    }

    var isRunning: Bool { interval != nil }

    /// Reads taken on the sampling queue so far, including those that changed nothing.
    var readCount: Int { engine.readCount }

    func update(metric: MenuBarMetric) {
        guard metric != self.metric else { return }
        self.metric = metric
        if !metric.needsLoadSampling {
            sample = nil
            needsBaselineReset = true
        }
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
        let interval = stopped ? nil : SamplingPolicy.menuBarInterval(
            metric: metric, isSleeping: sleeping, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        self.interval = interval
        let resetsBaseline = interval != nil && needsBaselineReset
        if resetsBaseline { needsBaselineReset = false }
        engine.apply(LoadSamplingPlan(generation: generation, metric: metric, interval: interval,
                                      resetsBaseline: resetsBaseline))
    }

    /// A result from before a restart or metric change is discarded.
    private func receive(_ sample: SystemLoadSample, generation: Int) {
        guard generation == self.generation, interval != nil else { return }
        self.sample = sample
    }
}
