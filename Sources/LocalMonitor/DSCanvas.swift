import SwiftUI

// Drawing helpers shared by the Canvas instruments: the fill grammar, segmented bars and
// text placed on a baseline. The geometry they draw is computed by the pure types above them.

/// Equal cells with exact gaps across a fixed width (core strips, disk, charge, mini gauges).
///
/// Cell edges are snapped to the half-point grid: gaps keep their exact width and stay crisp,
/// and a cell may be half a point wider than its neighbour, which is invisible at these sizes
/// while a soft edge on every cell is not.
struct DSSegments: Equatable {
    let count: Int
    let gap: CGFloat
    let width: CGFloat

    init(count: Int, gap: CGFloat, width: CGFloat) {
        self.count = max(0, count)
        self.gap = max(0, gap)
        self.width = max(0, width)
    }

    /// Distance from one cell's leading edge to the next one's.
    var pitch: CGFloat {
        count > 0 ? (width + gap) / CGFloat(count) : 0
    }

    private func edge(_ index: Int) -> CGFloat {
        DSGrid.snap(CGFloat(index) * pitch)
    }

    /// Leading edge and width of cell `index`; the last cell ends exactly at `width`.
    func cell(_ index: Int) -> (x: CGFloat, width: CGFloat) {
        guard index >= 0, index < count else { return (0, 0) }
        let start = edge(index)
        let end = index == count - 1 ? width : edge(index + 1) - gap
        return (start, max(0, end - start))
    }

    /// How many whole 3 pt cells with 1 pt gaps fit `width`: the disk bar keeps its cell size
    /// when it takes the full column instead of half of it.
    static func fineCount(width: CGFloat, cell: CGFloat = 3, gap: CGFloat = 1) -> Int {
        guard width.isFinite, width >= cell, cell.isFinite, gap.isFinite, cell + gap > 0 else { return 0 }
        // Bounded before the conversion: `Int(_:)` traps on a value beyond its range.
        let count = ((width + gap) / (cell + gap)).rounded(.down)
        return count < 100_000 ? Int(count) : 100_000
    }
}

/// Which cells of a segmented bar are lit for a value.
struct DSLitSegments: Equatable {
    /// Cells drawn at full width.
    let full: Int
    /// Width fraction of the cell after the full ones; 0 when that cell is not drawn.
    let partial: Double

    /// The last lit cell is drawn in part when the value covers more than 12 % of it and less
    /// than 88 %, and in full from 88 %: below that a sliver would be noise, above it the missing sliver would
    /// read as a rendering fault. A missing or non-finite value lights nothing.
    static func lit(fraction: Double?, count: Int) -> DSLitSegments {
        guard let fraction, fraction.isFinite, count > 0 else { return DSLitSegments(full: 0, partial: 0) }
        let cells = min(1, max(0, fraction)) * Double(count)
        var full = Int(cells.rounded(.down))
        var partial = cells - Double(full)
        // The thresholds allow for binary rounding: 0.1552 × 25 is 3.8799999…, which is 88 %.
        if partial >= 0.88 - 1e-9 {
            full += 1
            partial = 0
        } else if partial <= 0.12 + 1e-9 {
            partial = 0
        }
        if full >= count { return DSLitSegments(full: count, partial: 0) }
        return DSLitSegments(full: full, partial: partial)
    }
}

enum DSTextAnchor: Equatable {
    case leading, center, trailing
}

extension Path {
    /// A rounded rectangle whose radius never exceeds half of the shorter side.
    static func dsRounded(_ rect: CGRect, radius: CGFloat) -> Path {
        let limit = max(0, min(radius, min(rect.width, rect.height) / 2))
        return Path(roundedRect: rect, cornerRadius: limit)
    }
}

extension GraphicsContext {
    /// Paints `path` with a fill of the grammar. `bounds` is the rectangle the hatch covers.
    func dsPaint(_ path: Path, bounds: CGRect, style: DSFill, palette: DSPalette, opacity: Double = 1) {
        switch style {
        case .track:
            return
        case .solid(let ink):
            fill(path, with: .color(palette.rgb(ink).color(opacity: opacity)))
        case .hatch(let ink, let on, let off, let rising):
            // A hatch is stripes over the track colour, so it reads as "less solid" on any
            // background and its gaps match an empty bar.
            fill(path, with: .color(palette.track.color(opacity: opacity)))
            var stripes = Path()
            for line in DSHatch.lines(in: bounds, period: on + off, rising: rising) {
                stripes.move(to: line.from)
                stripes.addLine(to: line.to)
            }
            var layer = self
            layer.clip(to: path)
            layer.stroke(stripes, with: .color(palette.rgb(ink).color(opacity: opacity)), lineWidth: on)
        }
    }

    /// A segmented bar: every cell as track, the lit ones in `ink` (two fills in total).
    func dsSegmentedBar(origin: CGPoint, segments: DSSegments, height: CGFloat, radius: CGFloat,
                        fraction: Double?, ink: DSInk, palette: DSPalette) {
        guard segments.count > 0, height > 0 else { return }
        let lit = DSLitSegments.lit(fraction: fraction, count: segments.count)
        var track = Path()
        var fillPath = Path()
        for index in 0..<segments.count {
            let cell = segments.cell(index)
            let rect = CGRect(x: origin.x + cell.x, y: origin.y, width: cell.width, height: height)
            track.addPath(.dsRounded(rect, radius: radius))
            if index < lit.full {
                fillPath.addPath(.dsRounded(rect, radius: radius))
            } else if index == lit.full, lit.partial > 0 {
                let width = max(DSGrid.pixel, DSGrid.snap(cell.width * CGFloat(lit.partial)))
                fillPath.addPath(.dsRounded(CGRect(x: rect.minX, y: rect.minY, width: width, height: height),
                                            radius: radius))
            }
        }
        fill(track, with: .color(palette.track.color))
        fill(fillPath, with: .color(palette.color(ink)))
    }

    /// A legend swatch. A hatch is drawn finer than in a bar so a 7 pt square still shows
    /// several stripes; the bare track gets a hairline outline, or it would be invisible.
    func dsSwatch(_ rect: CGRect, style: DSFill, palette: DSPalette, radius: CGFloat = 1) {
        let path = Path.dsRounded(rect, radius: radius)
        if style == .track {
            fill(path, with: .color(palette.track.color))
            stroke(.dsRounded(rect.insetBy(dx: 0.25, dy: 0.25), radius: radius),
                   with: .color(palette.ink3.color), lineWidth: 0.5)
        } else {
            dsPaint(path, bounds: rect, style: style, palette: palette)
        }
    }

    /// Size of a single-line text.
    func dsMeasure(_ text: Text) -> CGSize {
        resolve(text).measure(in: CGSize(width: 10_000, height: 10_000))
    }

    /// Size of a text that is already resolved (measure, then draw it with the same value).
    func dsMeasure(_ resolved: GraphicsContext.ResolvedText) -> CGSize {
        resolved.measure(in: CGSize(width: 10_000, height: 10_000))
    }

    /// Draws a single-line text with its baseline at `baseline`, so runs of different sizes
    /// and designs line up the way they do in a text line. Returns the width drawn.
    @discardableResult
    func dsDraw(_ text: Text, x: CGFloat, baseline: CGFloat, anchor: DSTextAnchor = .leading) -> CGFloat {
        dsDraw(resolve(text), x: x, baseline: baseline, anchor: anchor)
    }

    /// The same for a text resolved once by the caller: a text that is measured before it is
    /// drawn is resolved (shaped) once instead of twice.
    @discardableResult
    func dsDraw(_ resolved: GraphicsContext.ResolvedText, x: CGFloat, baseline: CGFloat,
                anchor: DSTextAnchor = .leading) -> CGFloat {
        let size = resolved.measure(in: CGSize(width: 10_000, height: 10_000))
        let ascent = resolved.firstBaseline(in: size)
        let originX: CGFloat
        switch anchor {
        case .leading: originX = x
        case .center: originX = x - size.width / 2
        case .trailing: originX = x - size.width
        }
        draw(resolved, at: CGPoint(x: originX, y: baseline - ascent), anchor: .topLeading)
        return size.width
    }
}

/// A chevron drawn as a stroke, so it is identical in a view and in a Canvas and needs no
/// symbol lookup: 6 × 9 pt pointing right, 9 × 6 pt pointing down or up.
struct DSChevron: Shape {
    enum Direction: Equatable {
        case right, down, up
    }

    let direction: Direction

    func path(in rect: CGRect) -> Path {
        let box = rect.insetBy(dx: 1, dy: 1)
        var path = Path()
        switch direction {
        case .right:
            path.move(to: CGPoint(x: box.minX, y: box.minY))
            path.addLine(to: CGPoint(x: box.minX + box.height / 2, y: box.midY))
            path.addLine(to: CGPoint(x: box.minX, y: box.maxY))
        case .down:
            path.move(to: CGPoint(x: box.minX, y: box.minY))
            path.addLine(to: CGPoint(x: box.midX, y: box.minY + box.width / 2))
            path.addLine(to: CGPoint(x: box.maxX, y: box.minY))
        case .up:
            path.move(to: CGPoint(x: box.minX, y: box.maxY))
            path.addLine(to: CGPoint(x: box.midX, y: box.maxY - box.width / 2))
            path.addLine(to: CGPoint(x: box.maxX, y: box.maxY))
        }
        return path
    }
}

/// The chevron as a view at its specified size.
struct DSChevronMark: View, Equatable {
    let direction: DSChevron.Direction
    var ink: DSInk = .ink3
    @DSTheme() private var palette

    var body: some View {
        DSChevron(direction: direction)
            .stroke(palette.color(ink), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            .frame(width: direction == .right ? 6 : 9, height: direction == .right ? 9 : 6)
            .accessibilityHidden(true)
    }
}

/// A sample of a fill of the grammar: a legend swatch (7 × 7 by default) or a longer strip.
struct DSFillSwatch: View, Equatable {
    let fill: DSFill
    var width: CGFloat = 7
    var height: CGFloat = 7
    @DSTheme() private var palette

    var body: some View {
        let colors = palette
        let style = width <= 12 ? fill.scaled(0.7) : fill
        Canvas { context, size in
            context.dsSwatch(CGRect(origin: .zero, size: size), style: style, palette: colors)
        }
        .frame(width: width, height: height)
        .transaction { $0.animation = nil }
        .accessibilityHidden(true)
    }
}
