import Foundation

/// `SamplingDemand.page(_:)` must say exactly what `SamplingPolicy` does for each tab, so the
/// standard panel reads the same whichever of the two it asks.
@MainActor
func runSamplingDemandChecks(_ check: (Bool, String) -> Void) {
    for page in MonitorPage.allCases {
        let demand = SamplingDemand.page(page)
        let tag = page.rawValue
        let system = SamplingPolicy.systemInterval(panelVisible: true, page: page, isSleeping: false, lowPower: false) != nil
        check(demand.system == system, "demand (\(tag)): system reads as the policy says")
        let sweeps = SamplingPolicy.processTickDivisor(page: page) != nil
        check((demand.processes != nil) == sweeps, "demand (\(tag)): process sweeps as the policy says")
        let extras = SamplingPolicy.readsSystemExtras(page: page, sinceLastRead: nil, lowPower: false, opening: true)
        check(demand.link == extras && demand.sensors == extras, "demand (\(tag)): Wi-Fi and temperatures as the policy says")
        let accessories = SamplingPolicy.accessoryInterval(panelVisible: true, page: page, isSleeping: false, lowPower: false) != nil
        check(demand.accessories == accessories, "demand (\(tag)): accessories as the policy says")
        let battery = SamplingPolicy.batteryInterval(panelVisible: true, page: page, isSleeping: false, lowPower: false,
                                                     hasBattery: true) != nil
        check(demand.power == battery, "demand (\(tag)): battery timer as the policy says")
        let devices = SamplingPolicy.monitorsDevices(panelVisible: true, page: page, isSleeping: false)
        check(demand.devices == devices && demand.peripherals == devices, "demand (\(tag)): devices and peripherals as the policy says")
    }
    check(SamplingDemand.page(.memory).processes == .list && SamplingDemand.page(.system).processes == .tops,
          "demand: the Memory tab sweeps as a list, the System tab for its top lines")
    let mixed = SamplingDemand.page(.system).union(SamplingDemand(devices: true))
    check(mixed.system && mixed.devices && !mixed.power && mixed.processes == .tops,
          "demand: a device block on a system tab adds the device reads and nothing else")
    check(SamplingDemand.page(.system).union(.page(.memory)).processes == .list, "demand: the faster process cadence wins")
    check(!SamplingDemand.page(.system).activity && SamplingDemand.page(.memory).activity,
          "demand: only the Memory tab reads the activity counters, for the note that counts threads")
    check(SamplingDemand.union([SamplingDemand]()) == .none && SamplingDemand.none.isEmpty, "demand: an empty tab reads nothing")
}
