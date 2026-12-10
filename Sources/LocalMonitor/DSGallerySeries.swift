import SwiftUI

// Gallery sheets f and g: the time-series instruments with full, sparse and empty data, the
// heat strip and the power-flow schematic in its forms. The sample series are computed, so
// the sheets are identical from run to run.

extension DSGallery {
    // MARK: Sample series

    /// A repeatable pseudo-random number in 0…1 for a sample index.
    static func noise(_ index: Int, seed: Int) -> Double {
        var value = UInt64(truncatingIfNeeded: index) &* 0x9E37_79B9_7F4A_7C15 &+ UInt64(truncatingIfNeeded: seed) &* 0xBF58_476D_1CE4_E5B9
        value ^= value >> 31
        value = value &* 0x94D0_49BB_1331_11EB
        value ^= value >> 29
        return Double(value % 100_000) / 100_000
    }

    static func bump(_ t: Double, at center: Double, width: Double) -> Double {
        let d = (t - center) / width
        return exp(-d * d)
    }

    /// CPU load like the mockup's: about 23 % with a burst to 65 % and a smaller one after it.
    /// `shift` moves the window along, for the timing runs.
    static func cpuSeries(count: Int = 60, shift: Int = 0) -> [Double?] {
        (0..<count).map { index -> Double? in
            let t = Double((index + shift) % 60) / 59
            let base = 22 + 5 * sin(t * 9) + 3 * noise(index + shift, seed: 1)
            let burst = 42 * bump(t, at: 0.60, width: 0.055) + 22 * bump(t, at: 0.83, width: 0.04)
            return min(100, max(0, base + burst - 6 * t))
        }
    }

    /// Memory used in bytes: a slow climb from 5.4 to 5.7 GB.
    static func memorySeries(count: Int = 60, shift: Int = 0) -> [Double?] {
        (0..<count).map { index -> Double? in
            let t = Double((index + shift) % 60) / 59
            return (5.4 + 0.31 * t + 0.02 * noise(index + shift, seed: 2)) * sampleGB
        }
    }

    static func downloadSeries(count: Int = 60, shift: Int = 0) -> [Double?] {
        (0..<count).map { index -> Double? in
            let t = Double((index + shift) % 60) / 59
            let plateau = 3.6 * bump(t, at: 0.22, width: 0.07) + 2.9 * bump(t, at: 0.72, width: 0.1) + 2.2 * bump(t, at: 0.92, width: 0.08)
            return (0.25 + plateau + 0.25 * noise(index + shift, seed: 3)) * sampleMB
        }
    }

    static func uploadSeries(count: Int = 60, shift: Int = 0) -> [Double?] {
        (0..<count).map { index -> Double? in
            let t = Double((index + shift) % 60) / 59
            let burst = 250 * bump(t, at: 0.46, width: 0.04) + 120 * bump(t, at: 0.9, width: 0.07)
            return (40 + burst + 25 * noise(index + shift, seed: 4)) * 1024
        }
    }

    static func gpuSeries(count: Int = 60, peak: Double = 30, shift: Int = 0) -> [Double?] {
        (0..<count).map { index -> Double? in
            let t = Double((index + shift) % 60) / 59
            return 2 + 4 * noise(index + shift, seed: 5) + peak * bump(t, at: 0.42, width: 0.07) + peak * 0.35 * bump(t, at: 0.8, width: 0.03)
        }
    }

    /// Battery power in watts: discharging at about 7 W, then plugged in and charging.
    static func batterySeries(count: Int = 60, shift: Int = 0) -> [Double?] {
        (0..<count).map { index -> Double? in
            let position = (index + shift) % 60
            if position < 21 { return -7.2 - 1.1 * noise(index + shift, seed: 6) }
            if position == 21 { return nil }
            let t = Double(position - 22) / 37
            return 18.6 + 9.5 * exp(-t * 3.2) - (position == 22 ? 9 : 0) + 0.3 * noise(index + shift, seed: 7)
        }
    }

    /// Load history of one core.
    static func coreSeries(core: Int, level: Double, count: Int = 60, shift: Int = 0) -> [Double?] {
        (0..<count).map { index -> Double? in
            let t = Double((index + shift) % 60) / 59
            // Mostly idle with two bursts, the way real cores look: a strip that is evenly
            // half-loaded would show the eight steps as one flat wash.
            let wave = 0.5 + 0.5 * sin(t * (5 + Double(core)) + Double(core) * 1.7)
            let scale = level / 65
            let first = 88 * scale * bump(t, at: 0.30 + 0.04 * Double(core % 4), width: 0.075)
            let second = 52 * scale * bump(t, at: 0.76 - 0.05 * Double(core % 3), width: 0.05)
            let tail = level * 0.45 * bump(t, at: 1.0, width: 0.07)
            return min(100, max(0, level * 0.18 * wave + first + second + tail + 7 * noise(index + shift, seed: 20 + core)))
        }
    }

    /// The newest 34 samples of a series with a five-sample hole and one isolated sample:
    /// a window that is not full yet and has missing readings.
    static func sparse(_ series: [Double?]) -> [Double?] {
        var result = Array(series.suffix(34))
        for index in result.indices where (9...13).contains(index) || index == 20 || index == 22 {
            result[index] = nil
        }
        return result
    }

    static func performanceRows(shift: Int = 0) -> [[Double?]] {
        [41.0, 35, 28, 19].enumerated().map { coreSeries(core: $0.offset, level: $0.element * 1.6, shift: shift) }
    }

    static func efficiencyRows(shift: Int = 0) -> [[Double?]] {
        [22.0, 17, 13, 9].enumerated().map { coreSeries(core: $0.offset + 4, level: $0.element * 1.5, shift: shift) }
    }
}

// MARK: - Sheet f: time series

/// A scope trace with its hero read-out to the left, the way the page composes them.
private struct DSGalleryScopeRow: View {
    let value: String?
    let unit: String
    var sub: String? = nil
    let samples: [Double?]
    var scale: DSScopeScale = .percent
    var size: DSScopeSize = .system
    var hovered: Int? = nil
    let label: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            DSReadout(value: value, unit: unit, sub: sub, width: size == .system ? 84 : 132)
                .frame(width: size == .system ? 84 : 132, alignment: .leading)
            DSScopeTrace(samples: samples, scale: scale, size: size, label: label)
                .overlay { DSChartCrosshair.scope(samples: samples, scale: scale, size: size, hovered: hovered, onHover: { _ in }) }
        }
    }
}

private struct DSGalleryNetworkRow: View {
    let download: [Double?]
    let upload: [Double?]
    var hovered: Int? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            DSRateReadout(download: download.last ?? nil, upload: upload.last ?? nil)
            DSMirrorChart(download: download, upload: upload)
                .overlay { DSChartCrosshair.mirror(download: download, upload: upload, hovered: hovered, onHover: { _ in }) }
        }
    }
}

extension DSGallery {
    static func seriesSheet() -> DSGallerySheet {
        let content = VStack(alignment: .leading, spacing: 0) {
            cpuSection()
            memorySection()
            networkSection()
            gpuSection()
            batterySection()
        }
        return DSGallerySheet(name: "f-series", title: "f · time series", content: AnyView(content))
    }

    private static func cpuSection() -> some View {
        let cpu = cpuSeries()
        let hovered = 38
        let reading = DSChartHover.reading(index: hovered, series: [cpu])
        let cpuLabel = tr("CPU usage", "CPU 使用率")
        return DSSection(showsRule: false) {
            DSSectionHeader("CPU", meta: [.reading(nil, DSChartHover.readout(reading, interval: 2, unit: .percent), strong: true)])
            DSGalleryScopeRow(value: "23", unit: "%", samples: cpu, hovered: hovered, label: cpuLabel)
            DSGalleryNote("DSScopeTrace .system 296 × 62 · 60 samples · pointer on sample 38: DSChartCrosshair + header read-out")
            DSGalleryScopeRow(value: "23", unit: "%", samples: sparse(cpu), label: cpuLabel)
            DSGalleryNote("34 samples, right-aligned · 5 missing: the line breaks · one isolated sample is a dot")
            DSGalleryScopeRow(value: nil, unit: "%", samples: Array(cpu.prefix(48)) + [nil, nil], label: cpuLabel)
            DSGalleryNote("newest readings missing: no end dot, no read-out")
            DSGalleryScopeRow(value: "23", unit: "%", samples: [23], label: cpuLabel)
            DSGalleryNote("one sample: grid and labels only, until two samples exist")
        }
    }

    private static func memorySection() -> some View {
        let memory = memorySeries()
        let scale = DSScopeScale.memory(totalBytes: 8 * sampleGB)
        let sub = "\(tr("of", "共")) 8.00 GB · 71%"
        let label = tr("Memory used", "已用内存")
        return DSSection {
            DSSectionHeader(tr("Memory used", "已用内存"), meta: [
                .level(tr("pressure", "压力"), .pressure(level: 1), word: tr("normal", "正常")),
                DSMetaItem(key: tr("swap", "交换"), values: [.init(text: "1.21", strong: true), .init(text: "/ 2.00 GB")]),
            ])
            DSGalleryScopeRow(value: "5.71", unit: "GB", sub: sub, samples: memory, scale: scale, size: .memory, label: label)
            DSGalleryNote("DSScopeTrace .memory 248 × 52 · always 0…total (8G / 4G / 0)")
            DSGalleryScopeRow(value: "5.71", unit: "GB", sub: sub, samples: sparse(memory), scale: scale, size: .memory,
                              hovered: 30, label: label)
            DSGalleryNote("sparse with gaps · pointer on sample 30")
            DSGalleryScopeRow(value: nil, unit: "GB", samples: [], scale: DSScopeScale.memory(totalBytes: 36 * sampleGB),
                              size: .memory, label: label)
            DSGalleryNote("no samples, 36 GB machine: grid with 36G / 18G / 0")
        }
    }

    private static func networkSection() -> some View {
        let down = downloadSeries()
        let up = uploadSeries()
        let hovered = 44
        let aligned = DSChartHover.reading(index: hovered, series: [down, up])
        let quiet: [Double?] = up.map { sample -> Double? in sample.map { $0 / 30 } }
        return DSSection {
            DSSectionHeader(tr("Network", "网络"), meta: [
                .reading(nil, DSChartHover.readout(aligned, interval: 2, unit: .rate, prefixes: ["↓", "↑"]), strong: true),
            ])
            DSGalleryNetworkRow(download: down, upload: up, hovered: hovered)
            DSGalleryNote("DSRateReadout 104 × 46 + DSMirrorChart 276 × 46 · each half on its own nice ceiling")
            DSGalleryNetworkRow(download: sparse(down), upload: sparse(quiet))
            DSGalleryNote("sparse with gaps · upload below 10 KB/s keeps the 10K floor")
            DSGalleryNetworkRow(download: Array(down.suffix(20)), upload: [])
            DSGalleryNote("upload not read: that half and its read-out row are absent")
            DSGalleryNetworkRow(download: [], upload: [])
            DSGalleryNote("no rates yet: the baseline only, read-out column stays 104 pt")
        }
    }

    private static func gpuSection() -> some View {
        let label = tr("GPU usage", "GPU 使用率")
        return DSSection {
            DSSectionHeader("GPU", meta: [.note("DSDotMatrix 186 × 20 · 46 × 5")])
            HStack(alignment: .top, spacing: DSGrid.gutter + 2) {
                VStack(alignment: .leading, spacing: 0) {
                    DSDotMatrix(samples: gpuSeries(), label: label)
                    DSGalleryNote("peak 32 %: ceiling 50")
                    DSDotMatrix(samples: gpuSeries(peak: 9), label: label)
                    DSGalleryNote("peak 15 %: ceiling 25")
                }
                VStack(alignment: .leading, spacing: 0) {
                    DSDotMatrix(samples: gpuSeries(peak: 80), label: label)
                    DSGalleryNote("peak 86 %: ceiling 100")
                    DSDotMatrix(samples: sparse(gpuSeries()), label: label)
                    DSGalleryNote("34 samples with gaps")
                }
            }
            DSDotMatrix(samples: [], label: label)
            DSGalleryNote("(no utilisation: nothing above this line)")
        }
    }

    private static func batterySection() -> some View {
        let battery = batterySeries()
        let hovered = 12
        let reading = DSChartHover.reading(index: hovered, series: [battery])
        let scaled: [Double?] = battery.map { sample -> Double? in sample.map { $0 * 3.1 } }
        let flat: [Double?] = [Double?](repeating: -6.4, count: 20) + [Double?](repeating: 0, count: 4)
        return DSSection {
            DSSectionHeader(tr("Battery power", "电池功率"), meta: [
                .note(tr("2 min · W", "2 分钟 · W")),
                .reading(nil, DSChartHover.readout(reading, interval: 5, unit: .watts), strong: true),
            ])
            DSSignedHistory(samples: battery)
                .overlay { DSChartCrosshair.signed(samples: battery, hovered: hovered, onHover: { _ in }) }
            HStack {
                DSSignedLegend()
                Spacer(minLength: 0)
                DSMetaLine(items: [.note(tr("plugged in 1:16 ago", "1:16 前接入电源"))])
            }
            DSGalleryNote("DSSignedHistory 388 × 52 · ±30 W · sign change and a missing sample break the line")
            DSSignedHistory(samples: sparse(scaled))
            DSGalleryNote("sparse · peak 87 W: ±100")
            DSSignedHistory(samples: flat)
            DSGalleryNote("discharging at 6.4 W, then no flow: ±10, zero is the baseline alone")
            DSSignedHistory(samples: [])
            DSGalleryNote("no samples: the zero line only (no scale without data)")
        }
    }
}

// MARK: - Sheet g: heat strip and power flow

extension DSGallery {
    static func flowSheet() -> DSGallerySheet {
        let content = VStack(alignment: .leading, spacing: 0) {
            heatSection()
            heatVariantsSection()
            flowSection()
            flowDegradedSection()
        }
        return DSGallerySheet(name: "g-heat-flow", title: "g · heat strip + power flow", content: AnyView(content))
    }

    private static func heatSection() -> some View {
        let performance = performanceRows()
        let efficiency = efficiencyRows()
        return DSSection(showsRule: false) {
            DSSectionHeader(tr("Per core", "各核心"), meta: [.note(tr("2 min", "2 分钟"))]) { DSHeatLegend() }
            DSHeatStrip(performance: performance, efficiency: efficiency)
            DSGalleryNote("DSHeatStrip 4P + 4E · 388 × 83 · 60 samples × 8 accent steps · DSHeatLegend in the header")
            DSHeatStrip(performance: performance.map { sparse($0) }, efficiency: efficiency.map { sparse($0) })
            DSGalleryNote("34 samples with gaps: a missing sample is a missing cell")
        }
    }

    private static func heatVariantsSection() -> some View {
        let six: [[Double?]] = (0..<6).map { coreSeries(core: $0, level: 30 + Double($0) * 9) }
        let ten: [[Double?]] = (0..<10).map { coreSeries(core: $0, level: 70 - Double($0) * 5) }
        let four: [[Double?]] = (0..<4).map { coreSeries(core: $0 + 10, level: 18) }
        let sixteen: [[Double?]] = (0..<16).map { coreSeries(core: $0, level: 20 + Double(($0 * 37) % 60)) }
        let eight: [[Double?]] = (0..<8).map { coreSeries(core: $0 + 16, level: 14) }
        return DSSection {
            DSHeatStrip(cores: six)
            DSGalleryNote("no P/E split: C1…C6, one group")
            DSHeatStrip(performance: ten, efficiency: four)
            DSGalleryNote("10P + 4E: more than 10 rows are 8 pt apart")
            DSHeatStrip(performance: sixteen, efficiency: eight)
            DSGalleryNote("16P + 8E (> 16 cores): one row per cluster, its mean load")
            DSHeatStrip(performance: [], efficiency: [])
            DSGalleryNote("(no per-core data: nothing above this line)")
        }
    }

    private static func flowSection() -> some View {
        DSSection {
            DSSectionHeader(tr("Power flow", "功率流向"), meta: [.note("USB-C PD · 20.0 V"), .note(tr("updated 14:32:08", "更新于 14:32:08"))])
            DSPowerFlow(adapterMaxWatts: 67, systemWatts: 14.2, batteryWatts: 18.6, onBattery: false)
            DSGalleryNote("DSPowerFlow 388 × 58 · adapter → system + battery (charging)")
            DSPowerFlow(adapterMaxWatts: nil, systemWatts: 11.8, batteryWatts: -11.8, onBattery: true)
            DSGalleryNote("on battery: battery → system, one neutral arrow")
            DSPowerFlow(adapterMaxWatts: 96, systemWatts: 21.4, batteryWatts: 0, onBattery: false)
            DSGalleryNote("full battery on the adapter: dotted branch, no arrow")
        }
    }

    private static func flowDegradedSection() -> some View {
        DSSection {
            DSPowerFlow(adapterMaxWatts: 30, systemWatts: 38.5, batteryWatts: -9.2, onBattery: false)
            DSGalleryNote("adapter too small: the battery branch turns neutral and points out of the battery")
            DSPowerFlow(adapterMaxWatts: 67, systemWatts: nil, batteryWatts: 18.6, onBattery: false)
            DSGalleryNote("no system reading: adapter → battery, straight wire")
            DSPowerFlow(adapterMaxWatts: 140, systemWatts: 9.6, batteryWatts: nil, onBattery: false)
            DSGalleryNote("desktop or no battery reading: adapter → system")
            DSPowerFlow(adapterMaxWatts: nil, systemWatts: 14.2, batteryWatts: 18.6, onBattery: false)
            DSGalleryNote("no adapter reading: no flow to draw, two plain tiles")
            DSPowerFlow(adapterMaxWatts: 67, systemWatts: nil, batteryWatts: nil, onBattery: false)
            DSGalleryNote("one node left: a plain tile")
            DSPowerFlow(adapterMaxWatts: nil, systemWatts: nil, batteryWatts: nil, onBattery: true)
            DSGalleryNote("(no reading: nothing above this line)")
        }
    }
}
