import Foundation
import CoreGraphics

private func near(_ a: Double, _ b: Double, _ tolerance: Double = 0.0001) -> Bool {
    abs(a - b) <= tolerance
}

private func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.0001) -> Bool {
    abs(a - b) <= tolerance
}

/// Tokens, fill grammar, grid, type roles and number formats.
@MainActor
func runDSFoundationChecks(_ check: (Bool, String) -> Void) {
    // Colour tokens are the specification's hex values.
    check(DSRGB(0x007A67).hex == "#007A67", "ds hex round trip")
    check(DSPalette.light.accent == DSRGB(0x007A67) && DSPalette.dark.accent == DSRGB(0x25CCA8), "ds accent tokens")
    check(DSPalette.light.ink1 == DSRGB(0x17191B) && DSPalette.dark.ink1 == DSRGB(0xECEEEF), "ds ink1 tokens")
    check(DSPalette.light.track == DSRGB(0xD6D7D4) && DSPalette.dark.track == DSRGB(0x46494D), "ds track tokens")
    check(DSPalette.light.warnFill == DSRGB(0xE08A00) && DSPalette.light.warn == DSRGB(0xA65700), "ds warn text and fill differ in light")
    check(near(DSRGB(0xFFFFFF).contrast(against: DSRGB(0x000000)), 21, 0.01), "ds contrast of black on white is 21")
    check(near(DSRGB(0x808080).contrast(against: DSRGB(0x808080)), 1), "ds contrast of a colour with itself is 1")

    // Every ink used for text keeps AA contrast on the surface in both appearances; the accent
    // is not a text ink but must still be visible as a mark.
    for palette in [DSPalette.light, DSPalette.dark] {
        let name = palette.isDark ? "dark" : "light"
        check(palette.ink1.contrast(against: palette.surface) >= 12, "ds ink1 contrast \(name)")
        check(palette.ink2.contrast(against: palette.surface) >= 6, "ds ink2 contrast \(name)")
        check(palette.ink3.contrast(against: palette.surface) >= 4.5, "ds ink3 contrast \(name)")
        check(palette.warn.contrast(against: palette.surface) >= 4.5, "ds warn text contrast \(name)")
        check(palette.crit.contrast(against: palette.surface) >= 4.5, "ds crit contrast \(name)")
        check(palette.accent.contrast(against: palette.surface) >= 4.5, "ds accent mark contrast \(name)")
        check(palette.strong.contrast(against: palette.track) >= 7, "ds strong fill stands off the track \(name)")
        for ink in DSInk.allCases {
            check(palette.color(ink) == palette.rgb(ink).color, "ds palette lookup \(ink) \(name)")
        }
    }

    // Increase Contrast: rules in ink3, track in the rule colour, inks untouched.
    for dark in [false, true] {
        let base = DSPalette(isDark: dark)
        let high = DSPalette(isDark: dark, increasedContrast: true)
        check(high.rule == base.ink3 && high.axis == base.ink3, "ds increased contrast rule dark=\(dark)")
        check(high.track == base.rule, "ds increased contrast track dark=\(dark)")
        check(high.ink1 == base.ink1 && high.accent == base.accent && high.surface == base.surface,
              "ds increased contrast keeps inks dark=\(dark)")
        check(high.rule.contrast(against: high.surface) > base.rule.contrast(against: base.surface),
              "ds increased contrast strengthens rules dark=\(dark)")
        check(high != base, "ds palettes differ by contrast dark=\(dark)")
    }

    // Dark rules, axes and tracks stay visible where the panel is drawn: on the surface token
    // and on the vibrant material behind it (#323232 in sRGB; an unconverted Generic RGB render
    // reads #262626, which once made these look stronger than they were), in that order of
    // strength; the earlier values (#303236 rule, #2C2E32 track) vanished on the material.
    let dark = DSPalette.dark
    check(DSPalette.darkMaterial == DSRGB(0x323232) && DSPalette.lightMaterial == DSRGB(0xECECEC)
            && dark.material == DSPalette.darkMaterial && DSPalette.light.material == DSPalette.lightMaterial,
          "ds the materials are the sRGB values of the rendered panel")
    for (background, place) in [(dark.surface, "surface"), (DSPalette.darkMaterial, "material")] {
        check(dark.axis.contrast(against: background) >= 1.9, "ds dark axis visible on the \(place)")
        check(dark.rule.contrast(against: background) >= 1.6, "ds dark rule visible on the \(place)")
        check(dark.track.contrast(against: background) >= 1.4, "ds dark track visible on the \(place)")
    }
    // Light rules and tracks on the light material (the spec's #DADBD8 / #DDDEDB read 1.19 and 1.16:1).
    let light = DSPalette.light
    check(light.rule.contrast(against: DSPalette.lightMaterial) >= 1.24 && light.track.contrast(against: DSPalette.lightMaterial) >= 1.2
            && light.axis.contrast(against: DSPalette.lightMaterial) > light.rule.contrast(against: DSPalette.lightMaterial),
          "ds light axis > rule > track, visible on the material")
    // The hover wash is ink1 over the material (8 % dark, 6 % light): it shows in both
    // appearances (the light #EAEBE8 fill was 1.01:1 on the material), and text on it keeps
    // 3:1 because a raised row draws its ink3 runs in ink2.
    for palette in [DSPalette.light, DSPalette.dark, DSPalette(isDark: false, increasedContrast: true),
                    DSPalette(isDark: true, increasedContrast: true)] {
        let name = "dark \(palette.isDark), contrast \(palette.increasedContrast)"
        check(palette.hover == palette.ink1.mixed(over: palette.material, opacity: palette.hoverOpacity)
                && palette.hover.contrast(against: palette.material) >= 1.1, "ds hover wash visible on the material (\(name))")
        check(palette.raised.ink3 == palette.ink2 && palette.raised.ink1 == palette.ink1 && palette.raised.rule == palette.rule,
              "ds a raised row only lifts ink3 (\(name))")
        check(palette.raised.rgb(.ink3).contrast(against: palette.hover) >= 3
                && palette.raised.rgb(.ink2).contrast(against: palette.hover) >= 3
                && palette.raised.rgb(.ink1).contrast(against: palette.hover) >= 4.5,
              "ds text on a hovered row keeps 3:1 (\(name))")
    }
    check(dark.axis.contrast(against: dark.surface) > dark.rule.contrast(against: dark.surface)
          && dark.rule.contrast(against: dark.surface) > dark.track.contrast(against: dark.surface),
          "ds dark axis > rule > track")
    check(dark.accent.contrast(against: dark.track) >= 3 && dark.ink3.contrast(against: dark.track) >= 1.8,
          "ds dark fills on the track stay distinct")
    let darkHigh = DSPalette(isDark: true, increasedContrast: true)
    // The increased-contrast track is the rule, lighter now that it is tuned on the material.
    check(darkHigh.strong.contrast(against: darkHigh.track) >= 6, "ds strong fill stands off the increased-contrast track")
    check(DSKeycapHint.borderInk == .axis && dark.axis.contrast(against: dark.surface) > dark.rule.contrast(against: dark.surface),
          "ds keycap border uses the axis ink")

    // A tint is the colour mixed over the surface.
    let tint = DSRGB(0x000000).mixed(over: DSRGB(0xFFFFFF), opacity: 0.25)
    check(near(tint.red, 0.75) && near(tint.green, 0.75) && near(tint.blue, 0.75), "ds tint mixing")
    check(DSRGB(0x123456).mixed(over: DSRGB(0xFFFFFF), opacity: 2) == DSRGB(0x123456), "ds tint opacity clamps")

    // Charge tones: 20 % warns, 10 % is critical, anything unreadable stays neutral.
    check(DSTone.charge(percent: 21) == .normal && DSTone.charge(percent: 20) == .warning, "ds charge warn threshold")
    check(DSTone.charge(percent: 10.5) == .warning && DSTone.charge(percent: 10) == .critical, "ds charge crit threshold")
    check(DSTone.charge(percent: 0) == .critical && DSTone.charge(percent: .nan) == .normal, "ds charge edge values")
    check(DSTone.normal.textInk == .ink1 && DSTone.warning.textInk == .warn && DSTone.critical.textInk == .crit, "ds tone text inks")
    check(DSTone.normal.fillInk() == .accent && DSTone.warning.fillInk() == .warnFill && DSTone.critical.fillInk() == .crit,
          "ds tone fill inks")
    check(DSTone.normal.fillInk(normal: .strong) == .strong, "ds tone keeps the normal ink it is given")

    // Fill grammar: accent = apps, neutral = system; solid = resident, hatch = the rest.
    check(DSFill.app == .solid(.accent) && DSFill.wired == .solid(.strong) && DSFill.other == .solid(.ink3), "ds solid fills")
    check(DSFill.compressed == .hatch(.accent, on: 2, off: 2, rising: true), "ds compressed hatch")
    check(DSFill.cached == .hatch(.ink3, on: 1.3, off: 2.7, rising: false), "ds cached hatch")
    check(DSFill.unreadable == .hatch(.strong, on: 2, off: 2, rising: false), "ds unreadable hatch")
    check(DSFill.compressed.isHatch && DSFill.cached.isHatch && !DSFill.app.isHatch && !DSFill.free.isHatch, "ds hatch flag")
    check(DSFill.compressed.scaled(0.5) == .hatch(.accent, on: 1, off: 1, rising: true), "ds hatch scales")
    check(DSFill.app.scaled(0.5) == .app && DSFill.free.scaled(0.5) == .track, "ds solid fills do not scale")

    // Hatch lines: √2 · period apart, covering the rect, on a phase shared by neighbours.
    let rect = CGRect(x: 10, y: 0, width: 100, height: 10)
    let rising = DSHatch.lines(in: rect, period: 4, rising: true)
    let falling = DSHatch.lines(in: rect, period: 4, rising: false)
    let step = 4 * CGFloat(2).squareRoot()
    check(rising.count >= Int(100 / step) && rising.count <= Int(110 / step) + 3, "ds hatch line count \(rising.count)")
    check(falling.count == rising.count || abs(falling.count - rising.count) <= 1, "ds hatch both directions cover alike")
    check(zip(rising, rising.dropFirst()).allSatisfy { near($1.from.x - $0.from.x, step, 0.001) }, "ds hatch spacing")
    check(rising.allSatisfy { $0.to.x > $0.from.x && $0.to.y < $0.from.y }, "ds rising stripes go up to the right")
    check(falling.allSatisfy { $0.to.x < $0.from.x && $0.to.y < $0.from.y }, "ds falling stripes go up to the left")
    check(rising.allSatisfy { near(abs($0.to.x - $0.from.x), abs($0.to.y - $0.from.y), 0.001) }, "ds hatch is 45 degrees")
    // A stripe through the bottom-left corner and one through the top-right corner both exist.
    func crossing(_ line: (from: CGPoint, to: CGPoint), y: CGFloat) -> CGFloat {
        line.from.x + (line.to.x - line.from.x) * (y - line.from.y) / (line.to.y - line.from.y)
    }
    check((rising.map { crossing($0, y: rect.maxY) }.min() ?? .infinity) <= rect.minX - rect.height + step,
          "ds hatch reaches the leading corner")
    check((rising.map { crossing($0, y: rect.maxY) }.max() ?? -.infinity) >= rect.maxX - step,
          "ds hatch reaches the trailing corner")
    let neighbour = DSHatch.lines(in: CGRect(x: 110, y: 0, width: 37, height: 10), period: 4, rising: true)
    let phase = { (x: CGFloat) -> CGFloat in
        let remainder = (x / step).rounded() * step
        return abs(x - remainder)
    }
    check(neighbour.allSatisfy { phase(crossing($0, y: 10)) < 0.001 } && rising.allSatisfy { phase(crossing($0, y: 10)) < 0.001 },
          "ds hatch phase is anchored to the drawing, not the segment")
    check(DSHatch.lines(in: .zero, period: 4, rising: true).isEmpty, "ds hatch of an empty rect")
    check(DSHatch.lines(in: rect, period: 0, rising: true).isEmpty, "ds hatch with no period")
    check(DSHatch.lines(in: CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 10), period: 4, rising: true).isEmpty,
          "ds hatch of a non-finite rect")
    check(DSHatch.lines(in: CGRect(x: 0, y: 0, width: 1_000_000, height: 10), period: 0.01, rising: true).count <= 4096,
          "ds hatch line count is bounded")

    // Grid.
    check(DSGrid.panelWidth - 2 * DSGrid.inset == DSGrid.column, "ds column is the panel minus insets")
    check(4 * DSGrid.tilePitch == DSGrid.column, "ds four tiles fill the column")
    check(2 * DSGrid.halfColumn + DSGrid.gutter == DSGrid.column, "ds twin cells fill the column")
    check(DSGrid.snap(3.24) == 3.0 && DSGrid.snap(3.26) == 3.5 && DSGrid.snap(-0.2) == 0, "ds half-point snapping")

    // Segment geometry.
    let cores = DSSegments(count: 25, gap: 2, width: 123)
    check((0..<25).allSatisfy { near(cores.cell($0).width, 3) && near(cores.cell($0).x, CGFloat($0) * 5) }, "ds core cells are 3 pt on a 5 pt pitch")
    let hero = DSSegments(count: 20, gap: 2, width: 282)
    check((0..<20).allSatisfy { hero.cell($0).width >= 12 && hero.cell($0).width <= 12.5 }, "ds hero cells vary by at most half a point")
    check((0..<19).allSatisfy { near(hero.cell($0 + 1).x - (hero.cell($0).x + hero.cell($0).width), 2) }, "ds hero gaps are exact")
    check(near(hero.cell(19).x + hero.cell(19).width, 282), "ds last cell ends at the bar's width")
    check((0..<20).allSatisfy { near(DSGrid.snap(hero.cell($0).x), hero.cell($0).x) }, "ds cell edges sit on the half-point grid")
    let device = DSSegments(count: 50, gap: 1.5, width: 388)
    check((0..<50).allSatisfy { device.cell($0).width >= 6 && device.cell($0).width <= 6.5 }, "ds device charge cells")
    check(near(device.cell(49).x + device.cell(49).width, 388), "ds device charge bar ends at 388")
    let mini = DSSegments(count: 10, gap: 1, width: 39)
    check((0..<10).allSatisfy { near(mini.cell($0).width, 3) && near(mini.cell($0).x, CGFloat($0) * 4) }, "ds mini gauge cells")
    check(DSSegments.fineCount(width: 188) == 47 && DSSegments.fineCount(width: 388) == 97, "ds disk segment counts")
    check(DSSegments.fineCount(width: 1e300) == 100_000 && DSSegments.fineCount(width: .infinity) == 0
          && DSSegments.fineCount(width: 100, cell: .nan) == 0, "ds segment count survives huge and non-finite widths")
    check(DSSegments.fineCount(width: 2) == 0 && DSSegments.fineCount(width: .nan) == 0 && DSSegments.fineCount(width: 3) == 1,
          "ds disk segment count edge cases")
    let disk = DSSegments(count: 47, gap: 1, width: 188)
    check((0..<46).allSatisfy { disk.cell($0).width >= 2.5 && disk.cell($0).width <= 3.5 }, "ds disk cells stay near 3 pt")
    check(DSSegments(count: 0, gap: 1, width: 10).cell(0).width == 0 && cores.cell(25).width == 0 && cores.cell(-1).width == 0,
          "ds cells outside the bar are empty")
    check(DSSegments(count: -3, gap: -1, width: -5) == DSSegments(count: 0, gap: 0, width: 0), "ds segments clamp their inputs")

    // Lit segments: one of 25 is 4 %; the last one is partial between 12 % and 88 % of itself.
    let half = DSLitSegments.lit(fraction: 0.62, count: 25)
    check(half.full == 15 && near(half.partial, 0.5, 0.000001), "ds 62% lights 15.5 cells")
    check(DSLitSegments.lit(fraction: 0.48, count: 25).full == 12 && DSLitSegments.lit(fraction: 0.48, count: 25).partial == 0,
          "ds 48% lights exactly 12 cells")
    check(DSLitSegments.lit(fraction: 0.004, count: 25) == DSLitSegments(full: 0, partial: 0), "ds a sliver under 12% of a cell is not drawn")
    let sliver = DSLitSegments.lit(fraction: 0.0052, count: 25)
    check(sliver.full == 0 && near(sliver.partial, 0.13), "ds a sliver over 12% of a cell is drawn")
    check(DSLitSegments.lit(fraction: 0.0356, count: 25) == DSLitSegments(full: 1, partial: 0), "ds 89% of a cell rounds up to a full cell")
    check(DSLitSegments.lit(fraction: 0.1552, count: 25) == DSLitSegments(full: 4, partial: 0)
          && DSLitSegments.lit(fraction: 0.0348, count: 25).full == 0 && abs(DSLitSegments.lit(fraction: 0.0348, count: 25).partial - 0.87) < 1e-9,
          "ds 88% of a cell or more rounds up, just under stays partial")
    check(DSLitSegments.lit(fraction: 0.999, count: 25) == DSLitSegments(full: 25, partial: 0), "ds nearly full is full")
    check(DSLitSegments.lit(fraction: 1.7, count: 25) == DSLitSegments(full: 25, partial: 0), "ds over 100% clamps")
    check(DSLitSegments.lit(fraction: -0.2, count: 25) == DSLitSegments(full: 0, partial: 0), "ds negative clamps to nothing")
    check(DSLitSegments.lit(fraction: nil, count: 25) == DSLitSegments(full: 0, partial: 0), "ds missing value lights nothing")
    check(DSLitSegments.lit(fraction: .nan, count: 25) == DSLitSegments(full: 0, partial: 0), "ds non-finite value lights nothing")
    check(DSLitSegments.lit(fraction: 0.5, count: 0) == DSLitSegments(full: 0, partial: 0), "ds no cells, nothing lit")
    let charge = DSLitSegments.lit(fraction: 0.82, count: 20)
    check(charge.full == 16 && near(charge.partial, 0.4, 0.000001), "ds 82% of 20 cells")
    for percent in stride(from: 0.0, through: 100.0, by: 0.5) {
        let lit = DSLitSegments.lit(fraction: percent / 100, count: 25)
        let drawn = Double(lit.full) + lit.partial
        check(lit.full >= 0 && lit.full <= 25 && (lit.partial == 0 || (lit.partial > 0.12 && lit.partial < 0.88)),
              "ds lit cells within rules at \(percent)")
        check(abs(drawn - percent / 4) <= 0.1200001, "ds lit cells track the value at \(percent)")
    }

    // Type roles: SF Mono for every number, and the zh-Hans label rules.
    let monoRoles: [DSTextRole] = [.hero, .heroPower, .heroDevice, .heroUnit, .value, .valueLarge, .unit, .tableValue,
                                   .tableNumber, .tableRank, .meta, .metaStrong, .tick, .legendValue, .keycap, .cellKey]
    for role in DSTextRole.allCases {
        for language in AppLanguage.allCases {
            let style = role.style(for: language)
            check(style.mono == monoRoles.contains(role), "ds \(role) design \(language.rawValue)")
            check(style.size >= 8 && style.size <= 40, "ds \(role) size \(language.rawValue)")
        }
    }
    let english = AppLanguage.english
    let chinese = AppLanguage.simplifiedChinese
    check(DSTextRole.sectionLabel.style(for: english) == DSTextStyle(size: 10, weight: .semibold, tracking: 0.8, uppercase: true),
          "ds section label en: 10 semibold +0.08 em caps")
    check(DSTextRole.sectionLabel.style(for: chinese) == DSTextStyle(size: 11, weight: .medium, tracking: 0.22),
          "ds section label zh: 11 medium +0.02 em, no caps")
    check(DSTextRole.tileLabel.style(for: english) == DSTextStyle(size: 9, weight: .semibold, tracking: 0.72, uppercase: true),
          "ds tile label en: 9 semibold caps")
    check(DSTextRole.tileLabel.style(for: chinese) == DSTextStyle(size: 10.5), "ds tile label zh: 10.5 regular, no tracking")
    check(DSTextRole.meta.style(for: english).size == 10 && DSTextRole.meta.style(for: chinese).size == 10.5, "ds meta size by language")
    check(DSTextRole.tabLabel.style(for: english).size == 11.5 && DSTextRole.tabLabel.style(for: chinese).size == 12, "ds tab label size by language")
    check(DSTextRole.tabLabelSelected.style(for: english).weight == .semibold && DSTextRole.tabLabel.style(for: english).weight == .medium,
          "ds selected tab is semibold")
    check(DSTextRole.hero.style(for: english) == DSTextStyle(size: 28, weight: .medium, mono: true, tracking: -0.84), "ds hero readout")
    check(DSTextRole.heroPower.style(for: english).size == 40 && DSTextRole.heroPower.style(for: english).weight == .regular, "ds power hero")
    check(DSTextRole.heroDevice.style(for: english).size == 22, "ds device hero")
    check(DSTextRole.tick.style(for: english).size == 8, "ds ticks are 8 pt")
    for role in DSTextRole.allCases where role != .sectionLabel && role != .tileLabel {
        check(!role.style(for: english).uppercase && !role.style(for: chinese).uppercase, "ds only labels are capitalised: \(role)")
    }
    for role in DSTextRole.allCases {
        check(!role.style(for: chinese).uppercase, "ds no capitals in zh: \(role)")
        check(role.style(for: chinese).size >= role.style(for: english).size, "ds zh is never smaller: \(role)")
    }
    L10n.language = .simplifiedChinese
    check(DSTextRole.sectionLabel.style == DSTextRole.sectionLabel.style(for: chinese), "ds role follows the app language (zh)")
    L10n.language = .english
    check(DSTextRole.sectionLabel.style == DSTextRole.sectionLabel.style(for: english), "ds role follows the app language (en)")

    // Memory quantities: binary units, whole megabytes, three significant digits from GB up.
    let mb = 1_048_576.0
    let gb = 1_073_741_824.0
    check(DSFormat.memory(1.02 * gb) == DSQuantity(number: "1.02", unit: "GB"), "ds 1.02 GB")
    check(DSFormat.memory(870 * mb) == DSQuantity(number: "870", unit: "MB"), "ds 870 MB")
    check(DSFormat.memory(80 * mb) == DSQuantity(number: "80", unit: "MB"), "ds 80 MB")
    check(DSFormat.memory(999.4 * mb) == DSQuantity(number: "999", unit: "MB"), "ds 999 MB stays in MB")
    check(DSFormat.memory(999.6 * mb) == DSQuantity(number: "0.98", unit: "GB"), "ds unit steps up before a fourth digit")
    check(DSFormat.memory(1000 * mb) == DSQuantity(number: "0.98", unit: "GB"), "ds 1000 MB is 0.98 GB")
    check(DSFormat.memory(12.44 * gb) == DSQuantity(number: "12.4", unit: "GB"), "ds 12.4 GB")
    check(DSFormat.memory(128 * gb) == DSQuantity(number: "128", unit: "GB"), "ds 128 GB")
    check(DSFormat.memory(9.996 * gb) == DSQuantity(number: "10.0", unit: "GB"), "ds rounding never yields four digits")
    check(DSFormat.memory(0) == DSQuantity(number: "0", unit: "B"), "ds zero bytes is a real reading")
    check(DSFormat.memory(512) == DSQuantity(number: "512", unit: "B") && DSFormat.memory(4096) == DSQuantity(number: "4", unit: "KB"), "ds small sizes")
    check(DSFormat.memory(2048 * gb) == DSQuantity(number: "2.00", unit: "TB"), "ds terabytes")
    check(DSFormat.memory(.nan) == nil && DSFormat.memory(-1) == nil && DSFormat.memory(.infinity) == nil, "ds unreadable memory has no text")
    check(DSQuantity(number: "1.02", unit: "GB").compact == "1.02G" && DSQuantity(number: "870", unit: "MB").compact == "870M", "ds compact units")
    check(DSQuantity(number: "1.02", unit: "GB").spaced == "1.02 GB" && DSQuantity(number: "5", unit: "").spaced == "5", "ds spaced quantity")
    check(DSFormat.gigabytes(3.59 * gb) == "3.59" && DSFormat.gigabytes(0) == "0.00" && DSFormat.gigabytes(128 * gb) == "128.0", "ds gigabytes")
    check(DSFormat.gigabytes(.nan) == nil && DSFormat.gigabytes(-5) == nil, "ds unreadable gigabytes")
    check(DSFormat.percent(61.6) == "62%" && DSFormat.percent(0) == "0%" && DSFormat.percent(.nan) == nil, "ds whole percent")
    check(DSFormat.oneDecimal(38.64) == "38.6" && DSFormat.oneDecimal(0) == "0.0" && DSFormat.oneDecimal(.infinity) == nil, "ds one decimal")
    check(DSFormat.rank(1) == "01" && DSFormat.rank(12) == "12" && DSFormat.rank(-4) == "00", "ds rank is two digits")

    // The catalogue has both languages for everything a component draws itself.
    L10n.language = .english
    let en = [DSStrings.kindApp, DSStrings.kindCompressed, DSStrings.kindWired, DSStrings.kindCached, DSStrings.kindFree,
              DSStrings.top, DSStrings.otherApps, DSStrings.columnApp, DSStrings.columnProcesses, DSStrings.columnMemory,
              DSStrings.viewList, DSStrings.viewMap, DSStrings.footprintNote, DSStrings.more(4), DSStrings.unreadableNote(3)]
    L10n.language = .simplifiedChinese
    let zh = [DSStrings.kindApp, DSStrings.kindCompressed, DSStrings.kindWired, DSStrings.kindCached, DSStrings.kindFree,
              DSStrings.top, DSStrings.otherApps, DSStrings.columnApp, DSStrings.columnProcesses, DSStrings.columnMemory,
              DSStrings.viewList, DSStrings.viewMap, DSStrings.footprintNote, DSStrings.more(4), DSStrings.unreadableNote(3)]
    check(zip(en, zh).allSatisfy { !$0.isEmpty && !$1.isEmpty && $0 != $1 }, "ds strings exist in both languages")
    check(en[1] == "Compr." && zh[1] == "已压缩", "ds the legend abbreviates Compressed in English only")
    check(en[7] == "Name" && zh[7] == "名称", "ds the name column is headed Name: it lists helpers and tools, not only apps")
    check(en[11] == "map" && zh[11] == "树图", "ds the map toggle is 树图 in zh")
    L10n.language = .english
    check(DSStrings.unreadableNote(1).hasPrefix("1 system process belongs"), "ds unreadable note singular")
    check(DSStrings.processesSpoken(1) == "1 process" && DSStrings.processesSpoken(7) == "7 processes", "ds process plural")
}
