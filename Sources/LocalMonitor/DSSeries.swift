import SwiftUI

// Shared rules of the time-series instruments (scope trace, mirror chart, signed history,
// dot matrix, heat strip): how samples map to x, where a line breaks, which scale ceiling a
// window gets, what VoiceOver says, and which sample the pointer snaps to. Everything here is
// a pure function of plain values, so it is checked without drawing a pixel.

// MARK: - Units

/// What a series measures; decides how one of its values is printed.
enum DSSeriesUnit: Equatable {
    /// 0…100.
    case percent
    /// Bytes of memory.
    case memory
    /// Bytes per second.
    case rate
    /// Signed watts: positive while charging.
    case watts

    /// "61%", "5.71 GB", "2.41 MB/s", "+18.6 W". nil for a value that is not a number.
    func text(_ value: Double) -> String? {
        switch self {
        case .percent: return DSFormat.percent(value)
        case .memory: return DSFormat.memory(value)?.spaced
        case .rate: return DSFormat.rate(value)?.spaced
        case .watts: return DSFormat.signedWatts(value).map { "\($0) W" }
        }
    }
}

// MARK: - Samples

/// A window of samples, oldest first. A reading that was not obtained is nil and stays a gap in
/// every value, read-out and spoken summary. The drawing leads the eye across it with a faint
/// straight segment (`bridges`), so a night's sleep is not a hole in the chart.
enum DSSeries {
    /// The newest `capacity` samples; a value that is not finite becomes a gap.
    static func window(_ samples: [Double?], capacity: Int) -> [Double?] {
        let limit = max(0, capacity)
        let tail = samples.count > limit ? Array(samples.suffix(limit)) : samples
        return tail.map { value -> Double? in
            guard let value, value.isFinite else { return nil }
            return value
        }
    }

    /// Index ranges of consecutive samples that exist. A line is drawn inside a run and never
    /// from one run to the next.
    static func runs(_ samples: [Double?]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        var start: Int? = nil
        for (index, sample) in samples.enumerated() {
            if sample != nil {
                if start == nil { start = index }
            } else if let begin = start {
                result.append(begin..<index)
                start = nil
            }
        }
        if let begin = start { result.append(begin..<samples.count) }
        return result
    }

    static func presentCount(_ samples: [Double?]) -> Int {
        samples.reduce(0) { $0 + ($1 == nil ? 0 : 1) }
    }

    /// Largest sample of the window, nil when it has none.
    static func peak(_ samples: [Double?]) -> Double? {
        samples.compactMap { $0 }.max()
    }

    /// The points of every run: one polyline per run, so a gap in the samples is a gap in the
    /// drawing. `y` maps a value to a vertical position.
    static func polylines(_ samples: [Double?], layout: DSSeriesLayout, y: (Double) -> CGFloat) -> [[CGPoint]] {
        runs(samples).map { run in
            run.map { index in
                CGPoint(x: layout.x(index: index, count: samples.count), y: y(samples[index] ?? 0))
            }
        }
    }

    /// One straight segment per gap between two runs, from the last reading before it to the
    /// first after it. None before the first reading or after the newest: there is nothing to
    /// lead from or to.
    static func bridges(_ samples: [Double?], layout: DSSeriesLayout, y: (Double) -> CGFloat) -> [[CGPoint]] {
        gaps(samples).map { gap in
            [gap.from, gap.to].map { index in
                CGPoint(x: layout.x(index: index, count: samples.count), y: y(samples[index] ?? 0))
            }
        }
    }

    /// The bridges of a signed chart, each on the side of zero it lies on; one between readings
    /// of opposite sign is cut where it crosses zero. Two readings within `deadband` of zero
    /// have none: the zero line is already there.
    static func signedBridges(_ samples: [Double?], layout: DSSeriesLayout, deadband: Double = 0.05,
                              y: (Double) -> CGFloat) -> (positive: [[CGPoint]], negative: [[CGPoint]]) {
        var positive: [[CGPoint]] = []
        var negative: [[CGPoint]] = []
        for gap in gaps(samples) {
            guard let from = samples[gap.from], let to = samples[gap.to],
                  max(abs(from), abs(to)) >= deadband else { continue }
            let start = CGPoint(x: layout.x(index: gap.from, count: samples.count), y: y(from))
            let end = CGPoint(x: layout.x(index: gap.to, count: samples.count), y: y(to))
            if from * to < 0 {
                let crossing = CGPoint(x: start.x + (end.x - start.x) * CGFloat(from / (from - to)), y: y(0))
                if from > 0 {
                    positive.append([start, crossing])
                    negative.append([crossing, end])
                } else {
                    negative.append([start, crossing])
                    positive.append([crossing, end])
                }
            } else if from + to > 0 {
                positive.append([start, end])
            } else {
                negative.append([start, end])
            }
        }
        return (positive, negative)
    }

    /// The readings on either side of each gap between two runs.
    private static func gaps(_ samples: [Double?]) -> [(from: Int, to: Int)] {
        let runs = Self.runs(samples)
        return zip(runs, runs.dropFirst()).map { (from: $0.upperBound - 1, to: $1.lowerBound) }
    }

    /// The samples above zero and the samples below it as two series with gaps everywhere
    /// else, so a signed chart breaks its line where the sign changes instead of drawing a
    /// slope through values that were never measured. A value closer to zero than `deadband`
    /// belongs to neither.
    static func split(_ samples: [Double?], deadband: Double = 0.05) -> (positive: [Double?], negative: [Double?]) {
        var positive: [Double?] = []
        var negative: [Double?] = []
        for sample in samples {
            if let sample, sample >= deadband {
                positive.append(sample)
                negative.append(nil)
            } else if let sample, sample <= -deadband {
                positive.append(nil)
                negative.append(sample)
            } else {
                positive.append(nil)
                negative.append(nil)
            }
        }
        return (positive, negative)
    }
}

/// Horizontal placement of samples: `capacity` slots across `width`, the newest sample in the
/// last slot. A window that is not full yet is right-aligned, because its last sample is "now".
struct DSSeriesLayout: Equatable {
    let capacity: Int
    let width: CGFloat

    init(capacity: Int, width: CGFloat) {
        self.capacity = max(2, capacity)
        self.width = max(0, width)
    }

    /// Distance between two samples.
    var step: CGFloat { width / CGFloat(capacity - 1) }

    /// x of sample `index` in a window of `count` samples.
    func x(index: Int, count: Int) -> CGFloat {
        CGFloat(index + capacity - min(count, capacity)) * step
    }

    /// Centre of a 1 pt line that covers whole pixels at 1x and 2x.
    static func crisp(_ value: CGFloat) -> CGFloat {
        value.rounded(.down) + 0.5
    }
}

// MARK: - Scale ceilings

/// "Nice" ceilings for the instruments that scale to their own window. A ceiling only moves
/// when the peak crosses a step, so a chart does not breathe with every sample.
enum DSNiceScale {
    static let percentSteps: [Double] = [25, 50, 100]
    static let wattSteps: [Double] = [10, 20, 30, 60, 100, 150, 200, 300]
    /// Below this a rate is idle chatter; scaling to it would draw noise as traffic.
    static let rateFloor: Double = 10 * 1024
    private static let rateMantissas: [Double] = [1, 2, 5, 10, 20, 50, 100, 200, 500]

    /// The smallest of 25 / 50 / 100 % that contains the peak.
    static func percentCeiling(peak: Double?) -> Double {
        guard let peak, peak.isFinite else { return percentSteps[0] }
        return percentSteps.first { peak <= $0 } ?? 100
    }

    /// The smallest of 1 / 2 / 5 × 10ⁿ in binary units (… 500 K, 1 M, 2 M …) that contains the
    /// peak, never below 10 KB/s. nil without a peak: there is then no scale to label.
    static func rateCeiling(peak: Double?) -> Double? {
        guard let peak, peak.isFinite, peak >= 0 else { return nil }
        var unit = 1024.0
        for _ in 0..<5 {
            for mantissa in rateMantissas {
                let ceiling = mantissa * unit
                if ceiling >= rateFloor, peak <= ceiling { return ceiling }
            }
            unit *= 1024
        }
        return peak
    }

    /// The smallest of 10 / 20 / 30 / 60 / 100 W (then 150 / 200 / 300) that contains the
    /// largest magnitude; the scale is symmetric around zero. nil without a magnitude.
    static func wattCeiling(magnitude: Double?) -> Double? {
        guard let magnitude, magnitude.isFinite else { return nil }
        let size = abs(magnitude)
        return wattSteps.first { size <= $0 } ?? wattSteps[wattSteps.count - 1]
    }
}

// MARK: - Time axis

/// The labels under a time series, oldest first; they are spread evenly, the first starting at
/// the left edge and the last ending at the right edge.
struct DSTimeAxis: Equatable {
    let labels: [String]
    /// How VoiceOver names the window ("last 2 minutes").
    let spokenWindow: String

    /// 60 samples at 2 s.
    static var twoMinutes: DSTimeAxis {
        DSTimeAxis(labels: [DSStrings.axisTwoMinutesAgo, DSStrings.axisOneMinuteAgo, DSStrings.axisNow],
                   spokenWindow: DSStrings.lastTwoMinutes)
    }

    /// x of label `index` on a plot of `width`.
    func x(index: Int, width: CGFloat) -> CGFloat {
        guard labels.count > 1 else { return width }
        return width * CGFloat(index) / CGFloat(labels.count - 1)
    }
}

// MARK: - Sentences

/// The newest value and the extremes of a window.
struct DSSeriesStats: Equatable {
    /// The newest sample; nil when the newest reading is missing.
    let last: Double?
    let minimum: Double
    let maximum: Double

    /// nil when the window has no sample at all.
    static func make(_ samples: [Double?]) -> DSSeriesStats? {
        let values = samples.compactMap { value -> Double? in
            guard let value, value.isFinite else { return nil }
            return value
        }
        guard let minimum = values.min(), let maximum = values.max() else { return nil }
        var last: Double? = nil
        if let newest = samples.last, let value = newest, value.isFinite { last = value }
        return DSSeriesStats(last: last, minimum: minimum, maximum: maximum)
    }

    /// "last 2 minutes: now 23%, minimum 12%, maximum 64%": what VoiceOver reads for a trace.
    static func spoken(_ samples: [Double?], unit: DSSeriesUnit, window: String) -> String {
        guard let stats = make(samples) else { return DSStrings.spokenWindow(window, DSStrings.noReadingsYet) }
        var parts: [String] = []
        if let last = stats.last, let text = unit.text(last) { parts.append(DSStrings.spokenNow(text)) }
        if let text = unit.text(stats.minimum) { parts.append(DSStrings.spokenMinimum(text)) }
        if let text = unit.text(stats.maximum) { parts.append(DSStrings.spokenMaximum(text)) }
        return DSStrings.spokenWindow(window, parts.joined(separator: DSStrings.listSeparator))
    }

    /// "now 2.41 MB/s, peak 4.02 MB/s" for one direction of the mirror chart; nil without samples.
    static func spokenPeak(_ samples: [Double?], unit: DSSeriesUnit) -> String? {
        guard let stats = make(samples) else { return nil }
        var parts: [String] = []
        if let last = stats.last, let text = unit.text(last) { parts.append(DSStrings.spokenNow(text)) }
        if let text = unit.text(stats.maximum) { parts.append(DSStrings.spokenPeak(text)) }
        return parts.joined(separator: DSStrings.listSeparator)
    }
}

// MARK: - Hover

/// What the pointer is over in a time series: a sample and the values of every series at it.
struct DSChartReading: Equatable {
    /// Index into the window (oldest first).
    let index: Int
    /// How many samples before the newest one; 0 is "now".
    let samplesAgo: Int
    /// One value per series of the chart, nil where that series has a gap.
    let values: [Double?]
    /// The plot position the pointer is on (0 = the oldest position of a full window), when
    /// the reading was made from the pointer. It stays fixed while samples arrive; `index`
    /// does not, so the page passes `slot` back as `hoveredSlot` and rebuilds the reading
    /// from the current window on every render (`DSChartCrosshair.reading`), never caching
    /// `values` across samples.
    var slot: Int? = nil
}

enum DSChartHover {
    /// The sample the crosshair snaps to: the nearest one that exists in any series.
    ///
    /// Gaps are skipped, because a crosshair on a missing sample would have nothing to report;
    /// of two samples equally far away the newer one wins. nil when no sample exists.
    /// `present[i]` says whether sample `i` of the window exists.
    static func index(x: CGFloat, layout: DSSeriesLayout, present: [Bool]) -> Int? {
        let count = present.count
        guard count > 0, count <= layout.capacity, layout.step > 0, x.isFinite else { return nil }
        let target = Double(x / layout.step) - Double(layout.capacity - count)
        var best: Int? = nil
        var bestDistance = Double.infinity
        for (index, exists) in present.enumerated() where exists {
            let distance = abs(Double(index) - target)
            if distance <= bestDistance {
                best = index
                bestDistance = distance
            }
        }
        return best
    }

    /// Which samples exist in at least one of the series (all windows of the same length).
    static func present(_ series: [[Double?]]) -> [Bool] {
        let count = series.map { $0.count }.max() ?? 0
        return (0..<count).map { index in
            series.contains { index < $0.count && $0[index] != nil }
        }
    }

    static func reading(index: Int, series: [[Double?]]) -> DSChartReading {
        let count = series.map { $0.count }.max() ?? 0
        return DSChartReading(index: index, samplesAgo: max(0, count - 1 - index),
                              values: series.map { index >= 0 && index < $0.count ? $0[index] : nil })
    }

    /// The plot position under `x`: the nearest of the `capacity` positions, whether or not
    /// a sample is there yet. nil off a layout without positions or for a non-finite x.
    static func slot(x: CGFloat, layout: DSSeriesLayout) -> Int? {
        guard layout.capacity > 0, layout.step > 0, x.isFinite else { return nil }
        let position = min(Double(layout.capacity - 1), max(0, Double(x / layout.step).rounded()))
        return Int(position)
    }

    /// The plot position of sample `index` of a window of `count` samples (samples are
    /// right-aligned, so a window that is not full starts `capacity - count` positions in).
    static func slot(index: Int, count: Int, layout: DSSeriesLayout) -> Int {
        index + max(0, layout.capacity - count)
    }

    /// The reading at a plot position, snapped to the nearest sample of the current window
    /// (gaps skipped, as `index(x:)`). Fixed to the pointer, not to a sample: called again
    /// after a new sample arrives it reports the sample now under the pointer. nil when the
    /// window has no sample.
    static func reading(slot: Int, layout: DSSeriesLayout, series: [[Double?]]) -> DSChartReading? {
        guard slot >= 0, slot < layout.capacity else { return nil }
        let exists = Self.present(series)
        guard let index = Self.index(x: CGFloat(slot) * layout.step, layout: layout, present: exists) else { return nil }
        let found = reading(index: index, series: series)
        return DSChartReading(index: found.index, samplesAgo: found.samplesAgo, values: found.values, slot: slot)
    }

    /// "−42 s", "−4 min 10 s": how long before now a sample was taken, in words
    /// (`DSStrings.ago`), so it never reads as a time of day. `interval` is seconds per
    /// sample; an interval that is not finite gives "" (no time is shown).
    static func timeText(samplesAgo: Int, interval: Double) -> String {
        guard interval.isFinite else { return "" }
        let total = min(1e12, Double(max(0, samplesAgo)) * max(0, interval))
        return DSStrings.ago(seconds: Int(total.rounded()))
    }

    /// The read-out as items of the header's meta line, in its grammar: the time offset as a
    /// key (ink3), each value in ink2 after its mark (also a key), and only the first series
    /// (CPU %, or the download rate) as the line's one strong value. A gap is left out.
    static func readoutItems(_ reading: DSChartReading, interval: Double, unit: DSSeriesUnit,
                             prefixes: [String] = []) -> [DSMetaItem] {
        var items: [DSMetaItem] = []
        let time = timeText(samplesAgo: reading.samplesAgo, interval: interval)
        if !time.isEmpty { items.append(.note(time)) }
        for (position, value) in reading.values.enumerated() {
            guard let value, let text = unit.text(value) else { continue }
            let key = position < prefixes.count ? prefixes[position] : nil
            items.append(.reading(key, text, strong: position == 0))
        }
        return items
    }

    /// "−42 s · 61%": what a section header shows while the pointer is on a chart. A series
    /// with a gap at that sample is left out; with `prefixes` each value gets its mark
    /// ("↓ 2.41 MB/s · ↑ 184 KB/s").
    static func readout(_ reading: DSChartReading, interval: Double, unit: DSSeriesUnit, prefixes: [String] = []) -> String {
        let time = timeText(samplesAgo: reading.samplesAgo, interval: interval)
        var parts = time.isEmpty ? [] : [time]
        for (position, value) in reading.values.enumerated() {
            guard let value, let text = unit.text(value) else { continue }
            parts.append(position < prefixes.count ? "\(prefixes[position]) \(text)" : text)
        }
        return parts.joined(separator: DSStrings.separator)
    }
}

// MARK: - Drawing helpers

enum DSSeriesText {
    /// Gutter labels are digits and a unit letter only, so they keep SF Mono 8 in every
    /// language: the chart geometry then does not depend on the language.
    static let gutterSize: CGFloat = 8

    static func gutter(_ string: String, _ color: Color) -> Text {
        Text(verbatim: string)
            .font(.system(size: gutterSize, design: .monospaced))
            .foregroundColor(color)
    }
}

extension GraphicsContext {
    /// A dotted grid line: 1 pt on, 3 pt off.
    func dsDotted(y: CGFloat, from x0: CGFloat, to x1: CGFloat, color: Color) {
        var path = Path()
        path.move(to: CGPoint(x: x0, y: y))
        path.addLine(to: CGPoint(x: x1, y: y))
        stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [1, 3]))
    }

    func dsLine(from start: CGPoint, to end: CGPoint, color: Color, lineWidth: CGFloat = 1) {
        var path = Path()
        path.move(to: start)
        path.addLine(to: end)
        stroke(path, with: .color(color), lineWidth: lineWidth)
    }

    /// The polylines of a series as a line over a tinted area that reaches `baseline`.
    /// A run of a single sample has no line to draw, so it is a dot of the line's width.
    func dsTrace(_ lines: [[CGPoint]], baseline: CGFloat, ink: DSRGB, lineWidth: CGFloat, fillOpacity: Double) {
        dsTraceArea(lines, baseline: baseline, ink: ink, fillOpacity: fillOpacity)
        dsTraceLine(lines, ink: ink, lineWidth: lineWidth)
    }

    /// The tinted area under the polylines alone, so grid lines can go on top of it and stay
    /// visible through it before the line itself is drawn.
    func dsTraceArea(_ lines: [[CGPoint]], baseline: CGFloat, ink: DSRGB, fillOpacity: Double) {
        var area = Path()
        for line in lines where line.count > 1 {
            guard let first = line.first, let last = line.last else { continue }
            area.move(to: CGPoint(x: first.x, y: baseline))
            for point in line { area.addLine(to: point) }
            area.addLine(to: CGPoint(x: last.x, y: baseline))
            area.closeSubpath()
        }
        fill(area, with: .color(ink.color(opacity: fillOpacity)))
    }

    /// The segments that lead across gaps (`DSSeries.bridges`): the trace's own area and line,
    /// fainter, so the chart reads as one shape and still shows where nothing was measured.
    /// Drawn before the trace, whose line covers their ends.
    func dsBridges(_ lines: [[CGPoint]], baseline: CGFloat, ink: DSRGB, lineWidth: CGFloat, fillOpacity: Double) {
        guard !lines.isEmpty else { return }
        dsTraceArea(lines, baseline: baseline, ink: ink, fillOpacity: fillOpacity * 0.6)
        var outline = Path()
        for line in lines {
            guard let first = line.first else { continue }
            outline.move(to: first)
            for point in line.dropFirst() { outline.addLine(to: point) }
        }
        stroke(outline, with: .color(ink.color(opacity: 0.4)), style: StrokeStyle(lineWidth: lineWidth, lineCap: .butt))
    }

    /// The line of the polylines alone; a run of a single sample is a dot of the line's width.
    func dsTraceLine(_ lines: [[CGPoint]], ink: DSRGB, lineWidth: CGFloat) {
        var outline = Path()
        var dots = Path()
        for line in lines {
            guard let first = line.first else { continue }
            if line.count == 1 {
                let radius = lineWidth / 2 + 0.25
                dots.addEllipse(in: CGRect(x: first.x - radius, y: first.y - radius, width: radius * 2, height: radius * 2))
                continue
            }
            outline.move(to: first)
            for point in line.dropFirst() { outline.addLine(to: point) }
        }
        stroke(outline, with: .color(ink.color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round))
        fill(dots, with: .color(ink.color))
    }

    /// The mark on the newest sample: a dot inside a ring cut out of whatever was drawn before
    /// it in this layer, so the ring shows the panel's own material instead of a painted
    /// approximation of it. Call it inside `drawLayer`.
    mutating func dsEndDot(at point: CGPoint, color: Color) {
        let ring: CGFloat = 3.6
        let dot: CGFloat = 2.1
        blendMode = .destinationOut
        fill(Path(ellipseIn: CGRect(x: point.x - ring, y: point.y - ring, width: ring * 2, height: ring * 2)),
             with: .color(.black))
        blendMode = .normal
        fill(Path(ellipseIn: CGRect(x: point.x - dot, y: point.y - dot, width: dot * 2, height: dot * 2)),
             with: .color(color))
    }

    /// A gutter label ending at `right`, centred on `centerY` but kept inside `limits` so the
    /// labels of the top and bottom grid lines stay inside the instrument.
    func dsGutterLabel(_ string: String, right: CGFloat, centerY: CGFloat, limits: ClosedRange<CGFloat>, color: Color) {
        let y = min(limits.upperBound, max(limits.lowerBound, centerY))
        draw(DSSeriesText.gutter(string, color), at: CGPoint(x: right, y: y), anchor: .trailing)
    }
}
