import AppKit
import CoreText

// Menu bar item images: CPU sparkline, core bars, the CPU / MEM dual line and the network
// two-line. Each variant is a small value that holds its content ALREADY QUANTISED, so
// comparing two values answers "is a redraw worth it?": a value that compares equal draws the
// same pixels. Each has a width that depends on the machine and the language only, never on
// the readings, so the items next to it in the menu bar do not move.
//
// The drawing functions are pure: they take a CGContext with its origin at the top left and
// draw black at some alpha, nothing else, which is what a template image is.

/// Shared measures and helpers of the menu bar images.
enum DSMenuBar {
    /// Height of every image: the menu bar's.
    static let height: CGFloat = 22
    /// Alpha of an empty bar track.
    static let trackAlpha: CGFloat = 0.25
    /// Alpha of the sparkline's baseline.
    static let baselineAlpha: CGFloat = 0.35
    /// Alpha of the small row labels of the dual line.
    static let labelAlpha: CGFloat = 0.75
    /// Baselines of the two 10 pt rows of the two-line variants.
    static let rowBaselines: [CGFloat] = [9.5, 19.5]

    /// Values of the two-line variants: 9 pt semibold with digits of one width.
    static func valueFont() -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
    }

    /// Row labels: 6.5 pt semibold capitals; a label that is not plain Latin (Chinese) is
    /// illegible that small and gets 8 pt medium.
    static func labelFont(for label: String) -> NSFont {
        let latin = label.unicodeScalars.allSatisfy { $0.isASCII }
        return latin ? NSFont.systemFont(ofSize: 6.5, weight: .semibold) : NSFont.systemFont(ofSize: 8, weight: .medium)
    }

    private static func makeLine(_ string: String, font: NSFont) -> CTLine {
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ]
        return CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
    }

    /// Advance width of a single line of text.
    static func textWidth(_ string: String, font: NSFont) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(makeLine(string, font: font), nil, nil, nil))
    }

    enum Anchor {
        case leading, trailing
    }

    /// Draws one line of text in black at `alpha` with its baseline at `baseline`, in a context
    /// whose y axis points down.
    static func drawText(_ string: String, font: NSFont, alpha: CGFloat, x: CGFloat, baseline: CGFloat,
                         anchor: Anchor, in context: CGContext) {
        let line = makeLine(string, font: font)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        context.saveGState()
        context.setFillColor(CGColor(gray: 0, alpha: alpha))
        // Text is defined with y up; flipping its matrix alone keeps the glyphs upright here.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: anchor == .leading ? x : x - width, y: baseline)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// A template image that draws itself at the scale of whatever screen shows it.
    static func image(size: CGSize, draw: @escaping @Sendable (CGContext) -> Void) -> NSImage {
        let image = NSImage(size: size, flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(context)
            return true
        }
        image.isTemplate = true
        return image
    }

    /// The same drawing as a bitmap at an explicit scale (gallery, checks, timing).
    /// RGBA, premultiplied; a template drawing leaves red, green and blue at zero.
    static func render(size: CGSize, scale: CGFloat, draw: (CGContext) -> Void) -> CGImage? {
        let width = Int((size.width * scale).rounded(.up))
        let height = Int((size.height * scale).rounded(.up))
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        draw(context)
        return context.makeImage()
    }
}

// MARK: - CPU sparkline

/// The CPU sparkline: a 30 × 14 pt plot of the last 24 samples over a faint baseline, and
/// nothing else. The percentage beside it stays the status item's ordinary title.
///
/// The plot scales to the smallest of 25 / 50 / 100 % that contains the window peak (the rule
/// of the GPU matrix): on a fixed 0…100 scale a Mac idling at 6 % would draw a flat line.
/// The title next to it carries the absolute number.
struct DSMenuBarSparkline: Equatable, Sendable {
    static let sampleCount = 24
    static let plot = CGSize(width: 30, height: 14)
    static let size = CGSize(width: 30, height: DSMenuBar.height)
    /// Levels are half points above the baseline, so one level is one pixel on a 2x display.
    static let maxLevel = 23

    /// One level per sample, oldest first; nil where a sample is missing. This is the
    /// quantised content: two sparklines with equal levels are the same image.
    let levels: [Int?]

    /// Loads in percent, oldest first; only the newest 24 are used.
    init(samples: [Double?]) {
        let window = DSSeries.window(samples, capacity: Self.sampleCount)
        let ceiling = DSNiceScale.percentCeiling(peak: DSSeries.peak(window))
        levels = window.map { sample -> Int? in
            guard let sample else { return nil }
            return Self.level(percent: sample, ceiling: ceiling)
        }
    }

    static func level(percent: Double, ceiling: Double) -> Int {
        guard ceiling > 0, percent.isFinite else { return 0 }
        return Int((min(1, max(0, percent / ceiling)) * Double(maxLevel)).rounded())
    }

    /// Centre of the stroke for a sample; a window that is not full is right-aligned.
    static func point(index: Int, count: Int, level: Int) -> CGPoint {
        let slot = index + sampleCount - min(count, sampleCount)
        let x = 0.75 + CGFloat(slot) * (plot.width - 1.5) / CGFloat(sampleCount - 1)
        return CGPoint(x: x, y: 16.3 - CGFloat(level) * 0.5)
    }

    func draw(in context: CGContext) {
        context.setFillColor(CGColor(gray: 0, alpha: DSMenuBar.baselineAlpha))
        context.fill(CGRect(x: 0, y: 17, width: Self.plot.width, height: 1))
        context.setStrokeColor(CGColor(gray: 0, alpha: 1))
        context.setFillColor(CGColor(gray: 0, alpha: 1))
        context.setLineWidth(1.3)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        for run in DSSeries.runs(levels.map { $0.map { Double($0) } }) {
            let points = run.map { Self.point(index: $0, count: levels.count, level: levels[$0] ?? 0) }
            guard let first = points.first else { continue }
            if points.count == 1 {
                context.fillEllipse(in: CGRect(x: first.x - 0.8, y: first.y - 0.8, width: 1.6, height: 1.6))
                continue
            }
            context.beginPath()
            context.move(to: first)
            for point in points.dropFirst() { context.addLine(to: point) }
            context.strokePath()
        }
    }

    var image: NSImage {
        let content = self
        return DSMenuBar.image(size: Self.size) { content.draw(in: $0) }
    }
}

// MARK: - Core bars

/// One bar per core on a 25 % track, performance cores first with a wider gap before the
/// efficiency cores. Heights are whole points (0…13): that is the quantised content.
struct DSMenuBarCoreBars: Equatable, Sendable {
    static let barHeight = 13
    static let top: CGFloat = 4
    /// Extra space between two clusters, on top of the ordinary gap.
    static let clusterGap: CGFloat = 2

    /// Bar heights in points per cluster (performance, efficiency, others); empty clusters are dropped.
    let groups: [[Int]]

    /// Loads in percent, 0…100. A load that is not a number keeps its bar as an empty track,
    /// so the width never depends on a reading.
    init(performance: [Double], efficiency: [Double], other: [Double] = []) {
        groups = [performance, efficiency, other].filter { !$0.isEmpty }.map { $0.map { Self.height(percent: $0) } }
    }

    /// Whole points of fill for a load: any load above zero shows at least 1 pt, so a busy
    /// core is never drawn as an idle one.
    static func height(percent: Double) -> Int {
        guard percent.isFinite, percent > 0 else { return 0 }
        return min(barHeight, max(1, Int((min(100, percent) / 100 * Double(barHeight)).rounded())))
    }

    /// 2.5 pt bars with 1.5 pt gaps; more than 12 cores get 1.5 pt bars with 1 pt gaps so a
    /// 16-core machine still takes about 42 pt of the menu bar instead of 66.
    static func metrics(coreCount: Int) -> (bar: CGFloat, gap: CGFloat) {
        coreCount > 12 ? (1.5, 1) : (2.5, 1.5)
    }

    /// Width for clusters of the given sizes, rounded up to whole points: it depends on the
    /// machine only. 4P + 4E is 34 pt (33.5 of bars and insets).
    static func width(clusters: [Int]) -> CGFloat {
        let sizes = clusters.filter { $0 > 0 }
        let count = sizes.reduce(0, +)
        guard count > 0 else { return 1 }
        let measure = metrics(coreCount: count)
        let content = CGFloat(count) * measure.bar + CGFloat(count - 1) * measure.gap + CGFloat(sizes.count - 1) * clusterGap
        return (content + 1).rounded(.up)
    }

    /// Leading edge of bar `index` of cluster `group`.
    static func barX(group: Int, index: Int, clusters: [Int]) -> CGFloat {
        let measure = metrics(coreCount: clusters.reduce(0, +))
        var before = 0
        for position in 0..<min(group, clusters.count) { before += clusters[position] }
        return 0.5 + CGFloat(before + index) * (measure.bar + measure.gap) + CGFloat(group) * clusterGap
    }

    var clusters: [Int] { groups.map { $0.count } }
    var size: CGSize { CGSize(width: Self.width(clusters: clusters), height: DSMenuBar.height) }

    func draw(in context: CGContext) {
        let sizes = clusters
        let bar = Self.metrics(coreCount: sizes.reduce(0, +)).bar
        let bottom = Self.top + CGFloat(Self.barHeight)
        for (groupIndex, group) in groups.enumerated() {
            for (index, height) in group.enumerated() {
                let x = Self.barX(group: groupIndex, index: index, clusters: sizes)
                context.setFillColor(CGColor(gray: 0, alpha: DSMenuBar.trackAlpha))
                context.fill(CGRect(x: x, y: Self.top, width: bar, height: CGFloat(Self.barHeight - height)))
                guard height > 0 else { continue }
                context.setFillColor(CGColor(gray: 0, alpha: 1))
                context.fill(CGRect(x: x, y: bottom - CGFloat(height), width: bar, height: CGFloat(height)))
            }
        }
    }

    var image: NSImage {
        let content = self
        return DSMenuBar.image(size: size) { content.draw(in: $0) }
    }
}

// MARK: - CPU + MEM dual line

/// Two rows, "CPU 23%" over "MEM 71%": a small label on the left, the value right-aligned.
/// The quantised content is the two whole percentages (and the labels of the language).
struct DSMenuBarDualLine: Equatable, Sendable {
    /// Whole percent 0…100; nil when the reading is missing, and the row then shows its label only.
    let cpu: Int?
    let memory: Int?
    let cpuLabel: String
    let memoryLabel: String

    init(cpuPercent: Double?, memoryPercent: Double?) {
        cpu = Self.whole(cpuPercent)
        memory = Self.whole(memoryPercent)
        cpuLabel = DSStrings.menuBarCPU
        memoryLabel = DSStrings.menuBarMemory
    }

    /// The percentage as it is printed: rounded and kept inside 0…100.
    static func whole(_ percent: Double?) -> Int? {
        guard let percent, percent.isFinite else { return nil }
        return Int(min(100, max(0, percent)).rounded())
    }

    static let labelGap: CGFloat = 3

    /// Width of the value field: the widest value there is.
    static func valueFieldWidth() -> CGFloat {
        DSMenuBar.textWidth("100%", font: DSMenuBar.valueFont())
    }

    /// The widest label, a gap and the widest value, rounded up to whole points. It depends on
    /// the language, never on the readings.
    static func width(labels: [String]) -> CGFloat {
        let label = labels.map { DSMenuBar.textWidth($0, font: DSMenuBar.labelFont(for: $0)) }.max() ?? 0
        return (label + labelGap + valueFieldWidth()).rounded(.up)
    }

    var size: CGSize { CGSize(width: Self.width(labels: [cpuLabel, memoryLabel]), height: DSMenuBar.height) }

    func draw(in context: CGContext) {
        let width = size.width
        let rows: [(String, Int?)] = [(cpuLabel, cpu), (memoryLabel, memory)]
        for (index, row) in rows.enumerated() {
            let baseline = DSMenuBar.rowBaselines[index]
            DSMenuBar.drawText(row.0, font: DSMenuBar.labelFont(for: row.0), alpha: DSMenuBar.labelAlpha,
                               x: 0, baseline: baseline, anchor: .leading, in: context)
            guard let value = row.1 else { continue }
            DSMenuBar.drawText("\(value)%", font: DSMenuBar.valueFont(), alpha: 1,
                               x: width, baseline: baseline, anchor: .trailing, in: context)
        }
    }

    var image: NSImage {
        let content = self
        return DSMenuBar.image(size: size) { content.draw(in: $0) }
    }
}

// MARK: - Network two-line

/// A rate as the menu bar prints it: at most three characters of number and a unit letter.
struct DSMenuBarRate: Equatable, Sendable {
    let number: String
    let unit: String

    /// "184 K"
    var text: String { "\(number) \(unit)" }
}

/// Two rows, "↑ 184 K" over "↓ 2.4 M": an arrow, the number right-aligned in a fixed field and
/// a unit letter. The quantised content is the two printed rates.
struct DSMenuBarNetwork: Equatable, Sendable {
    /// nil when the rate was not read; the row then shows its arrow only.
    let upload: DSMenuBarRate?
    let download: DSMenuBarRate?

    static let units = ["K", "M", "G", "T"]
    static let arrow = CGSize(width: 6, height: 8)
    static let arrowGap: CGFloat = 3
    static let unitGap: CGFloat = 2

    /// Rates in bytes per second.
    init(uploadBytesPerSecond: Double?, downloadBytesPerSecond: Double?) {
        upload = Self.rate(uploadBytesPerSecond)
        download = Self.rate(downloadBytesPerSecond)
    }

    /// At most three characters and a unit: "0.8 K", "9.9 K", "10 K", "184 K", "2.4 M".
    /// Binary units, starting at K (a rate in bytes would flicker with detail nobody reads);
    /// the unit steps up at 999.5 so the number never needs a fourth character.
    static func rate(_ bytesPerSecond: Double?) -> DSMenuBarRate? {
        guard let bytesPerSecond, bytesPerSecond.isFinite, bytesPerSecond >= 0 else { return nil }
        var value = bytesPerSecond / 1024
        var index = 0
        while index < units.count - 1, value >= 999.5 {
            value /= 1024
            index += 1
        }
        value = min(999, value)
        let number = value < 9.95 ? String(format: "%.1f", value) : String(format: "%.0f", value)
        return DSMenuBarRate(number: number, unit: units[index])
    }

    /// Width of the number field: three digits.
    static func numberFieldWidth() -> CGFloat {
        DSMenuBar.textWidth("999", font: DSMenuBar.valueFont())
    }

    static func unitFieldWidth() -> CGFloat {
        units.map { DSMenuBar.textWidth($0, font: DSMenuBar.valueFont()) }.max() ?? 0
    }

    /// Arrow, number field and the widest unit letter, rounded up to whole points: the same for every reading.
    static func width() -> CGFloat {
        (arrow.width + arrowGap + numberFieldWidth() + unitGap + unitFieldWidth()).rounded(.up)
    }

    static var size: CGSize { CGSize(width: width(), height: DSMenuBar.height) }

    func draw(in context: CGContext) {
        let numberRight = Self.arrow.width + Self.arrowGap + Self.numberFieldWidth()
        let rows: [(DSMenuBarRate?, Bool)] = [(upload, true), (download, false)]
        for (index, row) in rows.enumerated() {
            let baseline = DSMenuBar.rowBaselines[index]
            Self.drawArrow(up: row.1, centerY: baseline - 3.5, in: context)
            guard let rate = row.0 else { continue }
            DSMenuBar.drawText(rate.number, font: DSMenuBar.valueFont(), alpha: 1,
                               x: numberRight, baseline: baseline, anchor: .trailing, in: context)
            DSMenuBar.drawText(rate.unit, font: DSMenuBar.valueFont(), alpha: 1,
                               x: numberRight + Self.unitGap, baseline: baseline, anchor: .leading, in: context)
        }
    }

    private static func drawArrow(up: Bool, centerY: CGFloat, in context: CGContext) {
        let half = arrow.height / 2 - 0.6
        let tip = up ? centerY - half : centerY + half
        let tail = up ? centerY + half : centerY - half
        let wing = up ? tip + 2.6 : tip - 2.6
        let middle = arrow.width / 2
        context.setStrokeColor(CGColor(gray: 0, alpha: 1))
        context.setLineWidth(1.2)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        context.beginPath()
        context.move(to: CGPoint(x: middle, y: tail))
        context.addLine(to: CGPoint(x: middle, y: tip))
        context.move(to: CGPoint(x: middle - 2.4, y: wing))
        context.addLine(to: CGPoint(x: middle, y: tip))
        context.addLine(to: CGPoint(x: middle + 2.4, y: wing))
        context.strokePath()
    }

    var image: NSImage {
        let content = self
        return DSMenuBar.image(size: Self.size) { content.draw(in: $0) }
    }
}
