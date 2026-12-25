import SwiftUI

// The two cell instruments: the dot-matrix sparkline (GPU) and the per-core heat strip.
// Both quantise a load into a few steps; the step rules are pure and checked.

// MARK: - Dot matrix

/// Rules of the dot-matrix sparkline: 46 columns of 5 dots, newest sample on the right.
enum DSDotMatrixLayout {
    static let columns = 46
    static let rows = 5
    static let pitch: CGFloat = 4
    static let radius: CGFloat = 1.15
    static let size = CGSize(width: 186, height: 20)

    /// The width of a matrix of `count` columns (186 pt for 46).
    static func width(columns count: Int) -> CGFloat { CGFloat(count) * pitch + 2 }

    /// The most columns that fit `width` (a block narrower than the GPU cell).
    static func columns(fitting width: CGFloat) -> Int { min(columns, max(8, Int((width - 2) / pitch))) }

    /// The newest 46 samples, clamped to 0…100; a value that is not a number is a gap.
    static func window(_ samples: [Double?], columns: Int = columns) -> [Double?] {
        DSSeries.window(samples, capacity: columns).map { sample -> Double? in
            guard let sample else { return nil }
            return min(100, max(0, sample))
        }
    }

    /// The smallest of 25 / 50 / 100 % that contains the window peak: five dots cannot show a
    /// GPU idling at 6 % on a 0…100 scale, and a ceiling of the peak itself would have no name.
    static func ceiling(_ samples: [Double?]) -> Double {
        DSNiceScale.percentCeiling(peak: DSSeries.peak(window(samples)))
    }

    /// Lit dots of a column: `round(value / ceiling × 5)`, at least one for any load above
    /// zero so activity never disappears, none for zero or a missing sample.
    static func litRows(value: Double?, ceiling: Double) -> Int {
        guard let value, value.isFinite, value > 0, ceiling > 0 else { return 0 }
        // Clamped before the conversion: a huge ratio (or a tiny ceiling) must not overflow Int.
        let ratio = min(Double(rows), value / ceiling * Double(rows))
        guard ratio.isFinite else { return rows }
        return min(rows, max(1, Int(ratio.rounded())))
    }

    /// Lit dots for each of the 46 columns; a window that is not full is right-aligned.
    static func lit(_ samples: [Double?], columns: Int = columns) -> [Int] {
        let recent = window(samples, columns: columns)
        let ceiling = DSNiceScale.percentCeiling(peak: DSSeries.peak(recent))
        var result = [Int](repeating: 0, count: columns)
        let offset = columns - recent.count
        for (index, sample) in recent.enumerated() {
            result[offset + index] = litRows(value: sample, ceiling: ceiling)
        }
        return result
    }

    /// Centre of a dot; row 0 is the bottom row.
    static func center(column: Int, row: Int) -> CGPoint {
        CGPoint(x: 3 + CGFloat(column) * pitch, y: size.height - 2 - CGFloat(row) * pitch)
    }

    /// "last 2 minutes: now 12%, maximum 31%, scale 0 to 50%"
    static func spoken(_ samples: [Double?], window name: String) -> String {
        let recent = window(samples)
        guard let stats = DSSeriesStats.make(recent) else { return DSStrings.spokenWindow(name, DSStrings.noReadingsYet) }
        var parts: [String] = []
        if let last = stats.last, let text = DSFormat.percent(last) { parts.append(DSStrings.spokenNow(text)) }
        if let text = DSFormat.percent(stats.maximum) { parts.append(DSStrings.spokenMaximum(text)) }
        if let text = DSFormat.percent(ceiling(samples)) { parts.append(DSStrings.spokenScale(text)) }
        return DSStrings.spokenWindow(name, parts.joined(separator: DSStrings.listSeparator))
    }
}

/// GPU utilisation as a dot matrix: 46 samples × 5 dots, lit from the bottom in the accent on
/// a ceiling of 25, 50 or 100 % (`DSDotMatrixLayout.ceiling` gives it, for a caption).
/// 186 × 20 pt. Percent 0…100, oldest first. Without a single sample nothing is drawn.
struct DSDotMatrix: View, Equatable {
    let samples: [Double?]
    var label: String = DSStrings.gpuUsage
    /// The window the columns span, as VoiceOver names it ("last 2 minutes").
    var spokenWindow: String = DSStrings.lastTwoMinutes
    /// Fewer than 46 in a block narrower than the GPU cell (`DSDotMatrixLayout.columns(fitting:)`).
    var columns: Int = DSDotMatrixLayout.columns
    @DSTheme() private var palette

    var body: some View {
        if DSSeries.presentCount(DSDotMatrixLayout.window(samples, columns: columns)) > 0 {
            let colors = palette
            let count = columns
            let lit = DSDotMatrixLayout.lit(samples, columns: count)
            Canvas { context, _ in
                typealias L = DSDotMatrixLayout
                var unlitPath = Path()
                var litPath = Path()
                for column in 0..<count {
                    for row in 0..<L.rows {
                        let center = L.center(column: column, row: row)
                        let rect = CGRect(x: center.x - L.radius, y: center.y - L.radius,
                                          width: L.radius * 2, height: L.radius * 2)
                        if row < lit[column] {
                            litPath.addEllipse(in: rect)
                        } else {
                            unlitPath.addEllipse(in: rect)
                        }
                    }
                }
                context.fill(unlitPath, with: .color(colors.track.color))
                context.fill(litPath, with: .color(colors.accent.color))
            }
            .frame(width: DSDotMatrixLayout.width(columns: count), height: DSDotMatrixLayout.size.height)
            .dsInstrument(label: label, value: DSDotMatrixLayout.spoken(samples, window: spokenWindow))
        }
    }
}

// MARK: - Heat strip

/// One row of the heat strip: a core (or a cluster) and its load history in percent.
struct DSHeatRow: Equatable {
    let label: String
    let samples: [Double?]

    /// The newest sample, for the value column.
    var current: Double? { samples.last ?? nil }
}

/// Layout and step rule of the per-core heat strip.
struct DSHeatStripLayout: Equatable {
    /// Rows by cluster, performance first; clusters are separated by an extra gap.
    let groups: [[DSHeatRow]]
    let rowPitch: CGFloat
    let cellHeight: CGFloat
    let capacity: Int
    /// The strip's width; a block narrower than the column narrows the cell pitch.
    var width: CGFloat = DSHeatStripLayout.width

    /// Label column: the same 17 pt label and 6 pt gap as the segmented core strip.
    static let labelWidth: CGFloat = 23
    static let cellWidth: CGFloat = 4
    /// 60 columns of 4 pt with 1.5 pt gaps end at 351.5 pt and leave 36.5 pt for the value.
    static let columnPitch: CGFloat = 5.5
    static let groupGap: CGFloat = 5
    static let width: CGFloat = DSGrid.column
    /// Eight steps of 12.5 %.
    static let steps = 8

    /// - Performance and efficiency cores are separate groups (P first), labelled P1…, E1…; an M5
    ///   chip's super cores come before them, labelled S1….
    /// - Without that split there is one group and no gap.
    /// - Up to 10 rows are 10 pt apart with 8 pt cells; up to 16 rows 8 pt apart with 6.5 pt
    ///   cells; beyond 16 logical cores each cluster becomes one row of its mean load.
    /// Loads are clamped to 0…100, a value that is not a number is a gap (no cell), and only
    /// the newest `capacity` samples of a row are used.
    ///
    /// A block of a custom layout may ask for `averaged` (one row per cluster, as beyond 16
    /// cores) or `compact` rows (8 pt apart with 8 pt labels, as beyond 10 cores) to fit its
    /// height; rows are never set closer than that.
    static func make(superCores: [[Double?]] = [], performance: [[Double?]], efficiency: [[Double?]], other: [[Double?]] = [],
                     capacity: Int = 60, averaged: Bool = false, compact forcesCompact: Bool = false) -> DSHeatStripLayout {
        let limit = max(2, capacity)
        func clean(_ rows: [[Double?]]) -> [[Double?]] {
            rows.map { row in
                DSSeries.window(row, capacity: limit).map { sample -> Double? in
                    guard let sample else { return nil }
                    return min(100, max(0, sample))
                }
            }
        }
        let all: [(String, [[Double?]])] = [("S", clean(superCores)), ("P", clean(performance)), ("E", clean(efficiency)),
                                            ("C", clean(other))]
        let clusters = all.filter { !$0.1.isEmpty }
        let total = clusters.reduce(0) { $0 + $1.1.count }
        guard total > 0 else {
            return DSHeatStripLayout(groups: [], rowPitch: 10, cellHeight: 8, capacity: limit)
        }
        if total > 16 || averaged {
            let rows = clusters.map { DSHeatRow(label: $0.0, samples: mean($0.1)) }
            return DSHeatStripLayout(groups: [rows], rowPitch: forcesCompact ? 8 : 10, cellHeight: forcesCompact ? 6.5 : 8,
                                     capacity: limit)
        }
        var groups: [[DSHeatRow]] = clusters.map { cluster in
            cluster.1.enumerated().map { DSHeatRow(label: "\(cluster.0)\($0.offset + 1)", samples: $0.element) }
        }
        let split = clusters.filter { $0.0 != "C" }.count > 1
        if !split { groups = [groups.flatMap { $0 }] }
        let compact = total > 10 || forcesCompact
        return DSHeatStripLayout(groups: groups, rowPitch: compact ? 8 : 10, cellHeight: compact ? 6.5 : 8, capacity: limit)
    }

    /// The mean of several rows sample by sample, aligned at the newest sample; a moment at
    /// which no row has a reading stays a gap.
    static func mean(_ rows: [[Double?]]) -> [Double?] {
        let length = rows.map { $0.count }.max() ?? 0
        var result: [Double?] = []
        for position in 0..<length {
            let age = length - 1 - position
            var sum = 0.0
            var count = 0
            for row in rows where row.count > age {
                if let value = row[row.count - 1 - age] {
                    sum += value
                    count += 1
                }
            }
            result.append(count > 0 ? sum / Double(count) : nil)
        }
        return result
    }

    /// The step of a load, 0…7: eight steps of 12.5 %, 100 % in the last one. nil for a
    /// missing sample, which is no cell at all rather than the cell of an idle core.
    static func step(percent: Double?) -> Int? {
        guard let percent, percent.isFinite else { return nil }
        // Clamped to 0…100 before the conversion, which would trap on a value beyond Int.
        let clamped = min(100, max(0, percent))
        return min(steps - 1, max(0, Int((clamped / 12.5).rounded(.down))))
    }

    /// Accent opacity of a step over the track colour. Step 0 is the bare track: a core below
    /// 12.5 % is idle for this purpose, and an idle strip should look empty. The light ramp
    /// starts at 0.28: the light accent over the light track needs that for the first step to
    /// stand 1.4:1 off the track. The dark one needs 0.25 on the dark track (#46494D) and the
    /// increased-contrast track (#4F5257), which are lighter than they were.
    static func opacity(step: Int, dark: Bool) -> Double {
        let ramp: [Double] = dark ? [0, 0.25, 0.37, 0.49, 0.61, 0.74, 0.87, 1] : [0, 0.28, 0.40, 0.52, 0.64, 0.76, 0.88, 1]
        return ramp[min(steps - 1, max(0, step))]
    }

    /// The dark ramp; kept for callers of the earlier form.
    static func opacity(step: Int) -> Double {
        opacity(step: step, dark: true)
    }

    /// The opaque colour of a step for a palette (one fill per step).
    static func rgb(step: Int, palette: DSPalette) -> DSRGB {
        palette.accent.mixed(over: palette.track, opacity: opacity(step: step, dark: palette.isDark))
    }

    var rowCount: Int { groups.reduce(0) { $0 + $1.count } }

    /// Top of the cells of a row.
    func rowTop(group: Int, row: Int) -> CGFloat {
        var before = 0
        for index in 0..<min(group, groups.count) { before += groups[index].count }
        return CGFloat(before + row) * rowPitch + CGFloat(group) * Self.groupGap
    }

    /// Leading edge of the cell of sample `index` in a row of `count` samples (right-aligned).
    func cellX(index: Int, count: Int) -> CGFloat {
        Self.labelWidth + CGFloat(index + capacity - min(count, capacity)) * columnPitch
    }

    /// `columnPitch` at the column's width; the value field keeps its room at any width.
    var columnPitch: CGFloat {
        width == Self.width ? Self.columnPitch : max(Self.cellWidth + 0.5, (width - Self.width + 60 * Self.columnPitch) / 60)
    }

    var size: CGSize {
        guard rowCount > 0 else { return .zero }
        let height = CGFloat(rowCount) * rowPitch - (rowPitch - cellHeight) + CGFloat(groups.count - 1) * Self.groupGap
        return CGSize(width: width, height: height)
    }

    /// "Performance cores: 41, 35, 28, 19 percent. Efficiency cores: 22, 17 percent."
    /// (the newest load of every row; a row without one is left out).
    var spoken: String {
        let rows = groups.flatMap { $0 }
        var sentences: [String] = []
        for prefix in ["S", "P", "E", "C"] {
            let values = rows.filter { $0.label.hasPrefix(prefix) }.compactMap { $0.current }
            guard !values.isEmpty else { continue }
            let list = values.map { String(format: "%.0f", $0) }.joined(separator: DSStrings.listSeparator)
            sentences.append(DSStrings.coreGroup(DSStrings.coreKind(prefix), values: list))
        }
        return sentences.isEmpty ? DSStrings.noReadingsYet : sentences.joined(separator: DSStrings.sentenceGap)
    }
}

/// The per-core block as a history: one row per core (P cores, then E cores), one 4 pt cell
/// per sample, the newest on the right, in eight accent steps over the track colour; the
/// current load of each core is printed at the right. 388 pt wide, 83 pt high for 4P + 4E
/// (`DSHeatStripLayout.make(...).size`). Rows are load histories in percent, oldest first.
/// Without rows nothing is drawn; a missing sample is a missing cell.
struct DSHeatStrip: View, Equatable {
    /// An M5 chip's fastest cores; empty on every other chip.
    let superCores: [[Double?]]
    let performance: [[Double?]]
    let efficiency: [[Double?]]
    /// Cores that are neither, or every core of a machine without a P/E split.
    let other: [[Double?]]
    var capacity: Int = 60
    /// A heat block's choices (`DSHeatStripLayout.make`); the System tab uses none of them.
    var width: CGFloat = DSHeatStripLayout.width
    var averaged = false
    var compact = false
    /// The window the strip spans, as VoiceOver names it ("last 10 minutes").
    var spokenWindow: String
    @DSTheme() private var palette

    init(superCores: [[Double?]] = [], performance: [[Double?]], efficiency: [[Double?]], other: [[Double?]] = [],
         capacity: Int = 60, spokenWindow: String = DSStrings.lastTwoMinutes) {
        self.superCores = superCores
        self.performance = performance
        self.efficiency = efficiency
        self.other = other
        self.capacity = capacity
        self.spokenWindow = spokenWindow
    }

    /// The layout this strip draws.
    var layout: DSHeatStripLayout {
        var layout = DSHeatStripLayout.make(superCores: superCores, performance: performance, efficiency: efficiency, other: other,
                                            capacity: capacity, averaged: averaged, compact: compact)
        layout.width = width
        return layout
    }

    /// A machine without a P/E split: rows are labelled C1…Cn.
    init(cores: [[Double?]], capacity: Int = 60) {
        self.init(performance: [], efficiency: [], other: cores, capacity: capacity)
    }

    var body: some View {
        let strip = self.layout
        if strip.rowCount > 0 {
            let colors = palette
            Canvas { context, _ in
                Self.draw(&context, layout: strip, colors: colors)
            }
            .frame(width: strip.size.width, height: strip.size.height)
            .dsInstrument(label: DSStrings.coreHistory(spokenWindow), value: strip.spoken)
        }
    }

    private static func text(_ string: String, compact: Bool, _ color: Color) -> Text {
        // Rows are 10 pt apart (8 pt when there are more than ten), so the labels are set
        // smaller than the 10 pt meta style: digits and a letter only, SF Mono in every language.
        Text(verbatim: string).font(.system(size: compact ? 8 : 9, design: .monospaced)).foregroundColor(color)
    }

    private static func draw(_ context: inout GraphicsContext, layout: DSHeatStripLayout, colors: DSPalette) {
        typealias L = DSHeatStripLayout
        var buckets = [Path](repeating: Path(), count: L.steps)
        let compact = layout.rowPitch < 10
        let corner = CGSize(width: 1, height: 1)
        for (groupIndex, group) in layout.groups.enumerated() {
            for (rowIndex, row) in group.enumerated() {
                let top = layout.rowTop(group: groupIndex, row: rowIndex)
                let middle = top + layout.cellHeight / 2
                context.draw(text(row.label, compact: compact, colors.color(.ink2)),
                             at: CGPoint(x: 0, y: middle), anchor: .leading)
                if let current = row.current, let value = DSFormat.percent(current) {
                    context.draw(text(value, compact: compact, colors.color(.ink1)),
                                 at: CGPoint(x: layout.width, y: middle), anchor: .trailing)
                }
                let count = row.samples.count
                for (index, sample) in row.samples.enumerated() {
                    guard let step = L.step(percent: sample) else { continue }
                    let rect = CGRect(x: layout.cellX(index: index, count: count), y: top,
                                      width: L.cellWidth, height: layout.cellHeight)
                    buckets[step].addRoundedRect(in: rect, cornerSize: corner)
                }
            }
        }
        for step in 0..<L.steps {
            context.fill(buckets[step], with: .color(L.rgb(step: step, palette: colors).color))
        }
    }
}

/// The key of the heat strip: "0", the eight steps, "100%", and with a `window` the time the
/// strip spans ("· last 10 min"), so its columns are not read as the chart range above.
struct DSHeatLegend: View, Equatable {
    var window: String? = nil
    @DSTheme() private var palette

    static let swatch = CGSize(width: 9, height: 7)
    static let gap: CGFloat = 1

    var body: some View {
        let colors = palette
        let count = DSHeatStripLayout.steps
        let width = CGFloat(count) * (Self.swatch.width + Self.gap) - Self.gap
        HStack(alignment: .center, spacing: 4) {
            DSType.text("0", .tick, .ink3, in: palette).dsSingleLine()
            Canvas { context, _ in
                for step in 0..<count {
                    let rect = CGRect(x: CGFloat(step) * (Self.swatch.width + Self.gap), y: 0,
                                      width: Self.swatch.width, height: Self.swatch.height)
                    context.fill(Path(roundedRect: rect, cornerRadius: 1),
                                 with: .color(DSHeatStripLayout.rgb(step: step, palette: colors).color))
                }
            }
            .frame(width: width, height: Self.swatch.height)
            DSType.text("100%", .tick, .ink3, in: palette).dsSingleLine()
            if let window {
                DSType.text(DSStrings.separator + window, .tick, .ink3, in: palette).dsSingleLine()
            }
        }
        .frame(height: 16)
        .dsInstrument(label: DSStrings.heatLegend, value: window ?? "")
    }
}
