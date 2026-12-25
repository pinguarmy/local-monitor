import Foundation
import SystemCore
import BatteryCore

// The part B readers of the core (host info, Wi-Fi link, experimental temperatures, accessory
// batteries; whole-Mac power arrives inside the battery snapshot) and the pure mappings from
// their snapshots to the panel's seams (`ExtraReadings`). Which tab triggers which read, and
// how often, is decided in `MonitorModel` with the rules in `SamplingPolicy`.

// MARK: - Mappings (pure)

extension HostSummary {
    /// The header chip's name and the line the chip copies (FINAL-SPEC O3): chip, cores,
    /// installed memory, the macOS version from `operatingSystemVersion` with its build, and
    /// the model id ("Apple M2 · 4P+4E · 8 GB · macOS 27.0.1 (26A434) · Mac14,2"). The build
    /// and the model id name a kind of Mac and a release, shared by every Mac of that model; each
    /// is kept only when it has that shape (`modelID`, `buildID`). Nothing personal: no
    /// computer, host or user name, no serial number, no hardware UUID.
    static func make(_ info: HostInfo, os: OperatingSystemVersion) -> HostSummary {
        let version = MachineFacts.osVersionText(os)
        let build = buildID(info.osBuild)
        let facts = MachineFacts(superCores: info.superCoreCount, performanceCores: info.performanceCoreCount, efficiencyCores: info.efficiencyCoreCount,
                                 logicalCores: info.logicalCoreCount, memoryBytes: info.memoryBytes,
                                 chipName: MachineFacts.appleChipName(info.chipName),
                                 osVersion: version.map { version in build.map { "\(version) (\($0))" } ?? version })
        let copy = [PanelChromeModel.copySummary(facts: facts, host: nil), modelID(info.modelIdentifier)]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return HostSummary(chipName: facts.chipName, copyText: copy.isEmpty ? nil : copy)
    }

    /// "Mac14,2", "MacBookPro18,3": letters then two numbers. Anything else is dropped.
    static func modelID(_ text: String?) -> String? {
        guard let text, text.range(of: #"^[A-Za-z]{2,24}[0-9]{1,3},[0-9]{1,3}$"#, options: .regularExpression) != nil
        else { return nil }
        return text
    }

    /// "26A434", "24B2083", "23F79a": a macOS build. Anything else is dropped.
    static func buildID(_ text: String?) -> String? {
        guard let text, text.range(of: #"^[0-9]{2}[A-Z][0-9]{1,5}[a-z]?$"#, options: .regularExpression) != nil
        else { return nil }
        return text
    }
}

extension WiFiLinkReading {
    /// Link quality of a connected interface; nil when Wi-Fi is off, not connected or absent.
    /// The reader never asks for a network name, so nothing here can carry one.
    static func make(_ snapshot: WiFiSnapshot) -> WiFiLinkReading? {
        guard snapshot.state == .connected, let link = snapshot.link else { return nil }
        let rate = link.transmitRateMbps.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        return WiFiLinkReading(rssiDBm: link.rssiDBm, transmitRateMbps: rate, channel: link.channelNumber)
    }
}

extension TemperatureReadings {
    /// Plausible readings (0…130 °C) of an available sensor reader; nil otherwise, so the
    /// temperature tiles are absent rather than empty.
    static func make(_ snapshot: TemperatureSnapshot) -> TemperatureReadings? {
        guard snapshot.status == .available else { return nil }
        func valid(_ value: Double?) -> Double? {
            value.flatMap { $0.isFinite && $0 > 0 && $0 <= 130 ? $0 : nil }
        }
        let soc = valid(snapshot.socCelsius)
        let ssd = valid(snapshot.storageCelsius)
        guard soc != nil || ssd != nil else { return nil }
        return TemperatureReadings(socCelsius: soc, ssdCelsius: ssd)
    }
}

extension SystemPowerReading {
    /// Telemetry older than this (by the driver's own update time) is not shown: the driver
    /// refreshes it every 13-60 s, so five minutes means it stopped.
    static let staleAfter: TimeInterval = 300

    /// The power flow's sample: the whole-Mac draw with the adapter's input and the battery's
    /// power of the same sample (each nil where the driver gave none in range); nil without a
    /// plausible draw or when the telemetry is stale at `now` (the battery read's time).
    static func make(_ telemetry: SystemPowerTelemetry?, now: Date) -> SystemPowerReading? {
        guard let telemetry, let watts = telemetry.systemLoadWatts, watts.isFinite, watts >= 0 else { return nil }
        if let updated = telemetry.updatedAt, now.timeIntervalSince(updated) > staleAfter { return nil }
        return SystemPowerReading(systemWatts: watts, adapterInputWatts: telemetry.adapterInputWatts,
                                  batteryWatts: telemetry.batteryWatts, updatedAt: telemetry.updatedAt)
    }
}

extension AccessoryReading {
    /// The accessory rows: nil when the reader is unavailable (no section), empty when it
    /// answered and found none. A row carries the kind and the accessory's name. Earbuds and a
    /// charging case with the same name become one row with L, R and C gauges; so do one pair
    /// of earbuds and one case without names. Otherwise the pairing is unknown and each stays a
    /// row of its own.
    static func make(_ snapshot: AccessoryBatterySnapshot) -> [AccessoryReading]? {
        guard snapshot.isAvailable else { return nil }
        var rows = snapshot.accessories.compactMap { accessory -> (kind: AccessoryKind, row: AccessoryReading)? in
            let sides = accessory.parts.sorted { $0.side == .left && $1.side == .right }
            var parts = sides.map { Part(key: $0.side == .left ? "L" : "R", percent: Double($0.percent)) }
            if parts.isEmpty, let percent = accessory.percent { parts = [Part(key: nil, percent: Double(percent))] }
            guard !parts.isEmpty else { return nil }
            return (accessory.kind, AccessoryReading(id: accessory.id, kind: accessory.kind.rawValue, parts: parts,
                                                     name: accessory.name))
        }
        // Earbuds and their case by name: the case's gauge joins the earbuds' row.
        var index = 0
        while index < rows.count {
            let row = rows[index]
            if row.kind == .headphones, let name = row.row.name, row.row.parts.allSatisfy({ $0.key != nil }),
               !row.row.parts.contains(where: { $0.key == "C" }),
               let caseIndex = rows.firstIndex(where: { $0.kind == .chargingCase && $0.row.parts.count == 1
                   && caseName($0.row.name, belongsTo: name) }) {
                rows[index].row.parts.append(Part(key: "C", percent: rows[caseIndex].row.parts[0].percent))
                rows.remove(at: caseIndex)
                if caseIndex < index { index -= 1 }
            }
            index += 1
        }
        let earbuds = rows.indices.filter { index in
            rows[index].kind == .headphones && !rows[index].row.parts.contains { part in part.key == "C" }
        }
        let cases = rows.indices.filter { rows[$0].kind == .chargingCase }
        // Without names to go by, one pair and one case are joined; two named ones that differ are not.
        if earbuds.count == 1, cases.count == 1, rows[cases[0]].row.parts.count == 1,
           rows[earbuds[0]].row.parts.allSatisfy({ $0.key != nil }),
           rows[earbuds[0]].row.name == nil || rows[cases[0]].row.name == nil {
            rows[earbuds[0]].row.parts.append(Part(key: "C", percent: rows[cases[0]].row.parts[0].percent))
            rows.remove(at: cases[0])
        }
        return rows.map { $0.row }
    }

    /// A case belongs to earbuds of the same name, or of that name followed by "Case" or
    /// "Charging Case" (the system names the case of "X" "X Case"); case and spacing ignored.
    static func caseName(_ caseName: String?, belongsTo earbudsName: String) -> Bool {
        guard let caseName else { return false }
        let fold: (String) -> String = { $0.lowercased().trimmingCharacters(in: .whitespaces) }
        let full = fold(caseName), base = fold(earbudsName)
        guard !base.isEmpty, full.hasPrefix(base) else { return false }
        let rest = fold(String(full.dropFirst(base.count)))
        return rest.isEmpty || rest == "case" || rest == "charging case"
    }
}

// MARK: - Sources

/// Where the part B readings come from: the core readers in the app, fakes in the checks.
/// Every closure is called on `ExtrasSampler`'s serial queue only, never on the main thread;
/// `WiFiReader` and `TemperatureReader` are not thread-safe and live on that queue.
final class ExtraSources: @unchecked Sendable {
    let host: () -> HostInfo
    let wifi: () -> WiFiSnapshot
    let temperatures: () -> TemperatureSnapshot
    let resetTemperatures: () -> Void
    let accessories: () -> AccessoryBatterySnapshot

    init(host: @escaping () -> HostInfo, wifi: @escaping () -> WiFiSnapshot,
         temperatures: @escaping () -> TemperatureSnapshot, resetTemperatures: @escaping () -> Void = {},
         accessories: @escaping () -> AccessoryBatterySnapshot) {
        self.host = host
        self.wifi = wifi
        self.temperatures = temperatures
        self.resetTemperatures = resetTemperatures
        self.accessories = accessories
    }

    /// The core readers, each created by its first use on the sampling queue.
    static func live() -> ExtraSources {
        let readers = LiveExtraReaders()
        return ExtraSources(host: { HostInfoReader.read() }, wifi: { readers.wifi.read() },
                            temperatures: { readers.temperature.read() },
                            resetTemperatures: { readers.resetTemperature() },
                            accessories: { AccessoryBatteryReader().read() })
    }
}

/// The stateful readers; touched only on `ExtrasSampler`'s queue.
private final class LiveExtraReaders: @unchecked Sendable {
    lazy var wifi = WiFiReader()
    private var temperatureReader: TemperatureReader?
    var temperature: TemperatureReader {
        if let temperatureReader { return temperatureReader }
        let reader = TemperatureReader()
        temperatureReader = reader
        return reader
    }

    /// Drops the sensor connection (about 1 MB) and the sensor list.
    func resetTemperature() { temperatureReader?.reset() }
}

// MARK: - Sampler

/// One Wi-Fi link and temperature read, begun by `ExtrasSampler.beginJoinedLink`.
struct JoinedLinkRead: Sendable {
    fileprivate let sources: ExtraSources
    fileprivate let queue: DispatchQueue
    fileprivate let wifi: Bool
    fileprivate let temperatures: Bool

    /// The reads, on the sampler's queue (the readers live there); the calling queue waits.
    /// Never call this on the main thread or on that queue.
    func run() -> JoinedLinkResult {
        queue.sync { perform() }
    }

    /// The reads themselves; only on the sampler's queue.
    fileprivate func perform() -> JoinedLinkResult {
        JoinedLinkResult(link: wifi ? WiFiLinkReading.make(sources.wifi()) : nil,
                         sensors: temperatures ? sources.temperatures() : nil)
    }
}

struct JoinedLinkResult: @unchecked Sendable {
    let link: WiFiLinkReading?
    let sensors: TemperatureSnapshot?
}

/// Runs the part B reads on one utility queue when `MonitorModel` asks, and writes the mapped
/// results into the `ExtrasStore`. No timer of its own except the one-shot that lets the
/// temperature reader go after its tab has been hidden for a while.
@MainActor
final class ExtrasSampler {
    private let queue = DispatchQueue(label: "local.monitor.extras", qos: .utility)
    private let sources: ExtraSources
    private let store: ExtrasStore
    private var hostRequested = false
    private var linkInFlight = false
    private var accessoriesInFlight = false
    /// The sensor reader said this Mac has none it can read (Intel, the x86_64 build).
    private(set) var temperaturesUnsupported = false
    private var temperatureReset: Timer?
    private var temperaturesOpen = false
    private(set) var hostReadCount = 0
    private(set) var linkReadCount = 0
    private(set) var accessoryReadCount = 0
    /// When the latest Wi-Fi / temperature read was requested (system uptime).
    private(set) var lastLinkReadAt: TimeInterval?
    /// Whether that read included the Wi-Fi link.
    private(set) var lastLinkHadWiFi = false

    init(store: ExtrasStore, sources: ExtraSources) {
        self.store = store
        self.sources = sources
    }

    /// Host facts never change while the app runs: read once, the first time the panel shows.
    func readHostOnce() {
        guard !hostRequested else { return }
        hostRequested = true
        let os = ProcessInfo.processInfo.operatingSystemVersion
        queue.async { [sources, weak self] in
            let info = sources.host()
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.hostReadCount += 1
                // Mapped here: the summary's words follow the app's language.
                let summary = HostSummary.make(info, os: os)
                self.store.update { $0.host = summary }
            }
        }
    }

    /// One Wi-Fi link and temperature read. `wifi` false clears the Wi-Fi value (the Network
    /// section does not show it then, and a value kept from before would reappear stale when
    /// Wi-Fi is the named interface again); `temperatures` false leaves the sensors alone.
    /// `isWanted` decides, when the result is back, whether its tab is still shown; a result
    /// for a hidden tab is dropped.
    func readLink(wifi: Bool, temperatures: Bool = true, isWanted: @escaping @MainActor () -> Bool) {
        guard let read = beginJoinedLink(wifi: wifi, temperatures: temperatures) else { return }
        queue.async { [weak self] in
            let result = read.perform()
            Task { @MainActor [weak self] in
                self?.finishJoinedLink(read, result: result, isWanted: isWanted())
            }
        }
    }

    /// Starts a link read whose reads the caller runs (`JoinedLinkRead.run`, on the system
    /// sampling queue after that tick's system read) and hands back with `finishJoinedLink` in
    /// the same main-thread turn as the system snapshot. Nil when nothing is to be read or a
    /// read is still running.
    func beginJoinedLink(wifi: Bool, temperatures wanted: Bool = true) -> JoinedLinkRead? {
        let temperatures = wanted && !temperaturesUnsupported
        guard !linkInFlight, wifi || temperatures else { return nil }
        cancelTemperatureReset()
        linkInFlight = true
        lastLinkReadAt = ProcessInfo.processInfo.systemUptime
        lastLinkHadWiFi = wifi
        if temperatures { temperaturesOpen = true }
        return JoinedLinkRead(sources: sources, queue: queue, wifi: wifi, temperatures: temperatures)
    }

    /// Publishes a link read; dropped when its tab is no longer shown (`isWanted` false).
    func finishJoinedLink(_ read: JoinedLinkRead, result: JoinedLinkResult, isWanted: Bool) {
        linkInFlight = false
        linkReadCount += 1
        if result.sensors?.status == .unsupported { temperaturesUnsupported = true }
        guard isWanted else { return }
        store.update { readings in
            readings.wifi = read.wifi ? result.link : nil
            if read.temperatures { readings.temperatures = result.sensors.flatMap(TemperatureReadings.make) }
        }
    }

    /// The temperature tiles were hidden: the sensor connection is dropped after
    /// `SamplingPolicy.temperatureResetDelay` unless they show again first.
    func scheduleTemperatureReset(after delay: TimeInterval = SamplingPolicy.temperatureResetDelay) {
        guard temperaturesOpen, temperatureReset == nil else { return }
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.temperatureReset = nil
                self.temperaturesOpen = false
                self.queue.async { [sources = self.sources] in sources.resetTemperatures() }
            }
        }
        timer.tolerance = delay * 0.2
        RunLoop.main.add(timer, forMode: .common)
        temperatureReset = timer
    }

    func cancelTemperatureReset() {
        temperatureReset?.invalidate()
        temperatureReset = nil
    }

    var isTemperatureResetScheduled: Bool { temperatureReset != nil }

    /// One accessory battery read; dropped when `isWanted` is false by the time it is back.
    /// `published` runs after a result was published.
    func readAccessories(isWanted: @escaping @MainActor () -> Bool, published: @escaping @MainActor () -> Void = {}) {
        guard !accessoriesInFlight else { return }
        accessoriesInFlight = true
        queue.async { [sources, weak self] in
            let rows = AccessoryReading.make(sources.accessories())
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.accessoriesInFlight = false
                self.accessoryReadCount += 1
                guard isWanted() else { return }
                self.store.update { $0.accessories = rows }
                published()
            }
        }
    }
}
