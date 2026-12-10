import SwiftUI

// Design-system foundations: the colour tokens, the fill grammar and the grid of the panel.
// Everything here is a plain value, so the rules can be checked without AppKit and a
// component never has to ask the system what colour it is.

/// An opaque sRGB colour kept as numbers, so contrast and tint rules are testable.
struct DSRGB: Equatable {
    let red: Double
    let green: Double
    let blue: Double

    init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// `0xRRGGBB`, the way the design specification writes its tokens.
    init(_ hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }

    var color: Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: 1) }

    /// "#RRGGBB"
    var hex: String {
        func byte(_ channel: Double) -> Int { Int((min(1, max(0, channel)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", byte(red), byte(green), byte(blue))
    }

    func color(opacity: Double) -> Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: opacity)
    }

    /// WCAG 2 relative luminance.
    var luminance: Double {
        func linear(_ channel: Double) -> Double {
            channel <= 0.03928 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 2 contrast ratio, 1...21.
    func contrast(against other: DSRGB) -> Double {
        let lighter = max(luminance, other.luminance)
        let darker = min(luminance, other.luminance)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// This colour painted at `opacity` over `background`: what a tint ends up as on screen.
    func mixed(over background: DSRGB, opacity: Double) -> DSRGB {
        let alpha = min(1, max(0, opacity))
        return DSRGB(red: red * alpha + background.red * (1 - alpha),
                     green: green * alpha + background.green * (1 - alpha),
                     blue: blue * alpha + background.blue * (1 - alpha))
    }
}

/// The names a component may ask a palette for. Text uses the three inks (and the two status
/// inks next to a word or number); the accent is for marks only and never for text.
enum DSInk: Equatable, CaseIterable {
    case ink1, ink2, ink3, rule, axis, track, accent, strong, warn, warnFill, crit, hover, surface
}

/// The token set of the specification, resolved for one appearance.
///
/// The popover keeps its native material, so `surface` is never painted as a background; it
/// exists for marks that must look cut out of the panel (the inverted keycap) and as the
/// reference the text contrast checks are computed against.
struct DSPalette: Equatable {
    let isDark: Bool
    /// Increase Contrast: rules are drawn in ink3 and the track takes the rule's colour, so
    /// separators and empty bar segments stay visible; nothing else changes.
    let increasedContrast: Bool

    let surface: DSRGB
    let ink1: DSRGB
    let ink2: DSRGB
    private(set) var ink3: DSRGB
    let rule: DSRGB
    /// Chart axes and node outlines: one step stronger than a rule.
    let axis: DSRGB
    let track: DSRGB
    let accent: DSRGB
    /// Neutral solid fill (wired memory, the lit step of a ladder in its normal state).
    let strong: DSRGB
    /// Warning as text; `warnFill` is the same state as a fill.
    let warn: DSRGB
    let warnFill: DSRGB
    let crit: DSRGB
    /// A hovered or expanded table row: ink1 at `hoverOpacity` over the material, so the wash
    /// shows on whatever the popover's vibrancy puts behind it. This is its colour over the
    /// measured material; the table paints the translucent ink itself.
    let hover: DSRGB

    init(isDark: Bool, increasedContrast: Bool = false) {
        self.isDark = isDark
        self.increasedContrast = increasedContrast
        let baseRule: DSRGB
        let baseTrack: DSRGB
        let baseAxis: DSRGB
        if isDark {
            surface = DSRGB(0x1B1C1E)
            ink1 = DSRGB(0xECEEEF)
            ink2 = DSRGB(0x9DA2A8)
            ink3 = DSRGB(0x7F848A)
            // The specification's dark rule, axis, track and hover (#303236, #3A3D42, #2C2E32,
            // #25272A) were set against its #1B1C1E stand-in for the popover. The real dark
            // popover material is lighter (#323232 in sRGB offscreen), and on it those values
            // all but vanished: a rule came out darker than the panel. These keep the spec's
            // intent, a visible 1 pt rule, a lighter track and an axis above both, measured in
            // sRGB against the material (see `DSPalette.darkMaterial` and the checks on it).
            baseRule = DSRGB(0x4F5257)
            baseAxis = DSRGB(0x5A5D63)
            baseTrack = DSRGB(0x46494D)
            accent = DSRGB(0x25CCA8)
            strong = DSRGB(0xE6E8EA)
            warn = DSRGB(0xFFB224)
            warnFill = DSRGB(0xFFB224)
            crit = DSRGB(0xFF6257)
        } else {
            surface = DSRGB(0xF4F4F2)
            ink1 = DSRGB(0x17191B)
            ink2 = DSRGB(0x575C61)
            ink3 = DSRGB(0x696E73)
            // Against the light material (#ECECEC in sRGB) the spec's #DADBD8 rule and #DDDEDB
            // track measured 1.19 and 1.16:1; one step darker keeps them visible on it.
            baseRule = DSRGB(0xD4D5D2)
            baseAxis = DSRGB(0xC9CAC7)
            baseTrack = DSRGB(0xD6D7D4)
            accent = DSRGB(0x007A67)
            strong = DSRGB(0x2A2D30)
            warn = DSRGB(0xA65700)
            warnFill = DSRGB(0xE08A00)
            crit = DSRGB(0xC92A21)
        }
        hover = ink1.mixed(over: isDark ? Self.darkMaterial : Self.lightMaterial, opacity: isDark ? 0.08 : 0.06)
        if increasedContrast {
            rule = ink3
            axis = ink3
            track = baseRule
        } else {
            rule = baseRule
            axis = baseAxis
            track = baseTrack
        }
    }

    static let light = DSPalette(isDark: false)
    static let dark = DSPalette(isDark: true)

    /// The dark popover material as the panel renders it offscreen, in sRGB (measured on a
    /// render converted to sRGB; the raw pixels of a Generic RGB bitmap read #262626): the
    /// background the dark rule, axis, track and hover tokens must stand off. `surface` stays
    /// the specification's #1B1C1E, the reference of the text contrast checks.
    static let darkMaterial = DSRGB(0x323232)
    /// The light popover material as the panel renders it offscreen, in sRGB (raw #E7E7E7).
    static let lightMaterial = DSRGB(0xECECEC)
    /// The material of this appearance (the gallery paints it behind its sheets).
    var material: DSRGB { isDark ? Self.darkMaterial : Self.lightMaterial }
    /// Opacity of ink1 in the hover wash (`hover`).
    var hoverOpacity: Double { isDark ? 0.08 : 0.06 }

    /// The palette of a hovered or expanded row: its ink3 runs (rank, chevron, counts, the
    /// bucket's bar) are drawn in ink2, which keeps 3:1 on the hover wash where ink3 would not.
    var raised: DSPalette {
        var copy = self
        copy.ink3 = ink2
        return copy
    }

    func rgb(_ ink: DSInk) -> DSRGB {
        switch ink {
        case .ink1: return ink1
        case .ink2: return ink2
        case .ink3: return ink3
        case .rule: return rule
        case .axis: return axis
        case .track: return track
        case .accent: return accent
        case .strong: return strong
        case .warn: return warn
        case .warnFill: return warnFill
        case .crit: return crit
        case .hover: return hover
        case .surface: return surface
        }
    }

    func color(_ ink: DSInk) -> Color { rgb(ink).color }
}

/// Reads the palette for the view's appearance: `@DSTheme() private var palette`.
///
/// Colours come from the environment instead of dynamic system colours, so a Canvas gets
/// concrete values and an offscreen render (the gallery) is exactly what the panel shows.
/// It compares equal to itself so a view holding it can still synthesise `Equatable`; an
/// appearance change reaches the view through the environment, not through `==`.
@propertyWrapper
struct DSTheme: DynamicProperty, Equatable {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dsContrastOverride) private var contrastOverride

    init() {}

    var wrappedValue: DSPalette {
        DSPalette(isDark: colorScheme == .dark, increasedContrast: (contrastOverride ?? contrast) == .increased)
    }

    static func == (lhs: DSTheme, rhs: DSTheme) -> Bool { true }
}

private struct DSContrastOverrideKey: EnvironmentKey {
    static let defaultValue: ColorSchemeContrast? = nil
}

extension EnvironmentValues {
    /// A contrast setting that wins over the system's Increase Contrast. `colorSchemeContrast`
    /// is read-only in the environment, so without this an offscreen render (the gallery)
    /// could never show the Increase Contrast palette. nil, the default, follows the system.
    var dsContrastOverride: ColorSchemeContrast? {
        get { self[DSContrastOverrideKey.self] }
        set { self[DSContrastOverrideKey.self] = newValue }
    }
}

/// A state that may colour a mark and the number beside it. Normal states stay neutral:
/// there is no "good" colour.
enum DSTone: Equatable {
    case normal, warning, critical

    /// Battery charge: 20 % or less warns, 10 % or less is critical.
    static func charge(percent: Double) -> DSTone {
        guard percent.isFinite else { return .normal }
        if percent <= 10 { return .critical }
        if percent <= 20 { return .warning }
        return .normal
    }

    /// Ink for the number or word next to the mark.
    var textInk: DSInk {
        switch self {
        case .normal: return .ink1
        case .warning: return .warn
        case .critical: return .crit
        }
    }

    /// Ink for a filled mark; `normal` is the ink the mark has in its normal state.
    func fillInk(normal: DSInk = .accent) -> DSInk {
        switch self {
        case .normal: return normal
        case .warning: return .warnFill
        case .critical: return .crit
        }
    }
}

/// The fill grammar, the panel's only "palette": two inks by two textures.
/// Accent means owned by apps, neutral means system; solid means resident, a 45° hatch means
/// compressed, reclaimable or unreadable. It reads without colour and in greyscale.
enum DSFill: Equatable {
    case solid(DSInk)
    /// Stripes `on` points wide every `on + off` points, over the track colour.
    /// `rising` stripes run from bottom-left to top-right ("/"), the others the opposite way.
    case hatch(DSInk, on: CGFloat, off: CGFloat, rising: Bool)
    /// Nothing drawn over the track (free memory).
    case track

    /// Resident memory of apps.
    static let app = DSFill.solid(.accent)
    /// Compressed memory of apps.
    static let compressed = DSFill.hatch(.accent, on: 2, off: 2, rising: true)
    /// Wired (kernel) memory.
    static let wired = DSFill.solid(.strong)
    /// File cache: reclaimable, so a light hatch.
    static let cached = DSFill.hatch(.ink3, on: 1.3, off: 2.7, rising: false)
    static let free = DSFill.track
    /// System memory that cannot be attributed.
    static let unreadable = DSFill.hatch(.strong, on: 2, off: 2, rising: false)
    /// The "other apps" bucket.
    static let other = DSFill.solid(.ink3)

    var isHatch: Bool {
        if case .hatch = self { return true }
        return false
    }

    /// The same fill with its stripes scaled, for marks much smaller than a bar.
    func scaled(_ factor: CGFloat) -> DSFill {
        if case .hatch(let ink, let on, let off, let rising) = self {
            return .hatch(ink, on: on * factor, off: off * factor, rising: rising)
        }
        return self
    }
}

/// Stripe geometry of a hatch, separate from drawing so it can be checked.
enum DSHatch {
    /// Centre lines of 45° stripes that cover `rect` when stroked `on` wide and clipped to it.
    ///
    /// The phase is anchored to x = 0 of the drawing, not to the rect, so the stripes of two
    /// neighbouring segments line up and a segment that grows does not make its hatch crawl.
    static func lines(in rect: CGRect, period: CGFloat, rising: Bool) -> [(from: CGPoint, to: CGPoint)] {
        guard rect.width > 0, rect.height > 0, period > 0,
              rect.width.isFinite, rect.height.isFinite, rect.minX.isFinite, rect.minY.isFinite else { return [] }
        // Stripes at 45° that are `period` apart perpendicular to themselves are √2 · period
        // apart along the x axis.
        let step = period * CGFloat(2).squareRoot()
        let height = rect.height
        // A line starts on the bottom edge and ends `height` to the right (rising) or to the
        // left (falling) on the top edge, so starts must reach `height` beyond the rect.
        let firstStart = rising ? rect.minX - height : rect.minX
        let lastStart = rising ? rect.maxX : rect.maxX + height
        var index = (firstStart / step).rounded(.down)
        var result: [(from: CGPoint, to: CGPoint)] = []
        // Each line overshoots both edges by one period: a stroke ends square to its own
        // direction, which would otherwise leave the corners of a stripe unpainted.
        let over = period
        while index * step <= lastStart, result.count < 4096 {
            let x = index * step
            let from = CGPoint(x: rising ? x - over : x + over, y: rect.maxY + over)
            let to = CGPoint(x: rising ? x + height + over : x - height - over, y: rect.minY - over)
            result.append((from: from, to: to))
            index += 1
        }
        return result
    }
}

/// Measures of the panel grid, in points.
enum DSGrid {
    /// Popover width; the height is 650.
    static let panelWidth: CGFloat = 420
    /// Side padding of every section.
    static let inset: CGFloat = 16
    /// Content column: `panelWidth - 2 * inset`.
    static let column: CGFloat = 388
    /// Twin cells: two of these with `gutter` between them.
    static let halfColumn: CGFloat = 188
    static let gutter: CGFloat = 12
    /// Tiles and tab cells: vertical rules sit on multiples of this (97 / 194 / 291).
    static let tilePitch: CGFloat = 97
    static let sectionTopPadding: CGFloat = 10
    static let sectionBottomPadding: CGFloat = 11
    /// Height of a section header row and the gap under it.
    static let headerHeight: CGFloat = 16
    static let headerGap: CGFloat = 6
    /// The device scale the snapping helpers assume; the panel only ever runs on 1x or 2x
    /// displays and half points are whole pixels on 2x.
    static let pixel: CGFloat = 0.5

    /// Rounds to the half-point grid so 1 pt gaps and segment edges stay crisp.
    static func snap(_ value: CGFloat) -> CGFloat {
        (value / pixel).rounded() * pixel
    }
}
