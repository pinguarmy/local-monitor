import Foundation
import SystemCore
import DeviceCore

// The activity readings, for the blocks that show them: sleep and wake, input idle, thermal
// pressure and the process and thread counts (`SystemActivityReader`), microphone and camera in
// use (`CaptureActivityReader`), GPU time per app (`GPUAppReader`) and each volume's purgeable
// space (`SystemReader(volumeUsageCapacity: true)`, which asks again only every 5 minutes).
// Read only while the visible content shows them (`SamplingDemand`), every 2 s (5 s in Low
// Power Mode), on a utility queue of their own, never on the main thread; mapped for display by
// `ActivityReadings` and `GPUAppReading`. What is no longer shown is dropped, never kept stale.

/// Where the activity readings come from: the core readers in the app, fakes in the checks.
/// Every closure is called on `ActivitySampler`'s queue only.
final class ActivitySources: @unchecked Sendable {
    let activity: () -> SystemActivity
    let capture: () -> CaptureActivity
    let gpuApps: () -> GPUAppSnapshot
    /// Forgets the GPU baseline: the next read starts a new window.
    let resetGPUApps: () -> Void
    /// The volumes with their usage capacities.
    let volumes: () -> [VolumeStats]?

    init(activity: @escaping () -> SystemActivity, capture: @escaping () -> CaptureActivity,
         gpuApps: @escaping () -> GPUAppSnapshot, resetGPUApps: @escaping () -> Void = {},
         volumes: @escaping () -> [VolumeStats]?) {
        self.activity = activity
        self.capture = capture
        self.gpuApps = gpuApps
        self.resetGPUApps = resetGPUApps
        self.volumes = volumes
    }

    /// The core readers, each created by its first use on the sampler's queue.
    static func live() -> ActivitySources {
        let readers = LiveActivityReaders()
        return ActivitySources(activity: { readers.activity.read() }, capture: { CaptureActivityReader.read() },
                               gpuApps: { readers.gpu.read() }, resetGPUApps: { readers.gpu.reset() },
                               volumes: { readers.volumes.read(parts: .volumes).volumes })
    }
}

/// The stateful readers; touched only on the sampler's queue.
private final class LiveActivityReaders: @unchecked Sendable {
    lazy var activity = SystemActivityReader()
    lazy var gpu = GPUAppReader()
    lazy var volumes = SystemReader(volumeUsageCapacity: true)
}

/// The activity readings as text (`ActivityReadings`), the busiest apps on the GPU and the
/// purgeable space of each volume. Empty (nil) for what is not read now.
@MainActor
final class ActivityStore: ObservableObject {
    @Published private(set) var readings = ActivityReadings()
    @Published private(set) var gpuApps: [GPUAppReading]?
    /// Purgeable space by volume id ("40.8 GB"), for the volumes that have some.
    @Published private(set) var purgeable: [String: String] = [:]

    func publish(_ readings: ActivityReadings) {
        if readings != self.readings { self.readings = readings }
    }

    func publish(gpuApps: [GPUAppReading]?) {
        if gpuApps != self.gpuApps { self.gpuApps = gpuApps }
    }

    func publish(purgeable: [String: String]) {
        if purgeable != self.purgeable { self.purgeable = purgeable }
    }
}

/// Runs the activity reads on one utility queue on a timer of its own while `MonitorModel` says
/// the visible content shows them (`configure`), and writes the mapped results into `store`.
@MainActor
final class ActivitySampler {
    let store = ActivityStore()
    private let queue = DispatchQueue(label: "local.monitor.activity", qos: .utility)
    private let sources: ActivitySources
    private var timer: Timer?
    /// What is read now: the visible content's demand while the timer runs, else nothing.
    private var demand = SamplingDemand.none
    private var inFlight = false
    private var system: SystemActivity?
    private var capture: CaptureActivity?
    /// Reads taken (the checks count them).
    private(set) var readCount = 0

    init(sources: ActivitySources) {
        self.sources = sources
    }

    var isRunning: Bool { timer != nil }

    /// The reads `demand` asks for every `interval` (nil: none). A reading that starts being
    /// shown is read at once, the GPU's a second time a quarter second later (its share needs
    /// two reads); one that stops being shown is dropped.
    func configure(interval: TimeInterval?, demand next: SamplingDemand) {
        let wanted = interval == nil ? SamplingDemand.none : next
        let added = SamplingDemand(activity: wanted.activity && !demand.activity, gpuApps: wanted.gpuApps && !demand.gpuApps,
                                   capture: wanted.capture && !demand.capture, purgeable: wanted.purgeable && !demand.purgeable)
        if demand.gpuApps && !wanted.gpuApps { queue.async { [sources] in sources.resetGPUApps() } }
        demand = wanted
        if !wanted.activity { system = nil }
        if !wanted.capture { capture = nil }
        publishActivity()
        if !wanted.gpuApps { store.publish(gpuApps: nil) }
        if !wanted.purgeable { store.publish(purgeable: [:]) }
        if timer?.timeInterval != interval {
            timer?.invalidate()
            timer = nil
            if let interval {
                let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated { self?.read() }
                }
                timer.tolerance = SamplingPolicy.tolerance(interval: interval)
                RunLoop.main.add(timer, forMode: .common)
                self.timer = timer
            }
        }
        guard added.readsActivity else { return }
        read()
        if added.gpuApps {
            let warmUp = Timer(timeInterval: SamplingPolicy.minimumDeltaWindow, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.read() }
            }
            RunLoop.main.add(warmUp, forMode: .common)
        }
    }

    private func read() {
        let wanted = demand
        guard wanted.readsActivity, !inFlight else { return }
        inFlight = true
        queue.async { [sources, weak self] in
            let system = wanted.activity ? sources.activity() : nil
            let capture = wanted.capture ? sources.capture() : nil
            let gpu = wanted.gpuApps ? sources.gpuApps() : nil
            let volumes = wanted.purgeable ? sources.volumes() : nil
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.finish(wanted, system: system, capture: capture, gpu: gpu, volumes: volumes)
                }
            }
        }
    }

    /// A result for what is no longer shown is dropped.
    private func finish(_ wanted: SamplingDemand, system: SystemActivity?, capture: CaptureActivity?, gpu: GPUAppSnapshot?,
                        volumes: [VolumeStats]?) {
        inFlight = false
        readCount += 1
        if wanted.activity && demand.activity { self.system = system }
        if wanted.capture && demand.capture { self.capture = capture }
        publishActivity()
        if wanted.gpuApps && demand.gpuApps { store.publish(gpuApps: GPUAppReading.make(gpu)) }
        if wanted.purgeable && demand.purgeable {
            var purgeable: [String: String] = [:]
            for volume in volumes ?? [] { purgeable[volume.id] = ActivityReadings.purgeable(volume) }
            store.publish(purgeable: purgeable)
        }
    }

    private func publishActivity() {
        store.publish(ActivityReadings.make(system: system, capture: capture, now: Date()))
    }
}

extension SamplingDemand {
    /// Whether the activity sampler has anything to read.
    var readsActivity: Bool { activity || gpuApps || capture || purgeable }
}
