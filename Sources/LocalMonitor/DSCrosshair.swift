import SwiftUI

/// The hover read-out of a time-series chart: a 1 pt crosshair that snaps to the nearest
/// sample, as an overlay of its own.
///
/// It is a separate view on top of the chart so that moving the pointer redraws only this
/// (an almost empty Canvas) and never the chart, whose inputs did not change. It holds no
/// state: the page stores the hovered plot position (`reading.slot` of the reading `onHover`
/// reports) and passes it back as `hoveredSlot`. The position is fixed to the pointer, so when
/// a sample arrives the crosshair stays under the pointer and marks the sample now there. The
/// header shows `reading` of the same overlay value, rebuilt on every render
/// (`DSChartHover.readoutItems`), so there is no floating tooltip and no stale value.
///
///     let hover = DSChartCrosshair.scope(samples: cpu, hoveredSlot: model.cpuHoverSlot,
///                                        onHover: { model.cpuHoverSlot = $0?.slot })
///     DSSectionHeader("CPU", meta: hover.reading.map { DSChartHover.readoutItems($0, interval: 2, unit: .percent) } ?? meta)
///     DSScopeTrace(samples: cpu, label: cpuLabel).overlay { hover }
///
/// `hovered:` (a sample index) is the earlier form: it marks that index of the current
/// window, which moves away from the pointer when samples arrive.
struct DSChartCrosshair: View {
    let layout: DSSeriesLayout
    /// The windows of every series of the chart, oldest first, all of the same length.
    let series: [[Double?]]
    /// y of every sample of every series, nil at a gap: where the marker dots go.
    let markers: [[CGFloat?]]
    let lineTop: CGFloat
    let lineBottom: CGFloat
    let size: CGSize
    /// The plot position to mark, as reported in `onHover`'s `reading.slot`; nil draws nothing.
    let hoveredSlot: Int?
    /// Called when the pointer moves to another plot position, and with nil when it leaves.
    let onHover: (DSChartReading?) -> Void

    /// The earlier form, with the index of a sample of the current window.
    init(layout: DSSeriesLayout, series: [[Double?]], markers: [[CGFloat?]], lineTop: CGFloat, lineBottom: CGFloat,
         size: CGSize, hovered: Int?, onHover: @escaping (DSChartReading?) -> Void) {
        let count = series.map { $0.count }.max() ?? 0
        self.init(layout: layout, series: series, markers: markers, lineTop: lineTop, lineBottom: lineBottom, size: size,
                  hoveredSlot: hovered.map { DSChartHover.slot(index: $0, count: count, layout: layout) },
                  onHover: onHover)
    }

    init(layout: DSSeriesLayout, series: [[Double?]], markers: [[CGFloat?]], lineTop: CGFloat, lineBottom: CGFloat,
         size: CGSize, hoveredSlot: Int?, onHover: @escaping (DSChartReading?) -> Void) {
        self.layout = layout
        self.series = series
        self.markers = markers
        self.lineTop = lineTop
        self.lineBottom = lineBottom
        self.size = size
        self.hoveredSlot = hoveredSlot
        self.onHover = onHover
    }

    /// What the pointer is over in the current window: rebuilt from `hoveredSlot` and the
    /// samples, so it follows every new sample. nil when nothing is hovered.
    var reading: DSChartReading? {
        hoveredSlot.flatMap { DSChartHover.reading(slot: $0, layout: layout, series: series) }
    }

    var body: some View {
        let count = series.map { $0.count }.max() ?? 0
        let current = reading
        DSCrosshairMark(layout: layout, count: count, index: current?.index, markers: markers,
                        lineTop: lineTop, lineBottom: lineBottom, size: size)
            .equatable()
            .contentShape(Rectangle())
            .onContinuousHover(coordinateSpace: CoordinateSpace.local) { phase in
                switch phase {
                case .active(let location):
                    let slot = DSChartHover.slot(x: location.x, layout: layout)
                    guard slot != hoveredSlot else { return }
                    let next = slot.flatMap { DSChartHover.reading(slot: $0, layout: layout, series: series) }
                    if next != nil || hoveredSlot != nil { onHover(next) }
                case .ended:
                    if hoveredSlot != nil { onHover(nil) }
                }
            }
            .transaction { $0.animation = nil }
            .accessibilityHidden(true)
    }

    /// The overlay for a `DSScopeTrace` with the same samples, scale, size and capacity.
    static func scope(samples: [Double?], scale: DSScopeScale = .percent, size: DSScopeSize = .system, capacity: Int = 60,
                      hovered: Int? = nil, hoveredSlot: Int? = nil,
                      onHover: @escaping (DSChartReading?) -> Void) -> DSChartCrosshair {
        let geometry = DSScopeGeometry.make(size, capacity: capacity)
        let window = DSSeries.window(samples, capacity: geometry.capacity)
        let ys = window.map { sample -> CGFloat? in
            guard let sample else { return nil }
            return geometry.y(sample, maximum: scale.maximum)
        }
        let slot = hoveredSlot ?? hovered.map { DSChartHover.slot(index: $0, count: window.count, layout: geometry.layout) }
        return DSChartCrosshair(layout: geometry.layout, series: [window], markers: [ys], lineTop: geometry.top,
                                lineBottom: geometry.baseline, size: geometry.size, hoveredSlot: slot, onHover: onHover)
    }

    /// The overlay for a `DSMirrorChart`; a reading has two values, download then upload.
    static func mirror(download: [Double?], upload: [Double?], capacity: Int = 60,
                       hovered: Int? = nil, hoveredSlot: Int? = nil,
                       onHover: @escaping (DSChartReading?) -> Void) -> DSChartCrosshair {
        typealias G = DSMirrorGeometry
        let layout = G.layout(capacity: capacity)
        let down = G.rates(download, capacity: layout.capacity)
        let up = G.rates(upload, capacity: layout.capacity)
        // Both windows are padded at the old end to one length so an index means the same moment in both.
        let count = max(down.count, up.count)
        let downAligned = [Double?](repeating: nil, count: count - down.count) + down
        let upAligned = [Double?](repeating: nil, count: count - up.count) + up
        var markers: [[CGFloat?]] = []
        if let ceiling = G.ceiling(down) {
            markers.append(downAligned.map { sample -> CGFloat? in
                guard let sample else { return nil }
                return G.yDownload(sample, ceiling: ceiling)
            })
        }
        if let ceiling = G.ceiling(up) {
            markers.append(upAligned.map { sample -> CGFloat? in
                guard let sample else { return nil }
                return G.yUpload(sample, ceiling: ceiling)
            })
        }
        let slot = hoveredSlot ?? hovered.map { DSChartHover.slot(index: $0, count: count, layout: layout) }
        return DSChartCrosshair(layout: layout, series: [downAligned, upAligned], markers: markers, lineTop: G.top,
                                lineBottom: G.bottom, size: G.size, hoveredSlot: slot, onHover: onHover)
    }

    /// The overlay for a `DSSignedHistory`.
    static func signed(samples: [Double?], capacity: Int = 60,
                       hovered: Int? = nil, hoveredSlot: Int? = nil,
                       onHover: @escaping (DSChartReading?) -> Void) -> DSChartCrosshair {
        typealias G = DSSignedGeometry
        let layout = G.layout(capacity: capacity)
        let window = DSSeries.window(samples, capacity: layout.capacity)
        var markers: [[CGFloat?]] = []
        if let ceiling = G.ceiling(window) {
            markers.append(window.map { sample -> CGFloat? in
                guard let sample else { return nil }
                return G.y(sample, ceiling: ceiling)
            })
        }
        let slot = hoveredSlot ?? hovered.map { DSChartHover.slot(index: $0, count: window.count, layout: layout) }
        return DSChartCrosshair(layout: layout, series: [window], markers: markers, lineTop: G.top,
                                lineBottom: G.bottom, size: G.size, hoveredSlot: slot, onHover: onHover)
    }
}

/// What the crosshair draws: the 1 pt line at one sample and a dot on every series that has a
/// value there. It is a value of its own so that it is compared before it is redrawn: the
/// overlay carries a closure and cannot be compared itself.
struct DSCrosshairMark: View, Equatable {
    let layout: DSSeriesLayout
    /// Length of the window the index refers to.
    let count: Int
    /// The sample to mark; nil draws nothing.
    let index: Int?
    let markers: [[CGFloat?]]
    let lineTop: CGFloat
    let lineBottom: CGFloat
    let size: CGSize
    @DSTheme() private var palette

    /// x of the line: the sample's position on whole pixels, kept inside the plot.
    static func lineX(index: Int, count: Int, layout: DSSeriesLayout) -> CGFloat {
        min(layout.width - 0.5, DSSeriesLayout.crisp(layout.x(index: index, count: count)))
    }

    var body: some View {
        let colors = palette
        Canvas { context, _ in
            guard let index else { return }
            let x = Self.lineX(index: index, count: count, layout: layout)
            context.dsLine(from: CGPoint(x: x, y: lineTop), to: CGPoint(x: x, y: lineBottom), color: colors.color(.ink3))
            for marker in markers where index < marker.count {
                guard let y = marker[index] else { continue }
                context.fill(Path(ellipseIn: CGRect(x: x - 2, y: y - 2, width: 4, height: 4)), with: .color(colors.color(.ink1)))
            }
        }
        .frame(width: size.width, height: size.height)
    }
}
