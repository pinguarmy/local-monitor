import SwiftUI

// Bars and gauges. Each instrument is one Canvas drawn from plain values; where a value is
// missing the instrument draws nothing and takes no space, so the layout closes up.

// MARK: - Per-core strip

/// One row of the per-core block: a label ("P1") and a load in percent.
struct DSCoreRow: Equatable {
    let label: String
    let percent: Double
}

/// A cluster of cores drawn as a row of cells (machines with more than 16 logical cores).
struct DSCoreCluster: Equatable {
    let label: String
    let percents: [Double]

    var average: Double {
        percents.isEmpty ? 0 : percents.reduce(0, +) / Double(percents.count)
    }
}

/// How the per-core block is laid out for a machine.
enum DSCoreStripLayout: Equatable {
    /// No per-core data: the block is absent.
    case none
    /// One segmented bar per core in two columns of 188 pt.
    case bars(left: [DSCoreRow], right: [DSCoreRow], rowHeight: CGFloat)
    /// One 8 × 8 pt cell per core, one row of cells per cluster.
    case cells([DSCoreCluster])

    static let labelWidth: CGFloat = 17
    static let labelGap: CGFloat = 6
    static let barWidth: CGFloat = 123
    static let barHeight: CGFloat = 8
    static let valueWidth: CGFloat = 30
    static let cellSize: CGFloat = 8
    static let cellGap: CGFloat = 2
    static let cellLineHeight: CGFloat = 12
    /// Cells per line: what fits between the label and the value field of the 388 pt column.
    static let cellsPerLine = 32

    /// - Performance and efficiency cores get columns of their own (P left, E right) while
    ///   neither needs more than `maxRows` rows; so do an M5 chip's super cores (S) and the
    ///   other kind it has.
    /// - Otherwise (and without a P/E split, cores labelled C1…Cn) they are balanced over the
    ///   two columns in order, so no column stands half empty.
    /// - Five rows are 12 pt high, fewer 14 pt: the block stays within what the System tab
    ///   has for it in the 550 pt viewport (four rows of 14 pt, and a few points to spare).
    /// - More than ten cores need more rows than that: each cluster becomes a row of cells.
    /// Loads are clamped to 0…100; a load that is not a number is dropped, not drawn as zero.
    static let maxRows = 5

    static func make(superCores: [Double] = [], performance: [Double], efficiency: [Double],
                     other: [Double] = []) -> DSCoreStripLayout {
        func clean(_ values: [Double]) -> [Double] {
            values.filter { $0.isFinite }.map { min(100, max(0, $0)) }
        }
        let all: [(label: String, percents: [Double])] = [("S", clean(superCores)), ("P", clean(performance)),
                                                          ("E", clean(efficiency)), ("C", clean(other))]
        let clusters = all.filter { !$0.percents.isEmpty }
        let total = clusters.reduce(0) { $0 + $1.percents.count }
        guard total > 0 else { return .none }
        if total > 2 * maxRows {
            return .cells(clusters.map { DSCoreCluster(label: $0.label, percents: $0.percents) })
        }
        let rows: [[DSCoreRow]] = clusters.map { cluster in
            cluster.percents.enumerated().map { DSCoreRow(label: "\(cluster.label)\($0.offset + 1)", percent: $0.element) }
        }
        let split = clusters.filter { $0.label != "C" }.count > 1
        let firstCount = rows[0].count
        let left: [DSCoreRow]
        let right: [DSCoreRow]
        if split, max(firstCount, total - firstCount) <= maxRows {
            left = rows[0]
            right = rows.dropFirst().flatMap { $0 }
        } else {
            let inOrder = rows.flatMap { $0 }
            let middle = (inOrder.count + 1) / 2
            left = Array(inOrder[..<middle])
            right = Array(inOrder[middle...])
        }
        let rowHeight: CGFloat = max(left.count, right.count) > 4 ? 12 : 14
        return .bars(left: left, right: right, rowHeight: rowHeight)
    }

    /// One of the two columns of a strip `width` wide (188 pt in the 388 pt column).
    static func halfWidth(_ width: CGFloat) -> CGFloat { (width - DSGrid.gutter) / 2 }

    /// Lines a cluster of `count` cells wraps to.
    static func cellLines(_ count: Int) -> Int {
        max(1, (count + cellsPerLine - 1) / cellsPerLine)
    }

    var size: CGSize {
        switch self {
        case .none:
            return .zero
        case .bars(let left, let right, let rowHeight):
            return CGSize(width: DSGrid.column, height: CGFloat(max(left.count, right.count)) * rowHeight)
        case .cells(let clusters):
            let lines = clusters.reduce(0) { $0 + Self.cellLines($1.percents.count) }
            return CGSize(width: DSGrid.column, height: CGFloat(lines) * Self.cellLineHeight)
        }
    }

    /// Accent opacity step of a cell, 0 (track only) to 5.
    static func heatStep(percent: Double) -> Int {
        guard percent.isFinite, percent > 0 else { return 0 }
        return min(5, max(1, Int((min(100, percent) / 20).rounded(.up))))
    }

    static func heatOpacity(step: Int) -> Double {
        [0, 0.28, 0.46, 0.64, 0.82, 1][min(5, max(0, step))]
    }

    /// The sentence VoiceOver reads for the block.
    var spoken: String {
        func group(_ label: String, _ values: [Double]) -> String? {
            guard !values.isEmpty else { return nil }
            let list = values.map { String(format: "%.0f", $0) }.joined(separator: DSStrings.listSeparator)
            return DSStrings.coreGroup(DSStrings.coreKind(label), values: list)
        }
        switch self {
        case .none:
            return ""
        case .bars(let left, let right, _):
            let rows = left + right
            return ["S", "P", "E", "C"].compactMap { prefix in
                group(prefix, rows.filter { $0.label.hasPrefix(prefix) }.map { $0.percent })
            }.joined(separator: " ")
        case .cells(let clusters):
            return clusters.compactMap { cluster in
                guard !cluster.percents.isEmpty, let average = DSFormat.percent(cluster.average) else { return nil }
                let name = DSStrings.coreKind(cluster.label)
                return "\(name) × \(cluster.percents.count)\(DSStrings.listSeparator)\(DSStrings.average(average))"
            }.joined(separator: DSStrings.listSeparator)
        }
    }
}

/// The per-core block of the System tab: a 25-segment bar per core (one segment is 4 %), P
/// cores in the left column and E cores in the right where each fits five rows, else
/// balanced over both; beyond ten cores a row of cells per cluster (`DSCoreStripLayout`).
/// Loads are in percent, 0…100. With no cores at all nothing is drawn.
struct DSCoreStrip: View, Equatable {
    /// An M5 chip's fastest cores; empty on every other chip.
    var superCores: [Double] = []
    let performance: [Double]
    let efficiency: [Double]
    /// Cores that are neither, or all cores of a machine without a P/E split.
    let other: [Double]
    /// The strip's width (a cores block narrower than the column shortens the bars).
    var width: CGFloat = DSGrid.column
    @DSTheme() private var palette

    init(superCores: [Double] = [], performance: [Double], efficiency: [Double], other: [Double] = [],
         width: CGFloat = DSGrid.column) {
        self.superCores = superCores
        self.performance = performance
        self.efficiency = efficiency
        self.other = other
        self.width = width
    }

    /// A machine without a P/E split: cores are labelled C1…Cn.
    init(cores: [Double]) {
        self.init(performance: [], efficiency: [], other: cores)
    }

    var body: some View {
        let layout = DSCoreStripLayout.make(superCores: superCores, performance: performance, efficiency: efficiency, other: other)
        if layout != .none {
            let colors = palette
            let stripWidth = width
            let size = CGSize(width: width, height: layout.size.height)
            Canvas { context, _ in
                switch layout {
                case .none:
                    break
                case .bars(let left, let right, let rowHeight):
                    Self.drawBars(&context, columns: [left, right], rowHeight: rowHeight, width: stripWidth, colors: colors)
                case .cells(let clusters):
                    Self.drawCells(&context, clusters: clusters, width: stripWidth, colors: colors)
                }
            }
            .frame(width: size.width, height: size.height)
            .background(alignment: .topLeading) {
                // The core names ("P1"…"E4") never change between samples: drawn in a layer of
                // their own, they are not shaped again for every new load.
                if case .bars(let left, let right, let rowHeight) = layout {
                    DSCoreStripLabels(columns: [left.map(\.label), right.map(\.label)], rowHeight: rowHeight,
                                      size: size).equatable()
                }
            }
            .dsInstrument(label: DSStrings.coresLabel, value: layout.spoken)
        }
    }

    /// The bars and the percentages; the core names are `DSCoreStripLabels`.
    private static func drawBars(_ context: inout GraphicsContext, columns: [[DSCoreRow]], rowHeight: CGFloat,
                                 width: CGFloat, colors: DSPalette) {
        typealias L = DSCoreStripLayout
        let half = DSCoreStripLayout.halfWidth(width)
        let segments = DSSegments(count: 25, gap: 2, width: L.barWidth - (DSGrid.halfColumn - half))
        for (column, rows) in columns.enumerated() {
            let x0 = CGFloat(column) * (half + DSGrid.gutter)
            for (index, row) in rows.enumerated() {
                let midY = (CGFloat(index) + 0.5) * rowHeight
                context.dsSegmentedBar(origin: CGPoint(x: x0 + L.labelWidth + L.labelGap, y: midY - L.barHeight / 2),
                                       segments: segments, height: L.barHeight, radius: 0.75,
                                       fraction: row.percent / 100, ink: .accent, palette: colors)
                if let value = DSFormat.percent(row.percent) {
                    context.draw(DSType.text(value, .meta, colors.color(.ink1)),
                                 at: CGPoint(x: x0 + half, y: midY), anchor: .trailing)
                }
            }
        }
    }

    private static func drawCells(_ context: inout GraphicsContext, clusters: [DSCoreCluster], width: CGFloat,
                                  colors: DSPalette) {
        typealias L = DSCoreStripLayout
        var line = 0
        var track = Path()
        var steps = [Path](repeating: Path(), count: 6)
        for cluster in clusters {
            let midY = (CGFloat(line) + 0.5) * L.cellLineHeight
            context.draw(DSType.text(cluster.label, .meta, colors.color(.ink2)),
                         at: CGPoint(x: 0, y: midY), anchor: .leading)
            if let average = DSFormat.percent(cluster.average) {
                context.draw(DSType.text(average, .meta, colors.color(.ink1)),
                             at: CGPoint(x: width, y: midY), anchor: .trailing)
            }
            for (index, percent) in cluster.percents.enumerated() {
                let row = line + index / L.cellsPerLine
                let column = index % L.cellsPerLine
                let rect = CGRect(x: L.labelWidth + L.labelGap + CGFloat(column) * (L.cellSize + L.cellGap),
                                  y: (CGFloat(row) + 0.5) * L.cellLineHeight - L.cellSize / 2,
                                  width: L.cellSize, height: L.cellSize)
                track.addPath(.dsRounded(rect, radius: 1))
                steps[L.heatStep(percent: percent)].addPath(.dsRounded(rect, radius: 1))
            }
            line += L.cellLines(cluster.percents.count)
        }
        context.fill(track, with: .color(colors.track.color))
        for step in 1...5 {
            context.fill(steps[step], with: .color(colors.accent.color(opacity: L.heatOpacity(step: step))))
        }
    }
}

/// The core names of the bar layout, in the same places `DSCoreStrip` would draw them: a
/// layer that is redrawn only when the cores or the row height change, not on every sample.
struct DSCoreStripLabels: View, Equatable {
    let columns: [[String]]
    let rowHeight: CGFloat
    let size: CGSize
    @DSTheme() private var palette

    var body: some View {
        let colors = palette
        let columns = columns
        let rowHeight = rowHeight
        Canvas { context, _ in
            for (column, labels) in columns.enumerated() {
                let x0 = CGFloat(column) * (DSCoreStripLayout.halfWidth(size.width) + DSGrid.gutter)
                for (index, label) in labels.enumerated() {
                    context.draw(DSType.text(label, .meta, colors.color(.ink2)),
                                 at: CGPoint(x: x0, y: (CGFloat(index) + 0.5) * rowHeight), anchor: .leading)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
    }
}

// MARK: - Stacked bars

/// Horizontal extent of one segment of a stacked bar.
struct DSBarSpan: Equatable {
    let x: CGFloat
    let width: CGFloat
}

enum DSStackedBar {
    /// Lays values out on a 0…`total` scale across `width`, in order.
    ///
    /// A segment gives up `gap` points of its share to the gap after it; a segment too thin for
    /// that keeps up to 1.5 pt of its share, and at least half a point (one pixel at 2x), so a
    /// part the legend lists never vanishes. A segment starts at its share's start or `gap`
    /// after the previous segment's end, whichever is later, so segments never overlap: a
    /// sliver after a big part pushes the next part half a point on instead of being painted
    /// over. A value that is missing, not finite or not positive has no span. If the values
    /// add up to more than `total` (or there is no total) their sum is the scale: the bar is
    /// then exactly full, never overdrawn, and its last part reaches the bar's end.
    static func spans(values: [Double?], total: Double?, width: CGFloat, gap: CGFloat) -> [DSBarSpan?] {
        let clean = values.map { value -> Double in
            guard let value, value.isFinite, value > 0 else { return 0 }
            return value
        }
        let sum = clean.reduce(0, +)
        guard sum > 0, sum.isFinite, width > 0, width.isFinite else { return values.map { _ in nil } }
        var scale = sum
        if let total, total.isFinite, total > sum { scale = total }
        // On a full bar (no room left on the scale) the last part has no gap after it: it ends
        // at the bar's end, so no sliver of track shows past it.
        let fills = scale == sum
        let lastIndex = clean.lastIndex { $0 > 0 }
        var cursor = 0.0
        var previousEnd: CGFloat? = nil
        var result: [DSBarSpan?] = []
        for (index, value) in clean.enumerated() {
            guard value > 0 else {
                result.append(nil)
                continue
            }
            let start = CGFloat(cursor / scale) * width
            let share = CGFloat(value / scale) * width
            let drawn = fills && index == lastIndex ? share : max(share - gap, min(share, 1.5))
            var x = DSGrid.snap(start)
            if let previousEnd { x = max(x, previousEnd + gap) }
            let end = min(width, max(x + DSGrid.pixel, DSGrid.snap(start + drawn)))
            guard x <= width - DSGrid.pixel, end > x else {
                // Squeezed out at the very end of the bar: nothing of it can be shown.
                result.append(nil)
                cursor += value
                continue
            }
            result.append(DSBarSpan(x: x, width: end - x))
            previousEnd = end
            cursor += value
        }
        return result
    }
}

enum DSLegendLayout {
    /// Whether the items fit with at least `minGap` between them.
    static func fits(widths: [CGFloat], available: CGFloat, minGap: CGFloat = 6) -> Bool {
        let content: CGFloat = widths.reduce(0, +)
        let gaps: CGFloat = minGap * CGFloat(max(0, widths.count - 1))
        return content + gaps <= available
    }

    /// A legend value in GB; `compact` prints one decimal from 10 GB up and none from 100.
    static func gigabytes(_ bytes: Double, compact: Bool) -> String {
        let value = bytes / 1_073_741_824
        guard compact, value.isFinite, value >= 9.995 else { return DSFormat.gigabytes(bytes) ?? "" }
        return String(format: value < 99.95 ? "%.1f" : "%.0f", value)
    }

    /// Leading edges of legend items of the given widths. Five items spread edge to edge; with
    /// fewer (a part was not read) the gap is capped at 16 pt, the gap of the "Top" line, so
    /// the rest stay together on the left instead of floating apart.
    static func origins(widths: [CGFloat], available: CGFloat, maxGap: CGFloat = 16, minGap: CGFloat = 6) -> [CGFloat] {
        guard !widths.isEmpty else { return [] }
        let content = widths.reduce(0, +)
        var gap = maxGap
        if widths.count > 1 {
            gap = min(maxGap, max(minGap, (available - content) / CGFloat(widths.count - 1)))
        }
        var x: CGFloat = 0
        var result: [CGFloat] = []
        for width in widths {
            result.append(DSGrid.snap(x))
            x += width + gap
        }
        return result
    }
}

// MARK: - Composition bar ("By kind")

/// Memory by kind as the kernel reports it, in bytes. A part that was not read is nil and
/// disappears from the bar and the legend; a part that is zero stays in the legend.
struct DSComposition: Equatable {
    var app: Double? = nil
    var compressed: Double? = nil
    var wired: Double? = nil
    var cached: Double? = nil
    var free: Double? = nil
    /// Installed RAM the kernel never manages (the firmware keeps it): the last part of the
    /// bar, left out of the legend (a sixth item does not fit 388 pt), so the page states it.
    var reserved: Double? = nil
    /// The full width of the bar: installed RAM. Without it the parts fill the bar.
    var total: Double? = nil

    struct Part: Equatable {
        let label: String
        let spokenLabel: String
        let fill: DSFill
        let bytes: Double
    }

    /// The parts that were read, in the fixed order App, Compressed, Wired, Cached, Free, Reserved.
    var parts: [Part] {
        let all: [(String, String, DSFill, Double?)] = [
            (DSStrings.kindApp, DSStrings.kindApp, .app, app),
            (DSStrings.kindCompressed, DSStrings.kindCompressedSpoken, .compressed, compressed),
            (DSStrings.kindWired, DSStrings.kindWired, .wired, wired),
            (DSStrings.kindCached, DSStrings.kindCached, .cached, cached),
            (DSStrings.kindFree, DSStrings.kindFree, .free, free),
            (DSStrings.kindReserved, DSStrings.kindReserved, .unreadable, reserved),
        ]
        return all.compactMap { entry in
            guard let bytes = entry.3, bytes.isFinite, bytes >= 0 else { return nil }
            return Part(label: entry.0, spokenLabel: entry.1, fill: entry.2, bytes: bytes)
        }
    }

    /// The parts the legend lists: all but the reserved one.
    var legendParts: [Part] { parts.filter { $0.fill != .unreadable } }

    /// "App 3.59 gigabytes, Compressed 0.72 gigabytes, …"
    var spoken: String {
        parts.compactMap { part in
            DSFormat.gigabytes(part.bytes).map { "\(part.spokenLabel) \(DSStrings.gigabytesSpoken($0))" }
        }.joined(separator: DSStrings.listSeparator)
    }
}

/// The composition bar "By kind" with its legend: App (accent solid), Compressed (accent
/// hatch), Wired (strong solid), Cached (ink3 hatch), Free (bare track) and Reserved (strong
/// hatch, not in the legend) on the 0…installed RAM scale. 388 × 10 pt, or 388 × 29 pt with
/// the legend, whose values are in GB (the page's header states the unit once). With no part
/// read nothing is drawn.
struct DSCompositionBar: View, Equatable {
    let composition: DSComposition
    var showsLegend = true
    var width: CGFloat = DSGrid.column
    @DSTheme() private var palette

    static let barHeight: CGFloat = 10
    static let legendGap: CGFloat = 6
    static let legendHeight: CGFloat = 13

    var body: some View {
        let parts = composition.parts
        if !parts.isEmpty {
            let colors = palette
            let total = composition.total
            let legend = showsLegend
            let listed = composition.legendParts
            Canvas { context, size in
                let bar = CGRect(x: 0, y: 0, width: size.width, height: Self.barHeight)
                context.fill(.dsRounded(bar, radius: 1.5), with: .color(colors.track.color))
                let spans = DSStackedBar.spans(values: parts.map { $0.bytes }, total: total, width: size.width, gap: 2)
                for (part, span) in zip(parts, spans) {
                    guard let span, part.fill != .track else { continue }
                    let rect = CGRect(x: span.x, y: 0, width: span.width, height: Self.barHeight)
                    context.dsPaint(.dsRounded(rect, radius: 1), bounds: rect, style: part.fill, palette: colors)
                }
                guard legend else { return }
                let top = Self.barHeight + Self.legendGap
                let baseline = top + 10
                // Resolved once: each text is measured for the layout and then drawn.
                let labels = listed.map { context.resolve(DSType.text($0.label, .legendLabel, colors.color(.ink2))) }
                func resolved(_ compact: Bool) -> [GraphicsContext.ResolvedText] {
                    listed.map { part in
                        let text = DSLegendLayout.gigabytes(part.bytes, compact: compact)
                        return context.resolve(DSType.text(text, .legendValue, colors.color(.ink1)))
                    }
                }
                let labelWidths = labels.map { context.dsMeasure($0).width }
                func itemWidths(_ values: [GraphicsContext.ResolvedText]) -> [CGFloat] {
                    // The swatch (7 pt), the label and the value, 5 pt apart.
                    let fixed: CGFloat = 7 + 5 + 5
                    return zip(labelWidths, values).map { label, value -> CGFloat in
                        let valueWidth: CGFloat = context.dsMeasure(value).width
                        return fixed + label + valueWidth
                    }
                }
                var values = resolved(false)
                var widths = itemWidths(values)
                // Five two-digit readings (a Mac with a lot of memory) lose a decimal, not an edge.
                if !DSLegendLayout.fits(widths: widths, available: size.width) {
                    values = resolved(true)
                    widths = itemWidths(values)
                }
                let origins = DSLegendLayout.origins(widths: widths, available: size.width)
                for index in listed.indices {
                    let x = origins[index]
                    context.dsSwatch(CGRect(x: x, y: top + 3, width: 7, height: 7),
                                     style: listed[index].fill.scaled(0.7), palette: colors)
                    context.dsDraw(labels[index], x: x + 12, baseline: baseline)
                    context.dsDraw(values[index], x: x + 12 + labelWidths[index] + 5, baseline: baseline)
                }
            }
            .frame(width: width,
                   height: Self.barHeight + (showsLegend ? Self.legendGap + Self.legendHeight : 0))
            .dsInstrument(label: DSStrings.compositionLabel, value: composition.spoken)
        }
    }
}

// MARK: - Attribution bar ("By app")

/// One segment of the attribution bar.
struct DSAttributionSegment: Equatable {
    /// Index into the apps; nil for the "other apps" bucket.
    let app: Int?
    let span: DSBarSpan
    /// The key under the segment ("1"…, "+"); nil when the segment is too narrow for it.
    let key: String?
    /// Share of the bar's total, 0…1.
    let share: Double
}

enum DSAttribution {
    /// Narrowest segment that still gets its key printed under it.
    static let keyMinWidth: CGFloat = 9

    /// Segments for the ranked apps followed by the "other apps" bucket.
    ///
    /// The bar is scaled to the sum of what it is given, so it is always exactly full: a
    /// process footprint includes that process's compressed and swapped pages, which makes the
    /// sum of footprints unrelated to RAM in use, so there is no remainder, no "system"
    /// segment and no used-boundary to show on this bar. Keys are the app's rank in the table
    /// ("1", "2", …) and "+" for the bucket.
    static func segments(apps: [Double], other: Double?, width: CGFloat, gap: CGFloat = 1) -> [DSAttributionSegment] {
        let values: [Double?] = apps.map { Optional($0) } + [other]
        let spans = DSStackedBar.spans(values: values, total: nil, width: width, gap: gap)
        let sum = values.reduce(0.0) { partial, value in
            guard let value, value.isFinite, value > 0 else { return partial }
            return partial + value
        }
        var result: [DSAttributionSegment] = []
        for (index, span) in spans.enumerated() {
            guard let span, let value = values[index] else { continue }
            let isOther = index == apps.count
            let key = isOther ? "+" : "\(index + 1)"
            let needed = keyMinWidth + CGFloat(max(0, key.count - 1)) * 5
            result.append(DSAttributionSegment(app: isOther ? nil : index, span: span,
                                               key: span.width >= needed ? key : nil,
                                               share: sum > 0 ? value / sum : 0))
        }
        return result
    }

    /// "1 26 percent, 2 22 percent, …, Other apps 9 percent"
    static func spoken(apps: [Double], other: Double?) -> String {
        segments(apps: apps, other: other, width: DSGrid.column).compactMap { segment in
            guard let percent = DSFormat.percent(segment.share * 100) else { return nil }
            let name = segment.app.map { "\($0 + 1)" } ?? DSStrings.otherApps
            return DSStrings.share(name, percent: String(percent.dropLast()))
        }.joined(separator: DSStrings.listSeparator)
    }
}

/// The attribution bar "By app": one accent segment per listed app in rank order, then the
/// other apps in ink3, with the rank printed under segments wide enough for it. Values are
/// footprints in bytes (any unit works: only proportions are drawn). 388 × 22 pt.
/// `highlighted` (an index into `apps`, the row under the pointer) keeps that segment at full
/// strength and dims the rest. With nothing to show nothing is drawn.
struct DSAttributionBar: View, Equatable {
    let apps: [Double]
    var other: Double? = nil
    var highlighted: Int? = nil
    var width: CGFloat = DSGrid.column
    @DSTheme() private var palette

    static let barHeight: CGFloat = 10
    static let keysHeight: CGFloat = 12
    /// Baseline of the rank keys (SF Mono 8 digits, about 5.7 pt tall).
    static let keyBaseline: CGFloat = barHeight + 10
    /// Centre of the bucket's "+" mark: the middle of the digits beside it, on a whole point
    /// so its 1 pt strokes cover whole pixels.
    static let markCenterY: CGFloat = 17

    var body: some View {
        let segments = DSAttribution.segments(apps: apps, other: other, width: width)
        if !segments.isEmpty {
            let colors = palette
            let focus = highlighted
            Canvas { context, size in
                let bar = CGRect(x: 0, y: 0, width: size.width, height: Self.barHeight)
                context.fill(.dsRounded(bar, radius: 1.5), with: .color(colors.track.color))
                for segment in segments {
                    let rect = CGRect(x: segment.span.x, y: 0, width: segment.span.width, height: Self.barHeight)
                    let dimmed = focus != nil && segment.app != focus
                    context.dsPaint(.dsRounded(rect, radius: 1), bounds: rect,
                                    style: segment.app == nil ? .other : .app,
                                    palette: colors, opacity: dimmed ? 0.45 : 1)
                    if segment.app == nil, segment.key != nil {
                        context.stroke(DSBucketMark.path(center: CGPoint(x: rect.midX, y: Self.markCenterY),
                                                         size: DSBucketMark.keySize),
                                       with: .color(colors.color(.ink3)), style: StrokeStyle(lineWidth: 1, lineCap: .butt))
                    } else if let key = segment.key {
                        context.dsDraw(DSType.text(key, .tick, colors.color(.ink3)),
                                       x: rect.midX, baseline: Self.keyBaseline, anchor: .center)
                    }
                }
            }
            .frame(width: width, height: Self.barHeight + Self.keysHeight)
            .dsInstrument(label: DSStrings.attributionLabel, value: DSAttribution.spoken(apps: apps, other: other))
        }
    }
}

// MARK: - Fine segmented bar

/// A bar of many small cells: disk space, device charge, and the Mac's charge with its scale.
/// With no value nothing is drawn.
struct DSFineBar: View, Equatable {
    enum Style: Equatable {
        /// 3 pt cells with 1 pt gaps, 6 pt high: 47 cells across 188 pt, 97 across 388 pt.
        case disk(width: CGFloat)
        /// 50 cells across 388 pt, 8 pt high.
        case deviceCharge
        /// 20 cells across 282 pt, 22 pt high, with the scale 0 / 20 / 50 / 80 / 100 below.
        case macCharge
    }

    /// 0…1.
    let fraction: Double?
    let style: Style
    /// Segments of the Mac charge gauge (`macCharge(percent:segments:)`).
    var segments = DSFineBar.macSegments
    @DSTheme() private var palette

    /// Used space of a volume as a fraction 0…1.
    static func disk(usedFraction: Double?, width: CGFloat = DSGrid.halfColumn) -> DSFineBar {
        DSFineBar(fraction: usedFraction, style: .disk(width: width))
    }

    /// Charge of a connected device in percent; warn at 20 % or less, crit at 10 % or less.
    static func deviceCharge(percent: Double?) -> DSFineBar {
        DSFineBar(fraction: percent.map { $0 / 100 }, style: .deviceCharge)
    }

    /// Charge of the Mac in percent, with the scale row; a battery block narrower than the
    /// Power tab draws it with fewer `segments` of the same pitch.
    static func macCharge(percent: Double?, segments: Int = macSegments) -> DSFineBar {
        DSFineBar(fraction: percent.map { $0 / 100 }, style: .macCharge, segments: segments)
    }

    /// The Mac charge gauge's segments on the Power tab, and the pitch they keep in a block.
    static let macSegments = 20
    static let macPitch: CGFloat = 282.0 / 20

    struct Metrics: Equatable {
        let segments: DSSegments
        let height: CGFloat
        let radius: CGFloat
        /// Height of the scale row under the bar, including its gap; 0 without a scale.
        let scaleHeight: CGFloat

        var size: CGSize { CGSize(width: segments.width, height: height + scaleHeight) }
    }

    static func metrics(_ style: Style, segments count: Int = macSegments) -> Metrics {
        switch style {
        case .disk(let width):
            // An exact 4 pt pitch (3 pt cells, 1 pt gaps): every cell edge lands on a pixel at
            // 1x too. The bar is count × 4 − 1 wide (187 pt of a 188 pt column) and the point
            // left over stays empty at the trailing end.
            let usable = max(0, width.isFinite ? width : 0)
            let count = DSSegments.fineCount(width: usable)
            return Metrics(segments: DSSegments(count: count, gap: 1, width: count > 0 ? CGFloat(count) * 4 - 1 : 0),
                           height: 6, radius: 0.75, scaleHeight: 0)
        case .deviceCharge:
            return Metrics(segments: DSSegments(count: 50, gap: 1.5, width: DSGrid.column),
                           height: 8, radius: 0.75, scaleHeight: 0)
        case .macCharge:
            let count = max(5, min(macSegments, count))
            return Metrics(segments: DSSegments(count: count, gap: 2, width: count == macSegments ? 282 : CGFloat(count) * macPitch),
                           height: 22, radius: 1.5, scaleHeight: 16)
        }
    }

    /// The scale of the Mac charge bar: the values and where each label is anchored.
    static let scale: [(value: Int, anchor: DSTextAnchor)] = [
        (0, .leading), (20, .center), (50, .center), (80, .center), (100, .trailing),
    ]

    /// Charge bars change colour when low; the disk bar has no such state.
    static func tone(_ style: Style, fraction: Double) -> DSTone {
        if case .disk = style { return .normal }
        return DSTone.charge(percent: fraction * 100)
    }

    /// "82 percent", with "low" or "very low" for a charge in a warning state.
    static func spoken(_ style: Style, fraction: Double) -> String {
        let percent = String(format: "%.0f", min(1, max(0, fraction)) * 100)
        var parts = [DSStrings.percentSpoken(percent)]
        switch tone(style, fraction: fraction) {
        case .normal: break
        case .warning: parts.append(DSStrings.low)
        case .critical: parts.append(DSStrings.veryLow)
        }
        return parts.joined(separator: DSStrings.listSeparator)
    }

    var body: some View {
        if let fraction, fraction.isFinite {
            let colors = palette
            let metrics = Self.metrics(style, segments: segments)
            let tone = Self.tone(style, fraction: fraction)
            Canvas { context, _ in
                context.dsSegmentedBar(origin: .zero, segments: metrics.segments, height: metrics.height,
                                       radius: metrics.radius, fraction: fraction, ink: tone.fillInk(),
                                       palette: colors)
                guard metrics.scaleHeight > 0 else { return }
                for mark in Self.scale {
                    // 20 is where the charge starts to warn, so its label says so in colour too.
                    let ink: DSInk = mark.value == 20 ? .warn : .ink3
                    context.dsDraw(DSType.text("\(mark.value)", .tick, colors.color(ink)),
                                   x: metrics.segments.width * CGFloat(mark.value) / 100,
                                   baseline: metrics.height + 13, anchor: mark.anchor)
                }
            }
            .frame(width: metrics.size.width, height: metrics.size.height)
            .dsInstrument(label: Self.label(style), value: Self.spoken(style, fraction: fraction))
        }
    }

    static func label(_ style: Style) -> String {
        if case .disk = style { return DSStrings.diskUsed }
        return DSStrings.charge
    }
}

// MARK: - State band

/// A state over a long window as one row of the disk bar's cells (3 pt, 1 pt apart, 6 pt high),
/// oldest on the left: lit where the state held, the track where it did not, no cell where
/// nothing was recorded; the window's time labels under it, as a chart's axis has them.
struct DSStateBand: View, Equatable {
    /// One flag per cell, oldest first; nil: not recorded.
    let cells: [Bool?]
    let axis: DSTimeAxis
    /// What the band shows, for VoiceOver, and the hours it spans.
    var label: String = ""
    var hours = 24
    @DSTheme() private var palette

    static let pitch: CGFloat = 4
    static let barHeight: CGFloat = 6
    /// The bar, the ticks under it and a line of tick labels.
    static let height: CGFloat = 22

    /// Cells across `width`, at the disk bar's pitch.
    static func cells(width: CGFloat) -> Int { DSSegments.fineCount(width: width) }

    /// "16 of 24 hours": how long the state held, for VoiceOver.
    static func spoken(_ cells: [Bool?], hours: Int) -> String {
        guard !cells.isEmpty else { return DSStrings.noReadingsYet }
        let lit = Double(cells.filter { $0 == true }.count) / Double(cells.count) * Double(hours)
        return DSStrings.hoursOf(Int(lit.rounded()), hours)
    }

    var body: some View {
        if !cells.isEmpty {
            let colors = palette
            let cells = cells
            let axis = axis
            let width = CGFloat(cells.count) * Self.pitch - 1
            Canvas { context, size in
                var lit = Path()
                var track = Path()
                for (index, cell) in cells.enumerated() {
                    guard let cell else { continue }
                    let rect = CGRect(x: CGFloat(index) * Self.pitch, y: 0, width: Self.pitch - 1, height: Self.barHeight)
                    if cell { lit.addPath(.dsRounded(rect, radius: 0.75)) } else { track.addPath(.dsRounded(rect, radius: 0.75)) }
                }
                context.fill(track, with: .color(colors.track.color))
                context.fill(lit, with: .color(colors.color(DSTone.normal.fillInk())))
                var ticks = Path()
                for (index, text) in axis.labels.enumerated() {
                    let x = axis.x(index: index, width: width)
                    let tickX = min(width - 0.5, DSSeriesLayout.crisp(x))
                    ticks.move(to: CGPoint(x: tickX, y: Self.barHeight + 2))
                    ticks.addLine(to: CGPoint(x: tickX, y: Self.barHeight + 5))
                    let anchor: DSTextAnchor = index == 0 ? .leading : (index == axis.labels.count - 1 ? .trailing : .center)
                    context.dsDraw(DSType.text(text, .tick, colors.color(.ink3)), x: x, baseline: size.height - 2, anchor: anchor)
                }
                context.stroke(ticks, with: .color(colors.color(.axis)), lineWidth: 1)
            }
            .frame(width: width, height: Self.height)
            .dsInstrument(label: label, value: Self.spoken(cells, hours: hours))
        }
    }
}

// MARK: - Tick gauge

enum DSTickGaugeLayout {
    static let baselineY: CGFloat = 12
    static let height: CGFloat = 30

    /// x of a percentage on a gauge `width` wide; half a point in from each end so the first
    /// and last tick are whole.
    static func x(percent: Double, width: CGFloat) -> CGFloat {
        let clamped = min(100, max(0, percent.isFinite ? percent : 0))
        return 0.5 + CGFloat(clamped / 100) * (width - 1)
    }

    /// Ticks every 5 %, majors (with a label) every 25 %.
    static let ticks: [(percent: Int, major: Bool)] = stride(from: 0, through: 100, by: 5).map { ($0, $0 % 25 == 0) }

    /// The threshold label sits left of its tick while the marker is at or right of the
    /// threshold, and moves to the right of the tick when the value has dropped below it, so
    /// the marker never covers it.
    static func labelLeftOfThreshold(percent: Double, threshold: Double) -> Bool {
        percent >= threshold
    }

    /// Leading edge of the threshold label: 3 pt left of its tick or 6 pt right of it (see
    /// `labelLeftOfThreshold`), but never outside the gauge. A label wider than the room on
    /// its side (a long translation, a threshold near an end) is pushed back in.
    static func thresholdLabelX(percent: Double, threshold: Double, labelWidth: CGFloat, width: CGFloat) -> CGFloat {
        let tick = x(percent: threshold, width: width)
        let preferred = labelLeftOfThreshold(percent: percent, threshold: threshold) ? tick - 3 - labelWidth : tick + 6
        return max(0, min(preferred, width - labelWidth))
    }

    /// Below the service threshold the fill and marker turn to the warning colour (next to the
    /// label that says what the threshold means).
    static func tone(percent: Double, threshold: Double?) -> DSTone {
        guard let threshold, percent.isFinite, threshold.isFinite else { return .normal }
        return percent < threshold ? .warning : .normal
    }

    /// The value is spoken as it is drawn: clamped to 0…100.
    static func spoken(percent: Double, threshold: Double?) -> String {
        let shown = percent.isFinite ? min(100, max(0, percent)) : 0
        var parts = [DSStrings.percentSpoken(String(format: "%.0f", shown))]
        if let threshold, threshold.isFinite {
            parts.append(DSStrings.serviceBelowSpoken(String(format: "%.0f", threshold)))
        }
        return parts.joined(separator: DSStrings.listSeparator)
    }
}

/// The capacity-ratio gauge: a 0…100 rule with ticks, a fill and marker at the value, and a
/// warn tick at the service threshold. 388 × 30 pt. Without a value nothing is drawn.
struct DSTickGauge: View, Equatable {
    /// 0…100; larger values are drawn at 100.
    let percent: Double?
    /// The "service below" threshold; nil draws no threshold tick.
    var threshold: Double? = 80
    var width: CGFloat = DSGrid.column
    /// What the gauge measures, for VoiceOver.
    var label: String = DSStrings.capacityRatio
    @DSTheme() private var palette

    var body: some View {
        if let percent, percent.isFinite {
            let colors = palette
            let limit = threshold.flatMap { $0.isFinite ? $0 : nil }
            Canvas { context, size in
                typealias L = DSTickGaugeLayout
                let y = L.baselineY
                var minor = Path()
                var major = Path()
                for tick in L.ticks {
                    let x = L.x(percent: Double(tick.percent), width: size.width)
                    if tick.major {
                        major.move(to: CGPoint(x: x, y: y))
                        major.addLine(to: CGPoint(x: x, y: y + 7))
                        let anchor: DSTextAnchor = tick.percent == 0 ? .leading : tick.percent == 100 ? .trailing : .center
                        let labelX: CGFloat = tick.percent == 0 ? 0 : tick.percent == 100 ? size.width : x
                        context.dsDraw(DSType.text("\(tick.percent)", .tick, colors.color(.ink3)),
                                       x: labelX, baseline: y + 17, anchor: anchor)
                    } else {
                        minor.move(to: CGPoint(x: x, y: y))
                        minor.addLine(to: CGPoint(x: x, y: y + 4))
                    }
                }
                context.stroke(minor, with: .color(colors.ink3.color(opacity: 0.75)), lineWidth: 1)
                context.stroke(major, with: .color(colors.color(.ink2)), lineWidth: 1)
                var axis = Path()
                axis.move(to: CGPoint(x: 0, y: y))
                axis.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(axis, with: .color(colors.color(.axis)), lineWidth: 1)

                let valueX = L.x(percent: percent, width: size.width)
                let ink = L.tone(percent: percent, threshold: limit).fillInk()
                var fill = Path()
                fill.move(to: CGPoint(x: 0, y: y))
                fill.addLine(to: CGPoint(x: valueX, y: y))
                context.stroke(fill, with: .color(colors.color(ink)), lineWidth: 2.5)

                if let limit {
                    let x = L.x(percent: limit, width: size.width)
                    var tick = Path()
                    tick.move(to: CGPoint(x: x, y: y - 5))
                    tick.addLine(to: CGPoint(x: x, y: y + 7))
                    context.stroke(tick, with: .color(colors.color(.warn)), lineWidth: 1.5)
                    let text = context.resolve(DSType.text(DSStrings.serviceBelow(String(format: "%.0f", limit)), .tick, colors.color(.ink3)))
                    let labelX = L.thresholdLabelX(percent: percent, threshold: limit,
                                                   labelWidth: context.dsMeasure(text).width, width: size.width)
                    context.dsDraw(text, x: labelX, baseline: y - 4, anchor: .leading)
                }

                var marker = Path()
                marker.move(to: CGPoint(x: valueX - 4, y: y - 9))
                marker.addLine(to: CGPoint(x: valueX + 4, y: y - 9))
                marker.addLine(to: CGPoint(x: valueX, y: y - 2))
                marker.closeSubpath()
                context.fill(marker, with: .color(colors.color(ink)))
            }
            .frame(width: width, height: DSTickGaugeLayout.height)
            .dsInstrument(label: label, value: DSTickGaugeLayout.spoken(percent: percent, threshold: limit))
        }
    }
}

// MARK: - Mini gauge (accessories)

/// The charge of one part of an accessory.
struct DSGaugeReading: Equatable, Identifiable {
    /// "L", "R" or "C" for the parts of earbuds; nil for a single battery.
    var key: String? = nil
    /// 0…100.
    let percent: Double

    /// The key; a row identifies its gauges by position, since two gauges may have no key.
    var id: String { key ?? "" }
}

/// A ten-cell gauge for an accessory: optional key, a 39 × 5 pt bar and the percentage in a
/// fixed 30 pt field. Warn at 20 % or less, crit at 10 % or less. 74 pt wide, 87 pt with a
/// key; 12 pt high. Without a value nothing is drawn.
struct DSMiniGauge: View, Equatable {
    let percent: Double?
    var key: String? = nil
    @DSTheme() private var palette

    static let keyWidth: CGFloat = 8
    static let spacing: CGFloat = 5
    static let barWidth: CGFloat = 39
    static let barHeight: CGFloat = 5
    static let valueWidth: CGFloat = 30
    static let height: CGFloat = 12

    static func width(hasKey: Bool) -> CGFloat {
        (hasKey ? keyWidth + spacing : 0) + barWidth + spacing + valueWidth
    }

    /// "Left 80 percent", "14 percent, low"
    static func spoken(percent: Double, key: String?) -> String {
        var parts: [String] = []
        let value = DSStrings.percentSpoken(String(format: "%.0f", min(100, max(0, percent))))
        if let key {
            let name: String
            switch key {
            case "L": name = DSStrings.partLeft
            case "R": name = DSStrings.partRight
            case "C": name = DSStrings.partCase
            default: name = key
            }
            parts.append(DSStrings.keyed(name, value: value))
        } else {
            parts.append(value)
        }
        switch DSTone.charge(percent: percent) {
        case .normal: break
        case .warning: parts.append(DSStrings.low)
        case .critical: parts.append(DSStrings.veryLow)
        }
        return parts.joined(separator: DSStrings.listSeparator)
    }

    var body: some View {
        if let percent, percent.isFinite {
            let colors = palette
            let keyText = key
            let tone = DSTone.charge(percent: percent)
            Canvas { context, size in
                let midY = size.height / 2
                var x: CGFloat = 0
                if let keyText {
                    context.draw(DSType.text(keyText, .keycap, colors.color(.ink3)),
                                 at: CGPoint(x: 0, y: midY), anchor: .leading)
                    x = Self.keyWidth + Self.spacing
                }
                context.dsSegmentedBar(origin: CGPoint(x: x, y: midY - Self.barHeight / 2),
                                       segments: DSSegments(count: 10, gap: 1, width: Self.barWidth),
                                       height: Self.barHeight, radius: 0.75, fraction: percent / 100,
                                       ink: tone.fillInk(), palette: colors)
                if let value = DSFormat.percent(min(100, max(0, percent))) {
                    context.draw(DSType.text(value, .tableNumber, colors.color(tone.textInk)),
                                 at: CGPoint(x: size.width, y: midY), anchor: .trailing)
                }
            }
            .frame(width: Self.width(hasKey: key != nil), height: Self.height)
            .dsInstrument(label: DSStrings.charge, value: Self.spoken(percent: percent, key: key))
        }
    }
}

/// An accessory row: the kind of device on the left, its gauges on the right, 22 pt high.
/// The name is the device kind ("AirPods", "Keyboard"), never a user-assigned name.
/// Without gauges nothing is drawn.
///
/// The gauges sit 14 pt apart, right-aligned on the column's edge; the name takes the rest
/// with at least `nameGap` before the first gauge (the gauges' spacing does not apply around
/// the name, which left "Headphones" 20 pt short beside three keyed gauges).
struct DSAccessoryRow: View, Equatable {
    let name: String
    let gauges: [DSGaugeReading]
    @DSTheme() private var palette

    static let gaugeSpacing: CGFloat = 14
    static let nameGap: CGFloat = 8

    /// Width left for the name beside `gauges` in a column `width` wide.
    static func nameRoom(gauges: [DSGaugeReading], width: CGFloat = DSGrid.column) -> CGFloat {
        let gaugeWidths = gauges.map { DSMiniGauge.width(hasKey: $0.key != nil) }.reduce(0, +)
        return width - nameGap - gaugeWidths - gaugeSpacing * CGFloat(max(0, gauges.count - 1))
    }

    var body: some View {
        if !gauges.isEmpty {
            HStack(alignment: .center, spacing: 0) {
                DSType.text(name, .name, .ink1, in: palette)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: Self.nameGap)
                HStack(alignment: .center, spacing: Self.gaugeSpacing) {
                    ForEach(Array(gauges.enumerated()), id: \.offset) { _, gauge in
                        DSMiniGauge(percent: gauge.percent, key: gauge.key)
                    }
                }
            }
            .frame(height: 22)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(Text(verbatim: name))
        }
    }
}
