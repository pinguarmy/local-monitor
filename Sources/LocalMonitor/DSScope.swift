import SwiftUI

// The line instruments: scope trace (CPU, memory used), mirror chart (network) with its rate
// read-out, and the signed history (battery power). One Canvas each, drawn from an array of
// optional samples, oldest first. A gap between readings is drawn as a faint straight segment.

// MARK: - Scope trace

/// The fixed scale of a scope trace: its maximum, the three gutter labels and the unit.
struct DSScopeScale: Equatable {
    /// Value at the top grid line; the bottom is always zero.
    let maximum: Double
    /// Labels of the top, middle and bottom grid lines.
    let labels: [String]
    let unit: DSSeriesUnit

    /// 0…100 %.
    static let percent = DSScopeScale(maximum: 100, labels: ["100", "50", "0"], unit: .percent)

    /// 0…total memory in bytes, labelled "8G / 4G / 0". The scale never fits the data: a trace
    /// that sits high means the memory is full, not that the window was quiet.
    static func memory(totalBytes: Double) -> DSScopeScale {
        let top = DSFormat.compactBytes(totalBytes) ?? ""
        let middle = DSFormat.compactBytes(totalBytes / 2) ?? ""
        return DSScopeScale(maximum: totalBytes, labels: [top, middle, "0"], unit: .memory)
    }

    var isUsable: Bool { maximum.isFinite && maximum > 0 }
}

/// The sizes a scope trace comes in.
enum DSScopeSize: Equatable {
    /// System tab, CPU: 296 × 62 pt (plot 276 × 50, 20 pt gutter, 12 pt label row).
    case system
    /// Memory tab, memory used: 248 × 52 pt (plot 228 × 40).
    case memory
    /// A chart block of a custom layout: as wide as its block, the plot as high as it allows.
    case fitted(width: CGFloat, plotHeight: CGFloat)
}

/// Where things are in a scope trace; shared with the hover overlay.
struct DSScopeGeometry: Equatable {
    let size: CGSize
    /// Width of the plot; the rest of the width is the label gutter.
    let plotWidth: CGFloat
    /// y of the scale maximum.
    let top: CGFloat
    /// y of zero.
    let baseline: CGFloat
    let capacity: Int

    static let gutter: CGFloat = 20
    static let labelRow: CGFloat = 12

    static func make(_ size: DSScopeSize, capacity: Int = 60) -> DSScopeGeometry {
        let width: CGFloat
        let plotHeight: CGFloat
        switch size {
        case .system: (width, plotHeight) = (296, 50)
        case .memory: (width, plotHeight) = (248, 40)
        case .fitted(let fittedWidth, let fittedHeight): (width, plotHeight) = (max(80, fittedWidth), max(24, fittedHeight))
        }
        // The top line sits 3.5 pt inside the plot so a trace at 100 % keeps its full stroke.
        return DSScopeGeometry(size: CGSize(width: width, height: plotHeight + labelRow),
                               plotWidth: width - gutter, top: 3.5, baseline: plotHeight - 0.5,
                               capacity: max(2, capacity))
    }

    var layout: DSSeriesLayout { DSSeriesLayout(capacity: capacity, width: plotWidth) }

    /// Where the grid lines end: a little into the gutter so the end dot stands on them, but
    /// never into a label (1.5 pt clear of the widest). The labels are SF Mono digits and a unit
    /// letter, so their width is their length times the advance (`DSMono`); no text is shaped.
    func lineEnd(labels: [String]) -> CGFloat {
        let labelWidth = labels.map { DSMono.exactWidth(of: $0, size: DSSeriesText.gutterSize) }.max() ?? 0
        return max(plotWidth, min(plotWidth + 4, size.width - labelWidth - 1.5))
    }

    /// y of a value on a 0…`maximum` scale; values outside the scale are drawn at its edge.
    func y(_ value: Double, maximum: Double) -> CGFloat {
        guard maximum > 0, value.isFinite else { return baseline }
        let fraction = min(1, max(0, value / maximum))
        return baseline - CGFloat(fraction) * (baseline - top)
    }
}

/// An area line on a fixed scale with a dotted grid at 50 and 100 %, y labels in a right
/// gutter and time labels below. With a single reading only its "now" dot is drawn on the
/// grid. With an unusable scale (no total) nothing is drawn.
struct DSScopeTrace: View, Equatable {
    /// Oldest first; nil where a reading is missing. Only the newest `capacity` are used.
    let samples: [Double?]
    var scale: DSScopeScale = .percent
    var size: DSScopeSize = .system
    var axis: DSTimeAxis = .twoMinutes
    /// Samples across the plot (the 2-minute window at 2 s is 60).
    var capacity: Int = 60
    /// What the trace measures, for VoiceOver ("CPU usage").
    var label: String = ""
    @DSTheme() private var palette

    var body: some View {
        if scale.isUsable {
            let colors = palette
            let geometry = DSScopeGeometry.make(size, capacity: capacity)
            let window = DSSeries.window(samples, capacity: geometry.capacity)
            let currentScale = scale
            let currentAxis = axis
            Canvas { context, _ in
                Self.draw(&context, samples: window, scale: currentScale, geometry: geometry, colors: colors)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .overlay(alignment: .topLeading) {
                // The scale and time labels do not move with the samples: a layer of their own,
                // drawn on top as before, is not shaped again on every sample.
                DSScopeLabels(scale: currentScale, size: size, axis: currentAxis, capacity: geometry.capacity)
                    .equatable()
                    .allowsHitTesting(false)
            }
            .dsInstrument(label: label, value: DSSeriesStats.spoken(window, unit: scale.unit, window: axis.spokenWindow))
        }
    }

    /// The area, the grid and the trace; the labels and ticks are `DSScopeLabels`.
    private static func draw(_ context: inout GraphicsContext, samples: [Double?], scale: DSScopeScale,
                             geometry: DSScopeGeometry, colors: DSPalette) {
        let gridColor = colors.ink3.color(opacity: 0.7)
        let lineEnd = geometry.lineEnd(labels: scale.labels)
        let middle = DSSeriesLayout.crisp((geometry.top + geometry.baseline) / 2)
        let lines = DSSeries.polylines(samples, layout: geometry.layout) { geometry.y($0, maximum: scale.maximum) }
        let bridges = DSSeries.bridges(samples, layout: geometry.layout) { geometry.y($0, maximum: scale.maximum) }
        let hasTrace = DSSeries.presentCount(samples) >= 2
        let newest: Double? = samples.last ?? nil
        let accent = colors.accent

        context.drawLayer { layer in
            // Order: tinted area, then the grid on top of it (the inner 50 % rule stays a
            // dotted line through the tint instead of disappearing under it, as in the
            // mockups), then the baseline and the trace's line, then the end dot.
            layer.dsBridges(bridges, baseline: geometry.baseline, ink: accent, lineWidth: 1.5, fillOpacity: 0.14)
            if hasTrace {
                layer.dsTraceArea(lines, baseline: geometry.baseline, ink: accent, fillOpacity: 0.14)
            }
            layer.dsDotted(y: geometry.top, from: 0, to: lineEnd, color: gridColor)
            layer.dsDotted(y: middle, from: 0, to: lineEnd, color: gridColor)
            layer.dsLine(from: CGPoint(x: 0, y: geometry.baseline), to: CGPoint(x: lineEnd, y: geometry.baseline),
                         color: colors.color(.axis))
            if hasTrace { layer.dsTraceLine(lines, ink: accent, lineWidth: 1.5) }
            // The dot marks "now", from the first reading on: a window whose newest reading is
            // missing has none.
            if newest != nil, let point = lines.last?.last {
                layer.dsEndDot(at: point, color: accent.color)
            }
        }
    }
}

/// The gutter labels, the time ticks and their labels of a scope trace, in the same places the
/// trace would draw them. They depend on the scale and the axis only, so this layer is drawn
/// again only when those change.
struct DSScopeLabels: View, Equatable {
    let scale: DSScopeScale
    let size: DSScopeSize
    let axis: DSTimeAxis
    let capacity: Int
    @DSTheme() private var palette

    var body: some View {
        let colors = palette
        let geometry = DSScopeGeometry.make(size, capacity: capacity)
        let scale = scale
        let axis = axis
        Canvas { context, _ in
            Self.draw(&context, scale: scale, geometry: geometry, axis: axis, colors: colors)
        }
        .frame(width: geometry.size.width, height: geometry.size.height)
        .accessibilityHidden(true)
    }

    private static func draw(_ context: inout GraphicsContext, scale: DSScopeScale, geometry: DSScopeGeometry,
                             axis: DSTimeAxis, colors: DSPalette) {
        let labelColor = colors.color(.ink3)
        let right = geometry.size.width
        let middle = DSSeriesLayout.crisp((geometry.top + geometry.baseline) / 2)
        let rows: [CGFloat] = [geometry.top, middle, geometry.baseline]
        for (index, label) in scale.labels.prefix(3).enumerated() {
            context.dsGutterLabel(label, right: right, centerY: rows[index],
                                  limits: 4.5...(geometry.baseline - 3.5), color: labelColor)
        }

        var ticks = Path()
        let tickTop = geometry.baseline + 0.5
        for (index, label) in axis.labels.enumerated() {
            let x = axis.x(index: index, width: geometry.plotWidth)
            let tickX = min(geometry.plotWidth - 0.5, DSSeriesLayout.crisp(x))
            ticks.move(to: CGPoint(x: tickX, y: tickTop))
            ticks.addLine(to: CGPoint(x: tickX, y: tickTop + 3))
            let anchor: DSTextAnchor = index == 0 ? .leading : (index == axis.labels.count - 1 ? .trailing : .center)
            context.dsDraw(DSType.text(label, .tick, labelColor), x: x, baseline: geometry.size.height - 2, anchor: anchor)
        }
        context.stroke(ticks, with: .color(colors.color(.axis)), lineWidth: 1)
    }
}

// MARK: - Mirror chart

/// Geometry of the mirror chart: download above a centre baseline, upload below it.
enum DSMirrorGeometry {
    static let size = CGSize(width: 276, height: 46)
    static let plotWidth: CGFloat = 248
    /// y of the download ceiling, the baseline and the upload ceiling.
    static let top: CGFloat = 2.5
    static let center: CGFloat = 23.5
    static let bottom: CGFloat = 44.5

    static func layout(capacity: Int, width: CGFloat = size.width) -> DSSeriesLayout {
        DSSeriesLayout(capacity: capacity, width: width - (size.width - plotWidth))
    }

    /// The window of one direction; a rate cannot be negative, so a negative one is drawn as zero.
    static func rates(_ samples: [Double?], capacity: Int) -> [Double?] {
        DSSeries.window(samples, capacity: capacity).map { sample -> Double? in
            guard let sample else { return nil }
            return max(0, sample)
        }
    }

    /// y of a download rate under `ceiling`.
    static func yDownload(_ value: Double, ceiling: Double) -> CGFloat {
        guard ceiling > 0 else { return center }
        return center - CGFloat(min(1, max(0, value / ceiling))) * (center - top)
    }

    /// y of an upload rate under `ceiling`.
    static func yUpload(_ value: Double, ceiling: Double) -> CGFloat {
        guard ceiling > 0 else { return center }
        return center + CGFloat(min(1, max(0, value / ceiling))) * (bottom - center)
    }

    /// The ceiling of one half, or nil while that half has no sample and is therefore not
    /// drawn. Each half scales to its own window peak: these are two small charts sharing a
    /// time axis, not one chart with two axes, so each gutter label says its direction
    /// ("↓5M", "↑500K").
    static func ceiling(_ samples: [Double?]) -> Double? {
        guard DSSeries.presentCount(samples) >= 1 else { return nil }
        return DSNiceScale.rateCeiling(peak: DSSeries.peak(samples))
    }

    /// Whether a half marks its newest sample: its newest rate was read (from the first one on).
    static func hasEndDot(_ samples: [Double?]) -> Bool {
        guard let newest = samples.last else { return false }
        return newest != nil
    }

    /// "Download now 2.41 MB/s, peak 4.02 MB/s. Upload now 184 KB/s, peak 310 KB/s."
    static func spoken(download: [Double?], upload: [Double?]) -> String {
        var sentences: [String] = []
        if let text = DSSeriesStats.spokenPeak(download, unit: .rate) {
            sentences.append("\(DSStrings.download) \(text)\(DSStrings.sentenceEnd)")
        }
        if let text = DSSeriesStats.spokenPeak(upload, unit: .rate) {
            sentences.append("\(DSStrings.upload) \(text)\(DSStrings.sentenceEnd)")
        }
        return sentences.isEmpty ? DSStrings.noReadingsYet : sentences.joined(separator: DSStrings.sentenceGap)
    }
}

/// Network throughput as a mirror chart: download above the baseline in the accent, upload
/// below it in ink2, each half scaled to a nice ceiling over its own window peak and labelled
/// in the gutter with its direction. 276 × 46 pt. Rates are bytes per second, oldest first. A
/// half with a single reading is its "now" dot; with no rates at all only the baseline remains.
struct DSMirrorChart: View, Equatable {
    let download: [Double?]
    let upload: [Double?]
    var capacity: Int = 60
    var label: String = DSStrings.networkHistory
    /// The chart's width; the plot is what the gutter leaves (a chart block sets it).
    var width: CGFloat = DSMirrorGeometry.size.width
    @DSTheme() private var palette

    var body: some View {
        let colors = palette
        let layout = DSMirrorGeometry.layout(capacity: capacity, width: width)
        let down = DSMirrorGeometry.rates(download, capacity: layout.capacity)
        let up = DSMirrorGeometry.rates(upload, capacity: layout.capacity)
        let chartWidth = width
        Canvas { context, _ in
            Self.draw(&context, download: down, upload: up, layout: layout, width: chartWidth, colors: colors)
        }
        .frame(width: width, height: DSMirrorGeometry.size.height)
        .dsInstrument(label: label, value: DSMirrorGeometry.spoken(download: down, upload: up))
    }

    private static func draw(_ context: inout GraphicsContext, download: [Double?], upload: [Double?],
                             layout: DSSeriesLayout, width: CGFloat, colors: DSPalette) {
        typealias G = DSMirrorGeometry
        let plotWidth = layout.width
        let gridColor = colors.ink3.color(opacity: 0.7)
        let labelColor = colors.color(.ink3)
        let downCeiling = G.ceiling(download)
        let upCeiling = G.ceiling(upload)
        let downLines = downCeiling.map { ceiling in DSSeries.polylines(download, layout: layout) { G.yDownload($0, ceiling: ceiling) } } ?? []
        let upLines = upCeiling.map { ceiling in DSSeries.polylines(upload, layout: layout) { G.yUpload($0, ceiling: ceiling) } } ?? []
        let downBridges = downCeiling.map { ceiling in DSSeries.bridges(download, layout: layout) { G.yDownload($0, ceiling: ceiling) } } ?? []
        let upBridges = upCeiling.map { ceiling in DSSeries.bridges(upload, layout: layout) { G.yUpload($0, ceiling: ceiling) } } ?? []
        context.drawLayer { layer in
            if downCeiling != nil {
                layer.dsDotted(y: G.top, from: 0, to: plotWidth, color: gridColor)
                layer.dsBridges(downBridges, baseline: G.center, ink: colors.accent, lineWidth: 1.5, fillOpacity: 0.14)
                layer.dsTrace(downLines, baseline: G.center, ink: colors.accent, lineWidth: 1.5, fillOpacity: 0.14)
            }
            if upCeiling != nil {
                layer.dsDotted(y: G.bottom, from: 0, to: plotWidth, color: gridColor)
                layer.dsBridges(upBridges, baseline: G.center, ink: colors.ink2, lineWidth: 1.25, fillOpacity: 0.13)
                layer.dsTrace(upLines, baseline: G.center, ink: colors.ink2, lineWidth: 1.25, fillOpacity: 0.13)
            }
            // The baseline goes on after the halves: it is the axis both stand on.
            layer.dsLine(from: CGPoint(x: 0, y: G.center), to: CGPoint(x: plotWidth, y: G.center), color: colors.color(.axis))
            // "Now" on each half, as on the scope trace and the signed history: a dot in a ring
            // cut out of the line, area and baseline under it. A half whose newest rate is
            // missing has none.
            if G.hasEndDot(download), let point = downLines.last?.last {
                layer.dsEndDot(at: point, color: colors.accent.color)
            }
            if G.hasEndDot(upload), let point = upLines.last?.last {
                layer.dsEndDot(at: point, color: colors.ink2.color)
            }
        }
        if let ceiling = downCeiling, let text = DSFormat.compactBytes(ceiling) {
            context.dsGutterLabel("↓" + text, right: width, centerY: G.top + 4.5, limits: 4.5...(G.center - 5), color: labelColor)
        }
        if let ceiling = upCeiling, let text = DSFormat.compactBytes(ceiling) {
            context.dsGutterLabel("↑" + text, right: width, centerY: G.bottom - 4.5,
                                  limits: (G.center + 5)...(G.size.height - 4.5), color: labelColor)
        }
    }
}

/// The two current rates beside the mirror chart: an arrow, the number right-aligned in a
/// fixed field and the unit. Always 104 × 46 pt so the chart next to it never moves; a rate
/// that was not read leaves its row empty.
struct DSRateReadout: View, Equatable {
    /// Bytes per second.
    let download: Double?
    let upload: Double?
    @DSTheme() private var palette

    static let size = CGSize(width: 104, height: 46)
    /// Right edge of the number field and left edge of the unit.
    static let numberRight: CGFloat = 53
    static let unitLeft: CGFloat = 59

    /// "download 2.41 MB/s, upload 184 KB/s"
    static func spoken(download: Double?, upload: Double?) -> String {
        var parts: [String] = []
        if let download, let text = DSFormat.rate(download)?.spaced { parts.append("\(DSStrings.download) \(text)") }
        if let upload, let text = DSFormat.rate(upload)?.spaced { parts.append("\(DSStrings.upload) \(text)") }
        return parts.isEmpty ? DSStrings.noReadingsYet : parts.joined(separator: DSStrings.listSeparator)
    }

    var body: some View {
        let colors = palette
        let rows: [(Double?, Bool)] = [(download, true), (upload, false)]
        Canvas { context, _ in
            for (index, row) in rows.enumerated() {
                guard let value = row.0, let quantity = DSFormat.rate(value) else { continue }
                let centerY = 11.5 + CGFloat(index) * 23
                Self.drawArrow(&context, down: row.1, centerY: centerY, color: colors.color(row.1 ? .accent : .ink2))
                context.dsDraw(DSType.text(quantity.number, .valueLarge, colors.color(.ink1)),
                               x: Self.numberRight, baseline: centerY + 5, anchor: .trailing)
                context.dsDraw(DSType.text(quantity.unit, .unit, colors.color(.ink2)),
                               x: Self.unitLeft, baseline: centerY + 5, anchor: .leading)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .dsInstrument(label: DSStrings.networkRates, value: Self.spoken(download: download, upload: upload))
    }

    /// A 9 × 11 pt arrow drawn as strokes, so it needs no symbol lookup.
    private static func drawArrow(_ context: inout GraphicsContext, down: Bool, centerY: CGFloat, color: Color) {
        let tip = down ? centerY + 5 : centerY - 5
        let tail = down ? centerY - 5 : centerY + 5
        let wing = down ? tip - 3.8 : tip + 3.8
        var path = Path()
        path.move(to: CGPoint(x: 4.5, y: tail))
        path.addLine(to: CGPoint(x: 4.5, y: tip))
        path.move(to: CGPoint(x: 0.9, y: wing))
        path.addLine(to: CGPoint(x: 4.5, y: tip))
        path.addLine(to: CGPoint(x: 8.1, y: wing))
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
    }
}

// MARK: - Signed history

/// Geometry and rules of the signed history: zero in the middle, a symmetric scale, the time
/// labels below as on the scope trace.
enum DSSignedGeometry {
    static let size = CGSize(width: 388, height: 62)
    /// A 30 pt gutter: the top label carries the unit ("+30 W").
    static let plotWidth: CGFloat = 358
    static let top: CGFloat = 3.5
    static let zero: CGFloat = 26.5
    static let bottom: CGFloat = 49.5

    static func layout(capacity: Int, width: CGFloat = size.width) -> DSSeriesLayout {
        DSSeriesLayout(capacity: capacity, width: width - (size.width - plotWidth))
    }

    /// The symmetric ceiling for a window, or nil while it has no sample: without data there
    /// is no scale to draw, only the zero line.
    static func ceiling(_ samples: [Double?]) -> Double? {
        guard DSSeries.presentCount(samples) >= 1 else { return nil }
        let magnitude = samples.compactMap { $0.map { abs($0) } }.max()
        return DSNiceScale.wattCeiling(magnitude: magnitude)
    }

    /// y of a signed value under ±`ceiling`; positive is up.
    static func y(_ value: Double, ceiling: Double) -> CGFloat {
        guard ceiling > 0, value.isFinite else { return zero }
        let fraction = min(1, max(-1, value / ceiling))
        return zero - CGFloat(fraction) * (zero - top)
    }

    /// "last 2 minutes: now charging at 18.6 watts, scale plus or minus 30 watts"
    static func spoken(_ samples: [Double?], window: String) -> String {
        guard let ceiling = ceiling(samples) else { return DSStrings.spokenWindow(window, DSStrings.noReadingsYet) }
        var parts: [String] = []
        if let newest = samples.last, let value = newest, let watts = DSFormat.watts(value) {
            if value >= 0.05 {
                parts.append(DSStrings.spokenNow(DSStrings.spokenCharging(watts)))
            } else if value <= -0.05 {
                parts.append(DSStrings.spokenNow(DSStrings.spokenDischarging(watts)))
            } else {
                parts.append(DSStrings.spokenNow(DSStrings.spokenIdle))
            }
        }
        parts.append(DSStrings.spokenRange(String(format: "%.0f", ceiling)))
        return DSStrings.spokenWindow(window, parts.joined(separator: DSStrings.listSeparator))
    }
}

/// Battery power over time: charging above the zero line in the accent, discharging below it
/// in ink2, on a symmetric scale of ± a nice ceiling (10 / 20 / 30 / 60 / 100 W) labelled in
/// the gutter ("+10 W", "0", "−10"), with the axis's time labels below. 388 × 62 pt. Watts,
/// positive while charging, oldest first. The line breaks where the sign changes, and leads
/// faintly across missing samples. A single reading is its "now" dot; none, the zero line only.
struct DSSignedHistory: View, Equatable {
    let samples: [Double?]
    var capacity: Int = 60
    var axis: DSTimeAxis = .twoMinutes
    var label: String = DSStrings.batteryPower
    /// The chart's width; the plot is what the gutter leaves (a chart block sets it).
    var width: CGFloat = DSSignedGeometry.size.width
    @DSTheme() private var palette

    var body: some View {
        let colors = palette
        let layout = DSSignedGeometry.layout(capacity: capacity, width: width)
        let window = DSSeries.window(samples, capacity: layout.capacity)
        let chartWidth = width
        let axis = axis
        Canvas { context, _ in
            Self.draw(&context, samples: window, layout: layout, axis: axis, width: chartWidth, colors: colors)
        }
        .frame(width: width, height: DSSignedGeometry.size.height)
        .dsInstrument(label: label, value: DSSignedGeometry.spoken(window, window: axis.spokenWindow))
    }

    private static func draw(_ context: inout GraphicsContext, samples: [Double?], layout: DSSeriesLayout, axis: DSTimeAxis,
                             width: CGFloat, colors: DSPalette) {
        typealias G = DSSignedGeometry
        let axisColor = colors.color(.axis)
        let labelColor = colors.color(.ink3)
        let plotWidth = layout.width
        var ticks = Path()
        for (index, label) in axis.labels.enumerated() {
            let x = axis.x(index: index, width: plotWidth)
            let tickX = min(plotWidth - 0.5, DSSeriesLayout.crisp(x))
            ticks.move(to: CGPoint(x: tickX, y: G.bottom + 0.5))
            ticks.addLine(to: CGPoint(x: tickX, y: G.bottom + 3.5))
            let anchor: DSTextAnchor = index == 0 ? .leading : (index == axis.labels.count - 1 ? .trailing : .center)
            context.dsDraw(DSType.text(label, .tick, labelColor), x: x, baseline: G.size.height - 2, anchor: anchor)
        }
        context.stroke(ticks, with: .color(axisColor), lineWidth: 1)
        guard let ceiling = G.ceiling(samples) else {
            context.dsLine(from: CGPoint(x: 0, y: G.zero), to: CGPoint(x: plotWidth, y: G.zero), color: axisColor)
            return
        }
        let gridColor = colors.ink3.color(opacity: 0.7)
        // The unit goes on the top label; its dotted line stops clear of it.
        let topLabel = DSFormat.signedWhole(ceiling) + " W"
        let topEnd = min(plotWidth, width - DSMono.exactWidth(of: topLabel, size: DSSeriesText.gutterSize) - 1.5)
        let parts = DSSeries.split(samples)
        let up = DSSeries.polylines(parts.positive, layout: layout) { G.y($0, ceiling: ceiling) }
        let down = DSSeries.polylines(parts.negative, layout: layout) { G.y($0, ceiling: ceiling) }
        let bridges = DSSeries.signedBridges(samples, layout: layout) { G.y($0, ceiling: ceiling) }
        let newest: Double? = samples.last ?? nil
        context.drawLayer { layer in
            layer.dsDotted(y: G.top, from: 0, to: topEnd, color: gridColor)
            layer.dsDotted(y: G.bottom, from: 0, to: plotWidth, color: gridColor)
            layer.dsBridges(bridges.negative, baseline: G.zero, ink: colors.ink2, lineWidth: 1.25, fillOpacity: 0.13)
            layer.dsBridges(bridges.positive, baseline: G.zero, ink: colors.accent, lineWidth: 1.5, fillOpacity: 0.14)
            layer.dsTrace(down, baseline: G.zero, ink: colors.ink2, lineWidth: 1.25, fillOpacity: 0.13)
            layer.dsTrace(up, baseline: G.zero, ink: colors.accent, lineWidth: 1.5, fillOpacity: 0.14)
            layer.dsLine(from: CGPoint(x: 0, y: G.zero), to: CGPoint(x: plotWidth, y: G.zero), color: axisColor)
            if let newest, newest >= 0.05, let point = up.last?.last {
                layer.dsEndDot(at: point, color: colors.accent.color)
            } else if let newest, newest <= -0.05, let point = down.last?.last {
                layer.dsEndDot(at: point, color: colors.ink2.color)
            }
        }
        let limits: ClosedRange<CGFloat> = 4.5...(G.bottom - 2)
        context.dsGutterLabel(topLabel, right: width, centerY: G.top, limits: limits, color: labelColor)
        context.dsGutterLabel("0", right: width, centerY: G.zero, limits: limits, color: labelColor)
        context.dsGutterLabel(DSFormat.signedWhole(-ceiling), right: width, centerY: G.bottom, limits: limits, color: labelColor)
    }
}

/// The legend under the signed history: "▲ charging  ▼ discharging". The triangles are drawn
/// in the colours of the two halves, the words stay ink3: text never takes the accent.
struct DSSignedLegend: View, Equatable {
    @DSTheme() private var palette

    var body: some View {
        HStack(alignment: .center, spacing: 5) {
            DSLegendTriangle(up: true)
            DSType.text(DSStrings.charging, .meta, .ink3, in: palette).dsSingleLine()
            DSLegendTriangle(up: false).padding(.leading, 9)
            DSType.text(DSStrings.discharging, .meta, .ink3, in: palette).dsSingleLine()
        }
        .frame(height: 14)
        .accessibilityHidden(true)
    }
}

/// A 7 × 6 pt triangle: up in the accent (charging), down in ink2 (discharging).
struct DSLegendTriangle: View, Equatable {
    let up: Bool
    @DSTheme() private var palette

    var body: some View {
        let colors = palette
        let pointsUp = up
        Canvas { context, size in
            var path = Path()
            if pointsUp {
                path.move(to: CGPoint(x: 0, y: size.height))
                path.addLine(to: CGPoint(x: size.width / 2, y: 0))
                path.addLine(to: CGPoint(x: size.width, y: size.height))
            } else {
                path.move(to: CGPoint(x: 0, y: 0))
                path.addLine(to: CGPoint(x: size.width / 2, y: size.height))
                path.addLine(to: CGPoint(x: size.width, y: 0))
            }
            path.closeSubpath()
            context.fill(path, with: .color(colors.color(pointsUp ? .accent : .ink2)))
        }
        .frame(width: 7, height: 6)
        .transaction { $0.animation = nil }
    }
}
