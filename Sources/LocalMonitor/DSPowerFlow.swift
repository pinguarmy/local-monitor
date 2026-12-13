import SwiftUI

// The power-flow schematic of the Power tab: where the watts come from and where they go.
// Which nodes exist and which form the schematic takes is a pure rule (`DSPowerFlowForm`);
// the view only draws the form it is given.

/// One box of the schematic: a source or a consumer of power with its reading.
struct DSPowerNode: Equatable {
    enum Kind: Equatable {
        case adapter, system, battery
    }

    let kind: Kind
    /// Adapter: its rating. System: what it draws. Battery: signed, positive while charging.
    let watts: Double
    /// Adapter only: what it delivers, shown against its rating.
    var inputWatts: Double? = nil

    var label: String {
        switch kind {
        case .adapter: return DSStrings.nodeAdapter
        case .system: return DSStrings.nodeSystem
        case .battery: return DSStrings.nodeBattery
        }
    }

    /// The value as runs of number and unit: "67" + " W max" (or what it delivers, "32.8" +
    /// " of 67 W"), "14.2" + " W", "+18.6" + " W".
    var parts: [DSReadingPart] {
        switch kind {
        case .adapter:
            // A three-digit rating or input drops the input's decimal: the line keeps the box's inset.
            if let input = inputWatts, input.isFinite, let rating = DSFormat.wholeWatts(watts) {
                let delivered = String(format: watts >= 100 || input >= 99.95 ? "%.0f" : "%.1f", input)
                return [DSReadingPart(text: delivered), DSReadingPart(text: DSStrings.adapterInputOf(rating), isUnit: true)]
            }
            var result: [DSReadingPart] = []
            if !DSStrings.adapterMaxPrefix.isEmpty { result.append(DSReadingPart(text: DSStrings.adapterMaxPrefix, isUnit: true)) }
            result.append(DSReadingPart(text: DSFormat.wholeWatts(watts) ?? ""))
            result.append(DSReadingPart(text: DSStrings.adapterMaxSuffix, isUnit: true))
            return result
        case .system:
            return [DSReadingPart(text: DSFormat.watts(watts) ?? ""), DSReadingPart(text: " W", isUnit: true)]
        case .battery:
            return [DSReadingPart(text: DSFormat.signedWatts(watts) ?? ""), DSReadingPart(text: " W", isUnit: true)]
        }
    }

    /// The value in the source box: a battery that supplies the Mac without its sign, which
    /// the arrow out of the box already gives.
    var sourceParts: [DSReadingPart] {
        guard kind == .battery else { return parts }
        return [DSReadingPart(text: DSFormat.watts(watts) ?? ""), DSReadingPart(text: " W", isUnit: true)]
    }
}

/// What the battery branch of the schematic shows.
enum DSPowerBranch: Equatable {
    case charging, discharging, idle

    /// Less than 0.05 W either way prints as "0.0 W" and is drawn as no flow.
    static func of(batteryWatts: Double) -> DSPowerBranch {
        if batteryWatts >= 0.05 { return .charging }
        if batteryWatts <= -0.05 { return .discharging }
        return .idle
    }
}

/// The form of the schematic for the readings that exist.
enum DSPowerFlowForm: Equatable {
    /// No reading: the section is absent.
    case none
    /// On external power: adapter → system and / or battery.
    case adapter(adapter: DSPowerNode, system: DSPowerNode?, battery: DSPowerNode?)
    /// On battery: battery → system.
    case battery(battery: DSPowerNode, system: DSPowerNode)
    /// Readings that do not make a flow (one node, or consumers without their source): plain tiles.
    case tiles([DSPowerNode])

    /// A node without a reading does not exist: nothing is drawn for it and nothing points
    /// at it. A flow needs its source and at least one consumer; anything less is shown as
    /// tiles, a single remaining node as one tile.
    /// - `adapterMaxWatts`: the adapter's rating; ignored on battery.
    /// - `adapterInputWatts`: what the adapter delivers, shown against its rating.
    /// - `systemWatts`: whole-system draw, not negative.
    /// - `batteryWatts`: signed, positive while charging.
    static func make(adapterMaxWatts: Double?, adapterInputWatts: Double? = nil, systemWatts: Double?, batteryWatts: Double?,
                     onBattery: Bool) -> DSPowerFlowForm {
        var adapter: DSPowerNode? = nil
        if !onBattery, let watts = adapterMaxWatts, watts.isFinite, watts > 0 {
            let input = adapterInputWatts.flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            adapter = DSPowerNode(kind: .adapter, watts: watts, inputWatts: input)
        }
        var system: DSPowerNode? = nil
        if let watts = systemWatts, watts.isFinite, watts >= 0 {
            system = DSPowerNode(kind: .system, watts: watts)
        }
        var battery: DSPowerNode? = nil
        if let watts = batteryWatts, watts.isFinite {
            battery = DSPowerNode(kind: .battery, watts: watts)
        }
        if onBattery {
            if let battery, let system { return .battery(battery: battery, system: system) }
        } else if let adapter, system != nil || battery != nil {
            return .adapter(adapter: adapter, system: system, battery: battery)
        }
        let rest = [adapter, system, battery].compactMap { $0 }
        return rest.isEmpty ? .none : .tiles(rest)
    }

    /// "Adapter rated 67 watts. System draws 14.2 watts. Battery charges at 18.6 watts."
    var spoken: String {
        var sentences: [String] = []
        func add(_ node: DSPowerNode?) {
            guard let node else { return }
            switch node.kind {
            case .adapter:
                let rating = DSFormat.wholeWatts(node.watts) ?? ""
                if let input = node.inputWatts.flatMap(DSFormat.watts) {
                    sentences.append(DSStrings.spokenAdapterInput(input, rating: rating))
                } else {
                    sentences.append(DSStrings.spokenAdapter(rating))
                }
            case .system:
                sentences.append(DSStrings.spokenSystem(DSFormat.watts(node.watts) ?? ""))
            case .battery:
                let watts = DSFormat.watts(node.watts) ?? ""
                switch DSPowerBranch.of(batteryWatts: node.watts) {
                case .charging: sentences.append(DSStrings.spokenBatteryCharging(watts))
                case .discharging: sentences.append(DSStrings.spokenBatterySupplies(watts))
                case .idle: sentences.append(DSStrings.spokenBatteryIdle)
                }
            }
        }
        switch self {
        case .none:
            return ""
        case .adapter(let adapter, let system, let battery):
            add(adapter)
            add(system)
            add(battery)
        case .battery(let battery, let system):
            sentences.append(DSStrings.spokenOnBattery)
            add(battery)
            add(system)
        case .tiles(let nodes):
            nodes.forEach { add($0) }
        }
        return sentences.map { $0 + DSStrings.sentenceEnd }.joined(separator: DSStrings.sentenceGap)
    }
}

/// Where the boxes and wires of the schematic are.
enum DSPowerFlowGeometry {
    static let size = CGSize(width: 388, height: 58)
    /// The source box on the left (adapter, or the battery when it is the source).
    static let source = CGRect(x: 0, y: 9, width: 104, height: 40)
    /// Where the wire from the source splits.
    static let junctionX: CGFloat = 136
    /// The two consumer boxes, stacked 5 pt apart.
    static let upper = CGRect(x: 174, y: 0, width: 214, height: 26)
    static let lower = CGRect(x: 174, y: 31, width: 214, height: 26)
    /// A single consumer sits on the source's centre line, as tall as the source: with nothing
    /// stacked beside it, a short box next to a tall one read as a misalignment.
    static let single = CGRect(x: 174, y: 9, width: 214, height: 40)
    static let arrow = CGSize(width: 6, height: 7)
    static let inset: CGFloat = 10
    /// Stroke width of the wires.
    static let wireWidth: CGFloat = 1.25

    /// Tip of an arrow that points back at the wire or node edge at `from` (a discharging
    /// battery): on the outer edge of that wire, so the arrowhead closes the corner instead of
    /// stopping short of it.
    static func reversedTipX(from: CGFloat) -> CGFloat {
        from + wireWidth / 2
    }
}

/// Adapter → junction → system and battery, with the reading in every box; on battery a single
/// arrow from the battery to the system. 388 × 58 pt. A box without a reading is not drawn;
/// readings that do not make a flow collapse to plain tiles, and with no reading at all
/// nothing is drawn. Watts; the battery is signed, positive while charging, except in the
/// source box, where the arrow says which way it flows.
struct DSPowerFlow: View, Equatable {
    /// The adapter's rating ("67 W max"). Ignored while `onBattery`.
    let adapterMaxWatts: Double?
    /// What the adapter delivers ("32.8 of 67 W"); nil shows the rating alone.
    var adapterInputWatts: Double? = nil
    let systemWatts: Double?
    let batteryWatts: Double?
    let onBattery: Bool
    /// The diagram's width: the consumer boxes take what the source and wires leave.
    var width: CGFloat = DSPowerFlowGeometry.size.width
    @DSTheme() private var palette

    var body: some View {
        let form = DSPowerFlowForm.make(adapterMaxWatts: adapterMaxWatts, adapterInputWatts: adapterInputWatts,
                                        systemWatts: systemWatts, batteryWatts: batteryWatts, onBattery: onBattery)
        switch form {
        case .none:
            EmptyView()
        case .tiles(let nodes):
            DSTileRow(tiles: nodes.map { DSTile(label: $0.label, value: .reading($0.parts)) })
        case .adapter, .battery:
            let colors = palette
            let extra = width - DSPowerFlowGeometry.size.width
            Canvas { context, _ in
                Self.draw(&context, form: form, extra: extra, colors: colors)
            }
            .frame(width: width, height: DSPowerFlowGeometry.size.height)
            .dsInstrument(label: DSStrings.powerFlow, value: form.spoken)
        }
    }

    private static func valueText(_ parts: [DSReadingPart], colors: DSPalette) -> Text {
        var text = Text(verbatim: "")
        for part in parts {
            text = text + (part.isUnit ? DSType.text(part.text, .unit, colors.color(.ink2))
                                       : DSType.text(part.text, .value, colors.color(.ink1)))
        }
        return text
    }

    /// A box with its label over its value (the source).
    private static func drawStacked(_ context: inout GraphicsContext, node: DSPowerNode, rect: CGRect, colors: DSPalette) {
        context.stroke(Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 3),
                       with: .color(colors.color(.axis)), lineWidth: 1)
        let x = rect.minX + DSPowerFlowGeometry.inset
        context.dsDraw(DSType.text(node.label, .tileLabel, colors.color(.ink3)), x: x, baseline: rect.minY + 15.5)
        context.dsDraw(valueText(node.sourceParts, colors: colors), x: x, baseline: rect.minY + 31.5)
    }

    /// A box with its label on the left and its value on the right (a consumer).
    private static func drawInline(_ context: inout GraphicsContext, node: DSPowerNode, rect: CGRect, colors: DSPalette) {
        context.stroke(Path(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 3),
                       with: .color(colors.color(.axis)), lineWidth: 1)
        context.dsDraw(DSType.text(node.label, .tileLabel, colors.color(.ink3)),
                       x: rect.minX + DSPowerFlowGeometry.inset, baseline: rect.midY + 3.5)
        context.dsDraw(valueText(node.parts, colors: colors),
                       x: rect.maxX - DSPowerFlowGeometry.inset, baseline: rect.midY + 4.5, anchor: .trailing)
    }

    /// An arrowhead with its tip at `tip`, pointing right or left.
    private static func arrowhead(tip: CGPoint, pointsRight: Bool) -> Path {
        let size = DSPowerFlowGeometry.arrow
        let back = pointsRight ? tip.x - size.width : tip.x + size.width
        var path = Path()
        path.move(to: tip)
        path.addLine(to: CGPoint(x: back, y: tip.y - size.height / 2))
        path.addLine(to: CGPoint(x: back, y: tip.y + size.height / 2))
        path.closeSubpath()
        return path
    }

    private static func draw(_ context: inout GraphicsContext, form: DSPowerFlowForm, extra: CGFloat, colors: DSPalette) {
        typealias G = DSPowerFlowGeometry
        let wire = StrokeStyle(lineWidth: G.wireWidth, lineCap: .butt, lineJoin: .miter)
        let sourceY = G.source.midY
        // The consumer boxes grow or shrink with the width; the source and wires stay.
        let single = CGRect(x: G.single.minX, y: G.single.minY, width: G.single.width + extra, height: G.single.height)
        let upper = CGRect(x: G.upper.minX, y: G.upper.minY, width: G.upper.width + extra, height: G.upper.height)
        let lower = CGRect(x: G.lower.minX, y: G.lower.minY, width: G.lower.width + extra, height: G.lower.height)
        switch form {
        case .none, .tiles:
            return
        case .battery(let battery, let system):
            // Discharging is not the accent's business: the one arrow is neutral.
            let color = colors.color(.ink2)
            drawStacked(&context, node: battery, rect: G.source, colors: colors)
            drawInline(&context, node: system, rect: single, colors: colors)
            let tip = CGPoint(x: single.minX - 1, y: sourceY)
            var line = Path()
            line.move(to: CGPoint(x: G.source.maxX, y: sourceY))
            line.addLine(to: CGPoint(x: tip.x - G.arrow.width + 1, y: sourceY))
            context.stroke(line, with: .color(color), style: wire)
            context.fill(arrowhead(tip: tip, pointsRight: true), with: .color(color))
        case .adapter(let adapter, let system, let battery):
            let accent = colors.color(.accent)
            drawStacked(&context, node: adapter, rect: G.source, colors: colors)
            guard let system, let battery else {
                // One consumer: a straight wire, no junction.
                guard let node = system ?? battery else { return }
                drawInline(&context, node: node, rect: single, colors: colors)
                let tip = CGPoint(x: single.minX - 1, y: sourceY)
                let branch: DSPowerBranch = node.kind == .battery ? .of(batteryWatts: node.watts) : .charging
                drawBranch(&context, from: G.source.maxX, tip: tip, branch: branch, colors: colors, style: wire)
                return
            }
            drawInline(&context, node: system, rect: upper, colors: colors)
            drawInline(&context, node: battery, rect: lower, colors: colors)
            var trunk = Path()
            trunk.move(to: CGPoint(x: G.source.maxX, y: sourceY))
            trunk.addLine(to: CGPoint(x: G.junctionX, y: sourceY))
            trunk.move(to: CGPoint(x: G.junctionX, y: sourceY))
            trunk.addLine(to: CGPoint(x: G.junctionX, y: upper.midY))
            context.stroke(trunk, with: .color(accent), style: StrokeStyle(lineWidth: G.wireWidth, lineCap: .square, lineJoin: .miter))
            drawBranch(&context, from: G.junctionX, tip: CGPoint(x: upper.minX - 1, y: upper.midY),
                       branch: .charging, colors: colors, style: wire)
            let state = DSPowerBranch.of(batteryWatts: battery.watts)
            // The drop to the battery branch takes the branch's colour: it carries that flow.
            let dropColor: Color = state == .charging ? accent : colors.color(state == .discharging ? .ink2 : .ink3)
            var drop = Path()
            drop.move(to: CGPoint(x: G.junctionX, y: sourceY))
            drop.addLine(to: CGPoint(x: G.junctionX, y: lower.midY))
            context.stroke(drop, with: .color(dropColor),
                           style: StrokeStyle(lineWidth: G.wireWidth, lineCap: .square, lineJoin: .miter, dash: state == .idle ? [1, 3] : []))
            drawBranch(&context, from: G.junctionX, tip: CGPoint(x: lower.minX - 1, y: lower.midY),
                       branch: state, colors: colors, style: wire)
            context.fill(Path(ellipseIn: CGRect(x: G.junctionX - 2, y: sourceY - 2, width: 4, height: 4)), with: .color(accent))
        }
    }

    /// A horizontal wire from `from` to a consumer whose arrow tip is at `tip`.
    /// Charging: accent, arrow into the consumer. Discharging: ink2, arrow leaving it.
    /// Idle: a dotted ink3 line without an arrow, because nothing flows.
    private static func drawBranch(_ context: inout GraphicsContext, from: CGFloat, tip: CGPoint, branch: DSPowerBranch,
                                   colors: DSPalette, style: StrokeStyle) {
        let arrow = DSPowerFlowGeometry.arrow
        var line = Path()
        switch branch {
        case .charging:
            line.move(to: CGPoint(x: from, y: tip.y))
            line.addLine(to: CGPoint(x: tip.x - arrow.width + 1, y: tip.y))
            context.stroke(line, with: .color(colors.color(.accent)), style: style)
            context.fill(arrowhead(tip: tip, pointsRight: true), with: .color(colors.color(.accent)))
        case .discharging:
            let leftTip = CGPoint(x: DSPowerFlowGeometry.reversedTipX(from: from), y: tip.y)
            line.move(to: CGPoint(x: leftTip.x + arrow.width - 1, y: tip.y))
            line.addLine(to: CGPoint(x: tip.x + 1, y: tip.y))
            context.stroke(line, with: .color(colors.color(.ink2)), style: style)
            context.fill(arrowhead(tip: leftTip, pointsRight: false), with: .color(colors.color(.ink2)))
        case .idle:
            line.move(to: CGPoint(x: from, y: tip.y))
            line.addLine(to: CGPoint(x: tip.x + 1, y: tip.y))
            context.stroke(line, with: .color(colors.color(.ink3)), style: StrokeStyle(lineWidth: 1, dash: [1, 3]))
        }
    }
}
