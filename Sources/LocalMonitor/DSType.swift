import AppKit
import SwiftUI

// Type styles of the design system. Numbers and units are always SF Mono (the monospaced
// system design), names and labels SF Pro; no font is bundled.

enum DSFontWeight: Hashable {
    case regular, medium, semibold

    var fontWeight: Font.Weight {
        switch self {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        }
    }

    var nsWeight: NSFont.Weight {
        switch self {
        case .regular: return .regular
        case .medium: return .medium
        case .semibold: return .semibold
        }
    }
}

/// One resolved text style: everything needed to build a `Text`, as plain values.
struct DSTextStyle: Equatable {
    var size: CGFloat
    var weight: DSFontWeight = .regular
    /// SF Mono instead of SF Pro.
    var mono = false
    /// Extra advance per character in points (the specification gives it in em).
    var tracking: CGFloat = 0
    var uppercase = false

    var font: Font {
        .system(size: size, weight: weight.fontWeight, design: mono ? .monospaced : .default)
    }
}

/// The roles text can have in the panel. A role resolves to a style for a language: the small
/// tracked capitals of the English labels are illegible for Chinese, so zh-Hans gets larger,
/// untracked, non-capitalised labels (specification §2 and §7).
enum DSTextRole: Equatable, CaseIterable {
    /// 28 pt readout of a section ("23 %").
    case hero
    /// 40 pt Mac charge readout.
    case heroPower
    /// 22 pt charge readout of a connected device.
    case heroDevice
    /// Unit after a hero readout.
    case heroUnit
    /// Value of a tile or a cell header.
    case value
    /// The larger instrument value (network rates).
    case valueLarge
    /// Unit after an instrument value.
    case unit
    /// A word used as a value ("Nominal", "Off").
    case word
    /// Memory column of the process table.
    case tableValue
    /// Process count and CPU columns.
    case tableNumber
    /// Rank column.
    case tableRank
    /// Section header meta, sub-lines, captions made of readings.
    case meta
    /// Meta value that is the one emphasised reading of its line.
    case metaStrong
    /// Axis ticks and bar keys; digits and short keys only.
    case tick
    /// App and accessory names.
    case name
    /// Names of child rows and of the items in a "Top" line.
    case nameSmall
    /// Name of a connected device.
    case deviceName
    /// Name inside a treemap cell.
    case cellName
    /// Rank key in a treemap cell too small for its name ("6", "+").
    case cellKey
    /// Notes and footnotes.
    case caption
    /// Section label ("CPU", "MEMORY").
    case sectionLabel
    /// Tile labels, table column labels, the "Top" key.
    case tileLabel
    /// Tab label; `tabLabelSelected` is its selected weight.
    case tabLabel
    case tabLabelSelected
    /// Label of a legend item.
    case legendLabel
    /// Value of a legend item.
    case legendValue
    /// Key inside a keycap.
    case keycap
    /// Label next to a keycap.
    case hint

    func style(for language: AppLanguage) -> DSTextStyle {
        let zh = language == .simplifiedChinese
        switch self {
        case .hero: return DSTextStyle(size: 28, weight: .medium, mono: true, tracking: -0.84)
        case .heroPower: return DSTextStyle(size: 40, weight: .regular, mono: true, tracking: -1.2)
        case .heroDevice: return DSTextStyle(size: 22, weight: .medium, mono: true, tracking: -0.66)
        case .heroUnit: return DSTextStyle(size: 13, mono: true)
        case .value: return DSTextStyle(size: 13, weight: .medium, mono: true)
        case .valueLarge: return DSTextStyle(size: 14, weight: .medium, mono: true, tracking: -0.14)
        case .unit: return DSTextStyle(size: 10, mono: true)
        case .word: return DSTextStyle(size: 12, weight: .medium)
        case .tableValue: return DSTextStyle(size: 11, mono: true)
        case .tableNumber: return DSTextStyle(size: 10.5, mono: true)
        case .tableRank: return DSTextStyle(size: 9.5, mono: true)
        case .meta: return DSTextStyle(size: zh ? 10.5 : 10, mono: true)
        case .metaStrong: return DSTextStyle(size: zh ? 10.5 : 10, weight: .medium, mono: true)
        case .tick: return DSTextStyle(size: zh ? 9 : 8, mono: true)
        case .name: return DSTextStyle(size: 12)
        case .nameSmall: return DSTextStyle(size: 11)
        case .deviceName: return DSTextStyle(size: 13, weight: .semibold)
        case .cellName: return DSTextStyle(size: 11, weight: .medium)
        case .cellKey: return DSTextStyle(size: 9, mono: true)
        case .caption: return DSTextStyle(size: zh ? 10.5 : 10)
        case .sectionLabel:
            return zh ? DSTextStyle(size: 11, weight: .medium, tracking: 0.22)
                      : DSTextStyle(size: 10, weight: .semibold, tracking: 0.8, uppercase: true)
        case .tileLabel:
            return zh ? DSTextStyle(size: 10.5)
                      : DSTextStyle(size: 9, weight: .semibold, tracking: 0.72, uppercase: true)
        case .tabLabel: return DSTextStyle(size: zh ? 12 : 11.5, weight: .medium)
        case .tabLabelSelected: return DSTextStyle(size: zh ? 12 : 11.5, weight: .semibold)
        case .legendLabel: return DSTextStyle(size: zh ? 10.5 : 10)
        case .legendValue: return DSTextStyle(size: 10, weight: .medium, mono: true)
        case .keycap: return DSTextStyle(size: 9.5, mono: true)
        case .hint: return DSTextStyle(size: 11)
        }
    }

    /// The style for the language the app runs in.
    var style: DSTextStyle { style(for: L10n.language) }
}

/// Builds styled `Text` values. A `Text` (not a view) is returned so the same call serves a
/// SwiftUI stack and a Canvas, and so runs of different styles can be concatenated with `+`
/// into one baseline-aligned line.
enum DSType {
    static func text(_ string: String, _ role: DSTextRole, _ color: Color) -> Text {
        let style = role.style
        return Text(verbatim: style.uppercase ? string.uppercased() : string)
            .font(style.font)
            .tracking(style.tracking)
            .foregroundColor(color)
    }

    static func text(_ string: String, _ role: DSTextRole, _ ink: DSInk, in palette: DSPalette) -> Text {
        text(string, role, palette.color(ink))
    }
}

extension Text {
    /// One line that never wraps or shrinks: fixed-width numeric fields rely on it.
    func dsSingleLine() -> some View {
        lineLimit(1).fixedSize(horizontal: true, vertical: false)
    }
}

/// Widths of SF Mono fields. Every character of SF Mono has the same advance, so a field that
/// must hold the widest value of a reading ("100%", "100.0%") is a number of characters wide;
/// the advance is measured once per weight from the system font, never hard-coded.
enum DSMono {
    /// Advance of one character per point of size, by weight.
    private static let advancePerPoint: [DSFontWeight: CGFloat] = {
        var result: [DSFontWeight: CGFloat] = [:]
        for weight in [DSFontWeight.regular, .medium, .semibold] {
            let font = NSFont.monospacedSystemFont(ofSize: 100, weight: weight.nsWeight)
            let width = ("0000000000" as NSString).size(withAttributes: [.font: font]).width / 10
            result[weight] = width > 0 ? width / 100 : 0.6
        }
        return result
    }()

    /// Width of `characters` characters, rounded up to the half-point grid.
    static func width(characters: Int, size: CGFloat, weight: DSFontWeight = .regular, tracking: CGFloat = 0) -> CGFloat {
        guard characters > 0, size.isFinite, size > 0, tracking.isFinite else { return 0 }
        let advance = (advancePerPoint[weight] ?? 0.6) * size + tracking
        return (CGFloat(min(characters, 1000)) * max(0, advance) * 2).rounded(.up) / 2
    }

    /// Width of `characters` characters in a role's style (which must be a mono role).
    static func width(characters: Int, role: DSTextRole) -> CGFloat {
        let style = role.style
        return width(characters: characters, size: style.size, weight: style.weight, tracking: style.tracking)
    }

    /// Width of a string set in SF Mono: its character count times the advance.
    static func width(of text: String, size: CGFloat, weight: DSFontWeight = .regular) -> CGFloat {
        width(characters: text.count, size: size, weight: weight)
    }

    /// Unrounded width of a string set in SF Mono, as the text system measures it. For rules
    /// that used to measure a resolved Text and must land on the same fraction of a point.
    static func exactWidth(of text: String, size: CGFloat, weight: DSFontWeight = .regular) -> CGFloat {
        guard size.isFinite, size > 0 else { return 0 }
        return CGFloat(min(text.count, 1000)) * (advancePerPoint[weight] ?? 0.6) * size
    }
}

extension DSTextStyle {
    /// Advance width of a single line of `text` in this style (SF Pro or SF Mono at its size,
    /// weight and tracking, in capitals where the style says so). For layout rules that must
    /// know a label's width outside a Canvas, e.g. a header label and its sort chevron.
    func width(of text: String) -> CGFloat {
        let font = mono ? NSFont.monospacedSystemFont(ofSize: size, weight: weight.nsWeight)
                        : NSFont.systemFont(ofSize: size, weight: weight.nsWeight)
        let shown = uppercase ? text.uppercased() : text
        let attributed = NSAttributedString(string: shown, attributes: [.font: font, .kern: tracking])
        return ceil(attributed.size().width)
    }
}
