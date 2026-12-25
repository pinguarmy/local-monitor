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
    static let labelAlpha: CGFloat = 0.8
    /// Baselines of the two 10 pt rows of the two-line variants. Whole points, so a baseline
    /// is on a pixel boundary at 1x as well as 2x: on a half point, every horizontal stroke of
    /// a 1x glyph is smeared over two pixel rows.
    static let rowBaselines: [CGFloat] = [9, 19]
    /// Baseline of the one row left when the other reading is missing: centred in the bar
    /// (the digits' cap height is about 6.5 pt, so their middle is at 11), on a whole point.
    static let singleRowBaseline: CGFloat = 14

    /// Baselines for the rows that are drawn: two rows stacked, one row centred, none.
    static func baselines(rowCount: Int) -> [CGFloat] {
        switch rowCount {
        case 1: return [singleRowBaseline]
        case 2: return rowBaselines
        default: return []
        }
    }

    /// Values of the two-line variants: 9 pt semibold with digits of one width.
    static func valueFont() -> NSFont {
        NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .semibold)
    }

    /// Row labels: 7 pt semibold capitals; a label that is not plain Latin (Chinese) is
    /// illegible that small and gets 7.5 pt semibold. (6.5 pt capitals fell between pixel rows
    /// at 1x and read as a grey smudge.)
    static func labelFont(for label: String) -> NSFont {
        labelFont(forLabels: [label])
    }

    /// One font for all the labels of an image, so stacked labels never differ in size or
    /// weight: 7 pt semibold when every label is plain Latin ("CPU", "MEM"), else 7.5 pt
    /// semibold for all of them (zh-Hans: "CPU" over "内存").
    static func labelFont(forLabels labels: [String]) -> NSFont {
        NSFont.systemFont(ofSize: labelSize(forLabels: labels), weight: .semibold)
    }

    /// Point size of `labelFont(forLabels:)`.
    static func labelSize(forLabels labels: [String]) -> CGFloat {
        labels.allSatisfy { $0.unicodeScalars.allSatisfy { $0.isASCII } } ? 7 : 7.5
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
    /// whose y axis points down. The origin is moved to the nearest device pixel, so a
    /// right-aligned value (whose origin is wherever its width puts it) is as crisp at 1x as
    /// a left-aligned label; the move is under half a pixel, so the layout does not change.
    static func drawText(_ string: String, font: NSFont, alpha: CGFloat, x: CGFloat, baseline: CGFloat,
                         anchor: Anchor, in context: CGContext) {
        let line = makeLine(string, font: font)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let origin = pixelAligned(CGPoint(x: anchor == .leading ? x : x - width, y: baseline), in: context)
        context.saveGState()
        context.setFillColor(CGColor(gray: 0, alpha: alpha))
        // Text is defined with y up; flipping its matrix alone keeps the glyphs upright here.
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = origin
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// `point` moved to the nearest whole device pixel of `context`.
    static func pixelAligned(_ point: CGPoint, in context: CGContext) -> CGPoint {
        let device = context.convertToDeviceSpace(point)
        guard device.x.isFinite, device.y.isFinite else { return point }
        return context.convertToUserSpace(CGPoint(x: device.x.rounded(), y: device.y.rounded()))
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

    /// The same drawing as a bitmap at an explicit scale (checks).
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

/// One bar per core on a 25 % track, the fastest kind first with a wider gap before the
/// next. Heights are whole points (0…13): that is the quantised content.
struct DSMenuBarCoreBars: Equatable, Sendable {
    static let barHeight = 13
    static let top: CGFloat = 4
    /// Extra space between two clusters, on top of the ordinary gap.
    static let clusterGap: CGFloat = 2

    /// Bar heights in points per cluster (super, performance, efficiency, others); empty clusters are dropped.
    let groups: [[Int]]

    /// Loads in percent, 0…100. A load that is not a number keeps its bar as an empty track,
    /// so the width never depends on a reading.
    init(superCores: [Double] = [], performance: [Double], efficiency: [Double], other: [Double] = []) {
        groups = [superCores, performance, efficiency, other].filter { !$0.isEmpty }.map { $0.map { Self.height(percent: $0) } }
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
    /// No cores: zero width (the caller shows no image).
    static func width(clusters: [Int]) -> CGFloat {
        let sizes = clusters.filter { $0 > 0 }
        let count = sizes.reduce(0, +)
        guard count > 0 else { return 0 }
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

    /// A bar on the pixel grid of a bitmap at `scale`: the leading edge on a whole pixel and a
    /// whole number of pixels wide. Where the bar is already whole pixels (2.5 pt at 2x) it is
    /// kept; where the pitch is whole pixels (4 pt at 1x) the bar takes all of it but one pixel
    /// of gap (3 px bars, 1 px gaps); otherwise it is rounded down, never under one pixel.
    /// Returned in points.
    static func pixelBar(x: CGFloat, bar: CGFloat, pitch: CGFloat, scale: CGFloat) -> (x: CGFloat, width: CGFloat) {
        guard scale.isFinite, scale > 0 else { return (x, bar) }
        func whole(_ value: CGFloat) -> Bool { abs(value - value.rounded()) < 0.001 }
        let left = (x * scale + 0.001).rounded(.down)
        let pixels: CGFloat
        if whole(bar * scale) {
            pixels = (bar * scale).rounded()
        } else if whole(pitch * scale) {
            pixels = max(1, min((pitch * scale).rounded() - 1, (bar * scale).rounded(.up)))
        } else {
            pixels = max(1, (bar * scale).rounded(.down))
        }
        return (left / scale, pixels / scale)
    }

    var clusters: [Int] { groups.map { $0.count } }
    var size: CGSize { CGSize(width: Self.width(clusters: clusters), height: DSMenuBar.height) }

    /// Draws on the pixel grid of the context: its scale is read from the context's transform.
    func draw(in context: CGContext) {
        let sizes = clusters
        let measure = Self.metrics(coreCount: sizes.reduce(0, +))
        let device = context.userSpaceToDeviceSpaceTransform
        let scale = max(1, (device.a * device.a + device.b * device.b).squareRoot().rounded())
        let bottom = Self.top + CGFloat(Self.barHeight)
        for (groupIndex, group) in groups.enumerated() {
            for (index, height) in group.enumerated() {
                let snapped = Self.pixelBar(x: Self.barX(group: groupIndex, index: index, clusters: sizes),
                                            bar: measure.bar, pitch: measure.bar + measure.gap, scale: scale)
                let x = snapped.x
                let bar = snapped.width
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

    /// The image, or nil for a machine without cores to show.
    var displayImage: NSImage? { groups.isEmpty ? nil : image }
}

// MARK: - CPU + MEM dual line

/// Two rows, "CPU 23%" over "MEM 71%": a small label on the left, the value right-aligned.
/// The quantised content is the two whole percentages (and the labels of the language).
/// A reading that is missing removes its whole row (no label without a value); the row left is
/// centred, and with neither reading there is no image (`displayImage` is nil). The width
/// stays that of both rows, so the menu bar does not move when a reading comes and goes.
struct DSMenuBarDualLine: Equatable, Sendable {
    /// One row that is drawn: its label and whole percent.
    struct Row: Equatable, Sendable {
        let label: String
        let value: Int
    }

    /// Whole percent 0…100; nil when the reading is missing, and its row is then left out.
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
        let font = DSMenuBar.labelFont(forLabels: labels)
        let label = labels.map { DSMenuBar.textWidth($0, font: font) }.max() ?? 0
        return (label + labelGap + valueFieldWidth()).rounded(.up)
    }

    /// The Latin labels, drawn in every language on a 1x screen.
    static let latinLabels = ["CPU", "MEM"]

    /// The labels drawn at a backing `scale`: at 1x a Chinese label ("内存" at 7.5 pt) is a grey
    /// smudge, so a screen under 1.5x gets the Latin ones; at 2x the language's own.
    static func drawnLabels(_ labels: [String], scale: CGFloat) -> [String] {
        scale.isFinite && scale < 1.5 ? latinLabels : labels
    }

    /// Wide enough for the language's labels and the Latin ones, so the item keeps one width
    /// whichever screen draws it.
    var size: CGSize {
        CGSize(width: max(Self.width(labels: [cpuLabel, memoryLabel]), Self.width(labels: Self.latinLabels)),
               height: DSMenuBar.height)
    }

    /// The rows that are drawn, top to bottom: CPU then memory, each only with its reading.
    var rows: [Row] {
        [(cpuLabel, cpu), (memoryLabel, memory)].compactMap { label, value in value.map { Row(label: label, value: $0) } }
    }

    func draw(in context: CGContext) {
        let width = size.width
        let scale = abs(context.userSpaceToDeviceSpaceTransform.a)
        let labels = Self.drawnLabels([cpuLabel, memoryLabel], scale: scale)
        let font = DSMenuBar.labelFont(forLabels: labels)
        var drawn: [(label: String, value: String)] = rows.map { row in
            (label: row.label == cpuLabel ? labels[0] : labels[1], value: "\(row.value)%")
        }
        // Before the first reading: dashes, so the item is never an empty place in the menu bar.
        if drawn.isEmpty { drawn = labels.map { (label: $0, value: "–") } }
        for (row, baseline) in zip(drawn, DSMenuBar.baselines(rowCount: drawn.count)) {
            DSMenuBar.drawText(row.label, font: font, alpha: DSMenuBar.labelAlpha,
                               x: 0, baseline: baseline, anchor: .leading, in: context)
            DSMenuBar.drawText(row.value, font: DSMenuBar.valueFont(), alpha: 1,
                               x: width, baseline: baseline, anchor: .trailing, in: context)
        }
    }

    var image: NSImage {
        let content = self
        return DSMenuBar.image(size: size) { content.draw(in: $0) }
    }

    /// The image, or nil when neither reading exists (the caller then shows the icon only).
    var displayImage: NSImage? { rows.isEmpty ? nil : image }
}

// MARK: - Network two-line

/// A rate as the menu bar prints it: at most three characters of number and a unit letter.
struct DSMenuBarRate: Equatable, Sendable {
    let number: String
    let unit: String

    /// "184 K"
    var text: String { "\(number) \(unit)" }
}

/// Two rows, "↓ 2.4 M" over "↑ 184 K" (download first, as in the panel's rate read-out and
/// mirror chart): an arrow, the number right-aligned in a fixed field and a unit letter. The
/// quantised content is the two printed rates. A rate that was not read removes its row
/// (no arrow without a number); the row left is centred, and with neither there is no image.
struct DSMenuBarNetwork: Equatable, Sendable {
    /// One row that is drawn.
    struct Row: Equatable, Sendable {
        let isUpload: Bool
        let rate: DSMenuBarRate
    }

    /// nil when the rate was not read; its row is then left out.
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

    /// The rows that are drawn, top to bottom: download then upload, each only with its rate.
    var rows: [Row] {
        [(false, download), (true, upload)].compactMap { isUpload, rate in rate.map { Row(isUpload: isUpload, rate: $0) } }
    }

    func draw(in context: CGContext) {
        let numberRight = Self.arrow.width + Self.arrowGap + Self.numberFieldWidth()
        var drawn = rows
        // Before the first rates: dashes, so the item is never an empty place in the menu bar.
        if drawn.isEmpty {
            let none = DSMenuBarRate(number: "–", unit: "")
            drawn = [Row(isUpload: false, rate: none), Row(isUpload: true, rate: none)]
        }
        for (row, baseline) in zip(drawn, DSMenuBar.baselines(rowCount: drawn.count)) {
            Self.drawArrow(up: row.isUpload, centerY: baseline - 3.5, in: context)
            DSMenuBar.drawText(row.rate.number, font: DSMenuBar.valueFont(), alpha: 1,
                               x: numberRight, baseline: baseline, anchor: .trailing, in: context)
            DSMenuBar.drawText(row.rate.unit, font: DSMenuBar.valueFont(), alpha: 1,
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

    /// The image, or nil when neither rate was read (the caller then shows the icon only).
    var displayImage: NSImage? { rows.isEmpty ? nil : image }
}

// MARK: - Composition (developer mode)

/// Developer mode's menu bar: several styles side by side in one template image, each drawn as
/// it is on its own (its glyph, its graphic, its title) and `gap` apart. A slot is as wide as
/// its style is at its widest (a glyph's room, a graphic's fixed width, a title field for
/// " 100%"), so the image keeps one width whatever the readings.
enum DSMenuBarComposition {
    static let gap: CGFloat = 6
    /// The status item button's title font, and the baseline that centres its digits in the bar.
    static func titleFont() -> NSFont { .monospacedDigitSystemFont(ofSize: 12, weight: .regular) }
    static let titleBaseline: CGFloat = 15

    /// The room of a title: the widest one, " 100%", rounded up to whole points.
    static func titleWidth() -> CGFloat {
        DSMenuBar.textWidth(" 100%", font: titleFont()).rounded(.up)
    }

    /// One style: its glyph (right-aligned in its room), its graphic, its title.
    struct Slot {
        var glyph: NSImage?
        var glyphWidth: CGFloat
        var graphic: MenuBarGraphic?
        var title: String

        /// Whole points: every slot starts on a pixel of a 1x screen.
        var width: CGFloat { glyphWidth.rounded(.up) + (graphic?.width ?? 0) + (title.isEmpty ? 0 : titleWidth()) }
    }

    static func size(_ slots: [Slot]) -> CGSize {
        let content = slots.reduce(0) { $0 + $1.width }
        return CGSize(width: content + gap * CGFloat(max(0, slots.count - 1)), height: DSMenuBar.height)
    }

    /// Draws into a context whose origin is the image's top left; SF Symbols need an AppKit
    /// context, which is made around `context` for the time of the drawing.
    static func draw(_ slots: [Slot], in context: CGContext) {
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.current = previous }
        var x: CGFloat = 0
        for slot in slots {
            let room = slot.glyphWidth.rounded(.up)
            if let glyph = slot.glyph {
                let size = glyph.size
                let top = ((DSMenuBar.height - size.height) / 2).rounded()
                glyph.draw(in: CGRect(x: x + room - size.width, y: top, width: size.width, height: size.height),
                           from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            }
            x += room
            if let graphic = slot.graphic {
                context.saveGState()
                context.translateBy(x: x, y: 0)
                graphic.draw(in: context)
                context.restoreGState()
                x += graphic.width
            }
            if !slot.title.isEmpty {
                DSMenuBar.drawText(slot.title, font: titleFont(), alpha: 1, x: x, baseline: titleBaseline, anchor: .leading,
                                   in: context)
                x += titleWidth()
            }
            x += gap
        }
    }

    static func image(_ slots: [Slot]) -> NSImage {
        let image = NSImage(size: size(slots), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(slots, in: context)
            return true
        }
        image.isTemplate = true
        return image
    }
}
