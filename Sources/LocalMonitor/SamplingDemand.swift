import Foundation

/// What the visible content of the panel needs read.
///
/// The standard panel takes it from the visible tab (`page(_:)`, exactly the rules of
/// `SamplingPolicy`). A custom layout (developer mode) takes it from the blocks on its visible
/// tab: a device block placed on a system tab makes the device reads run while that tab shows,
/// and nothing else changes. Everything still stops when the panel closes, the display sleeps
/// or the screen locks; the background recorder is separate and unaffected.
struct SamplingDemand: Equatable, Sendable {
    /// How often the process list is swept while something shows it.
    enum Processes: Int, Equatable, Sendable, Comparable {
        /// The System tab's top lines: every third system tick.
        case tops = 0
        /// The Memory tab's table and map: at most every `SamplingPolicy.memoryProcessSpacing`.
        case list = 1

        static func < (lhs: Processes, rhs: Processes) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// The system snapshot (CPU, GPU, memory, disk, network) at the panel cadence, and the charts.
    var system = false
    /// The process sweep and its cadence; nil: no process reads.
    var processes: Processes?
    /// Wi-Fi link quality, read only next to a Wi-Fi interface.
    var link = false
    /// Processor and SSD temperatures.
    var sensors = false
    /// The Mac battery and power telemetry on its own timer.
    var power = false
    /// iPhones and iPads: the device subscription and its reads.
    var devices = false
    /// Bluetooth accessory batteries.
    var accessories = false
    /// USB devices, displays, audio devices, game controllers and the opt-in Bluetooth list.
    var peripherals = false
    /// Sleep and wake, input idle, thermal pressure, process and thread counts.
    var activity = false
    /// GPU time per app.
    var gpuApps = false
    /// Microphone and camera in use.
    var capture = false
    /// Each volume's purgeable space.
    var purgeable = false

    static let none = SamplingDemand()

    var isEmpty: Bool { self == .none }

    /// What each standard tab reads today. System and Memory read the activity counters too:
    /// the Uptime tile says since when the Mac is awake, the process table's note counts threads.
    static func page(_ page: MonitorPage) -> SamplingDemand {
        switch page {
        case .system: return SamplingDemand(system: true, processes: .tops, link: true, sensors: true, activity: true)
        case .memory: return SamplingDemand(system: true, processes: .list, activity: true)
        case .power: return SamplingDemand(power: true)
        case .devices: return SamplingDemand(devices: true, accessories: true, peripherals: true)
        }
    }

    /// Everything either needs; the faster process cadence wins.
    func union(_ other: SamplingDemand) -> SamplingDemand {
        let sweep: Processes?
        switch (processes, other.processes) {
        case let (left?, right?): sweep = max(left, right)
        case let (left?, nil): sweep = left
        case let (nil, right): sweep = right
        }
        return SamplingDemand(system: system || other.system, processes: sweep,
                              link: link || other.link, sensors: sensors || other.sensors,
                              power: power || other.power, devices: devices || other.devices,
                              accessories: accessories || other.accessories,
                              peripherals: peripherals || other.peripherals,
                              activity: activity || other.activity, gpuApps: gpuApps || other.gpuApps,
                              capture: capture || other.capture, purgeable: purgeable || other.purgeable)
    }

    /// The union of many, `none` for an empty list.
    static func union<S: Sequence>(_ demands: S) -> SamplingDemand where S.Element == SamplingDemand {
        demands.reduce(SamplingDemand.none) { $0.union($1) }
    }
}
