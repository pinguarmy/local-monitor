import AppKit
import SwiftUI

/// `--render-gallery <directory>`: renders the design-system components with fixed sample data
/// into PNG files, so a change to a component can be checked by eye without live readings.
/// Nothing is sampled and nothing outside the given directory is written.
/// With `--gallery-timing` the run also draws every instrument offscreen 200 times and prints
/// one `UI_GALLERY_TIMING name= ms_per_draw=` line each (see DSGalleryTiming.swift).
/// `--gallery-scale 1` also writes every sheet at 1x ("…-1x.png": the hatches, 1 pt gaps and
/// menu bar bars on a non-Retina grid), and `--gallery-contrast increased` writes it with the
/// Increase Contrast palette ("…-ic.png"), which a render cannot get from the system setting.
extension HarnessOptions {
    var galleryDirectory: String? { value(after: "--render-gallery") }
    var galleryTiming: Bool { arguments.contains("--gallery-timing") }
    /// An extra bitmap scale to render, besides 2x.
    var galleryScale: CGFloat? {
        guard let text = value(after: "--gallery-scale"), let scale = Double(text), scale > 0, scale <= 4, scale != 2 else { return nil }
        return CGFloat(scale)
    }
    var galleryIncreasedContrast: Bool { value(after: "--gallery-contrast") == "increased" }
}

/// One rendering of every sheet: its scale, contrast and the file name suffix.
struct DSGalleryVariant {
    var scale: CGFloat = 2
    var increasedContrast = false
    var suffix = ""

    static func all(options: HarnessOptions) -> [DSGalleryVariant] {
        var variants = [DSGalleryVariant()]
        if let scale = options.galleryScale {
            variants.append(DSGalleryVariant(scale: scale, suffix: "-\(String(format: "%g", Double(scale)))x"))
        }
        if options.galleryIncreasedContrast {
            variants.append(DSGalleryVariant(increasedContrast: true, suffix: "-ic"))
        }
        return variants
    }
}

extension AppDelegate {
    /// Prints one `UI_GALLERY_WRITTEN path=` line per file and `UI_GALLERY_RESULT success=`.
    /// Every sheet is written twice, light and dark, for the language of `--language`.
    func renderGallery(to directory: String, options: HarnessOptions) {
        var success = true
        var written = 0
        let folder = URL(fileURLWithPath: directory, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            print("UI_GALLERY_FAILED directory \(error.localizedDescription)")
            success = false
        }
        if success {
            for variant in DSGalleryVariant.all(options: options) {
            for sheet in DSGallery.sheets() {
                for dark in [false, true] {
                    let name = "\(sheet.name)-\(dark ? "dark" : "light")-\(L10n.language.rawValue)\(variant.suffix).png"
                    let file = folder.appendingPathComponent(name)
                    guard let data = DSGallery.png(of: sheet, dark: dark, variant: variant) else {
                        print("UI_GALLERY_FAILED render \(name)")
                        success = false
                        continue
                    }
                    do {
                        try data.write(to: file)
                        written += 1
                        print("UI_GALLERY_WRITTEN path=\(file.path)")
                    } catch {
                        print("UI_GALLERY_FAILED write \(name) \(error.localizedDescription)")
                        success = false
                    }
                }
            }
            }
        }
        if options.galleryTiming { DSGallery.runTiming() }
        print("UI_GALLERY_RESULT success=\(success && written > 0)")
        fflush(stdout)
        exit(success && written > 0 ? 0 : 1)
    }
}

/// One gallery sheet: a 420 pt wide column of components at their real sizes.
struct DSGallerySheet {
    /// File name stem, e.g. "b-chrome".
    let name: String
    let title: String
    let content: AnyView
}

/// The component gallery. Sample names and numbers are fixed, and the labels that stand in for
/// page strings are given in both languages so the zh-Hans sheets exercise the Chinese type
/// rules; the grey annotations are notes to the developer and stay in English.
@MainActor
enum DSGallery {
    static func sheets() -> [DSGallerySheet] {
        [tokensSheet(), chromeSheet(), barsSheet(), tableSheet(), treemapSheet(),
         seriesSheet(), flowSheet(), menuBarSheet()]
    }

    /// Renders a sheet offscreen, at 2x unless the variant says otherwise. No window is created.
    static func png(of sheet: DSGallerySheet, dark: Bool, variant: DSGalleryVariant = DSGalleryVariant()) -> Data? {
        let view = DSGalleryPage(title: sheet.title, dark: dark, content: sheet.content)
            .environment(\.colorScheme, dark ? .dark : .light)
            .environment(\.dsContrastOverride, variant.increasedContrast ? .increased : nil)
            .frame(width: DSGrid.panelWidth)
            .fixedSize(horizontal: false, vertical: true)
        let renderer = ImageRenderer(content: view)
        renderer.scale = variant.scale
        guard let image = renderer.cgImage else { return nil }
        let bitmap = NSBitmapImageRep(cgImage: image)
        return (bitmap.converting(to: .sRGB, renderingIntent: .default) ?? bitmap).representation(using: .png, properties: [:])
    }

    nonisolated static func tr(_ en: String, _ zh: String) -> String { DSStrings.tr(en: en, zh: zh) }
}

/// The mock panel column a sheet is drawn in. The real panel keeps the popover material; an
/// offscreen render has none, so the sheet paints the material as the panel renders it
/// (`DSPalette.material`): rules, tracks and the hover wash look as they will in the panel.
struct DSGalleryPage: View {
    let title: String
    let dark: Bool
    let content: AnyView
    @DSTheme() private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                DSType.text(title, .meta, .ink2, in: palette)
                Spacer()
                DSType.text("\(dark ? "dark" : "light") · \(L10n.language.rawValue)", .meta, .ink3, in: palette)
            }
            .padding(.horizontal, DSGrid.inset)
            .frame(height: 26)
            content
        }
        .frame(width: DSGrid.panelWidth, alignment: .leading)
        .background(palette.material.color)
    }
}

/// A developer annotation between specimens.
struct DSGalleryNote: View {
    let text: String
    @DSTheme() private var palette

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 9, design: .monospaced))
            .foregroundColor(palette.color(.ink3))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 9)
            .padding(.bottom, 4)
    }
}

// MARK: - Sheet a: tokens and type

private extension DSTextStyle {
    var summary: String {
        var parts = ["\(mono ? "SF Mono" : "SF Pro") \(String(format: "%g", Double(size)))"]
        switch weight {
        case .regular: break
        case .medium: parts.append("medium")
        case .semibold: parts.append("semibold")
        }
        if tracking != 0 { parts.append(String(format: "%+.2f pt", Double(tracking))) }
        if uppercase { parts.append("caps") }
        return parts.joined(separator: " ")
    }
}

private struct DSGalleryTokenRow: View {
    let name: String
    let ink: DSInk
    let note: String
    @DSTheme() private var palette

    var body: some View {
        HStack(spacing: 8) {
            DSType.text(name, .meta, .ink1, in: palette).frame(width: 58, alignment: .leading)
            RoundedRectangle(cornerRadius: 2)
                .fill(palette.color(ink))
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(palette.color(.ink3), lineWidth: 0.5))
                .frame(width: 22, height: 11)
            DSType.text(palette.rgb(ink).hex, .meta, .ink2, in: palette).frame(width: 52, alignment: .leading)
            DSType.text(note, .caption, .ink3, in: palette).lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(height: 17)
    }
}

private struct DSGalleryFillRow: View {
    let name: String
    let fill: DSFill
    let note: String
    @DSTheme() private var palette

    var body: some View {
        HStack(spacing: 8) {
            DSType.text(name, .meta, .ink1, in: palette).frame(width: 70, alignment: .leading)
            DSFillSwatch(fill: fill, width: 96, height: 10)
            DSFillSwatch(fill: fill)
            DSType.text(note, .caption, .ink3, in: palette).lineLimit(1)
            Spacer(minLength: 0)
        }
        .frame(height: 17)
    }
}

private struct DSGalleryTypeRow: View {
    let sample: String
    let role: DSTextRole
    var ink: DSInk = .ink1
    let use: String
    @DSTheme() private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            DSType.text(sample, role, ink, in: palette)
                .lineLimit(1)
                .frame(width: 150, alignment: .leading)
            DSType.text("\(role.style.summary) · \(use)", .tick, .ink3, in: palette)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
    }
}

/// The grid drawn to scale: the 16 pt insets and the rules on multiples of 97 pt.
private struct DSGalleryGrid: View {
    @DSTheme() private var palette

    var body: some View {
        let colors = palette
        Canvas { context, size in
            let top: CGFloat = 12
            var rules = Path()
            for index in 0...4 {
                let x = DSGrid.snap(CGFloat(index) * DSGrid.tilePitch) + (index == 4 ? -0.5 : 0.5)
                rules.move(to: CGPoint(x: x, y: top))
                rules.addLine(to: CGPoint(x: x, y: size.height))
                context.dsDraw(DSType.text("\(Int(CGFloat(index) * DSGrid.tilePitch))", .tick, colors.color(.ink3)),
                               x: index == 4 ? size.width : CGFloat(index) * DSGrid.tilePitch,
                               baseline: 8, anchor: index == 4 ? .trailing : .leading)
            }
            context.stroke(rules, with: .color(colors.color(.rule)), lineWidth: 1)
            let half = CGRect(x: 0, y: top + 6, width: DSGrid.halfColumn, height: 8)
            let other = CGRect(x: DSGrid.halfColumn + DSGrid.gutter, y: top + 6, width: DSGrid.halfColumn, height: 8)
            context.fill(Path(half), with: .color(colors.color(.track)))
            context.fill(Path(other), with: .color(colors.color(.track)))
            context.dsDraw(DSType.text("188", .tick, colors.color(.ink2)), x: half.midX, baseline: top + 26, anchor: .center)
            context.dsDraw(DSType.text("12", .tick, colors.color(.ink2)), x: half.maxX + 6, baseline: top + 26, anchor: .center)
            context.dsDraw(DSType.text("188", .tick, colors.color(.ink2)), x: other.midX, baseline: top + 26, anchor: .center)
        }
        .frame(width: DSGrid.column, height: 42)
    }
}

extension DSGallery {
    static func tokensSheet() -> DSGallerySheet {
        let tokens: [(String, DSInk, String)] = [
            ("surface", .surface, "text contrast reference, never painted"),
            ("ink1", .ink1, "values, names"),
            ("ink2", .ink2, "labels, units"),
            ("ink3", .ink3, "captions, ticks, keys"),
            ("rule", .rule, "1 pt rules"),
            ("axis", .axis, "chart axes, node outlines"),
            ("track", .track, "empty bar segment, unlit dot"),
            ("accent", .accent, "the one signal colour, marks only"),
            ("strong", .strong, "wired / system solid"),
            ("warn", .warn, "warning (text)"),
            ("warnFill", .warnFill, "warning (fill)"),
            ("crit", .crit, "critical"),
            ("hover", .hover, "hover row · ink1 8 % dark, 6 % light"),
        ]
        let fills: [(String, DSFill, String)] = [
            ("app", .app, "accent solid · resident, apps"),
            ("compressed", .compressed, "accent hatch 2/2 · compressed"),
            ("wired", .wired, "strong solid · kernel"),
            ("cached", .cached, "ink3 hatch 1.3/2.7 · reclaimable"),
            ("free", .free, "bare track"),
            ("unreadable", .unreadable, "strong hatch 2/2 · unattributed"),
            ("other", .other, "ink3 solid · other apps"),
            ("warn", .solid(.warnFill), "low charge"),
            ("crit", .solid(.crit), "very low charge"),
        ]
        let content = VStack(alignment: .leading, spacing: 0) {
            DSSection(showsRule: false) {
                DSSectionHeader(tr("Tokens", "颜色"), meta: [.note("DSPalette · DSInk")])
                ForEach(tokens, id: \.0) { token in
                    DSGalleryTokenRow(name: token.0, ink: token.1, note: token.2)
                }
            }
            DSSection {
                DSSectionHeader(tr("Fill grammar", "填充规则"), meta: [.note("DSFill")])
                ForEach(fills, id: \.0) { fill in
                    DSGalleryFillRow(name: fill.0, fill: fill.1, note: fill.2)
                }
            }
            DSSection {
                DSSectionHeader(tr("Type", "字体"), meta: [.note("DSTextRole")])
                DSGalleryTypeRow(sample: "23", role: .hero, use: "hero readout")
                DSGalleryTypeRow(sample: "82", role: .heroPower, use: "Mac charge")
                DSGalleryTypeRow(sample: "64", role: .heroDevice, use: "device charge")
                DSGalleryTypeRow(sample: "2.41 MB/s", role: .valueLarge, use: "instrument value")
                DSGalleryTypeRow(sample: "4,563 mAh", role: .value, use: "tile value")
                DSGalleryTypeRow(sample: "1.02 GB", role: .tableValue, use: "table value")
                DSGalleryTypeRow(sample: "5.71 / 8.00 GB", role: .meta, ink: .ink2, use: "meta")
                DSGalleryTypeRow(sample: "100 · 50 · 0", role: .tick, ink: .ink3, use: "axis ticks only")
                DSGalleryTypeRow(sample: "Google Chrome", role: .name, use: "names")
                DSGalleryTypeRow(sample: "iPhone 15 Pro", role: .deviceName, use: "device name")
                DSGalleryTypeRow(sample: tr("Nominal", "正常"), role: .word, use: "word value")
                DSGalleryTypeRow(sample: tr("Memory used", "已用内存"), role: .sectionLabel, ink: .ink2, use: "section label")
                DSGalleryTypeRow(sample: tr("Full charge", "充满容量"), role: .tileLabel, ink: .ink3, use: "tile / column label")
                DSGalleryTypeRow(sample: tr("Values come from the device.", "读数来自设备本身。"), role: .caption,
                                 ink: .ink3, use: "caption")
            }
            DSSection {
                DSSectionHeader(tr("Grid", "网格"), meta: [.note("16 · 388 · 97 · 188 + 12 + 188")])
                DSGalleryGrid()
            }
        }
        return DSGallerySheet(name: "a-tokens", title: "a · tokens + type", content: AnyView(content))
    }
}

// MARK: - Sheet b: chrome primitives

private struct DSGalleryHints: View {
    var body: some View {
        HStack(spacing: 12) {
            DSKeycapHint(key: "⌘R", label: DSGallery.tr("Refresh", "刷新"), action: {})
            DSKeycapHint(key: "⌘P", label: DSGallery.tr("Pin", "固定"), action: {})
            DSKeycapHint(key: "⌘P", label: DSGallery.tr("Pin", "固定"), inverted: true, action: {})
            DSKeycapHint(key: "⌘Q", label: DSGallery.tr("Quit", "退出"), action: {})
            Spacer(minLength: 0)
        }
    }
}

extension DSGallery {
    static func chromeSheet() -> DSGallerySheet {
        let tabs = [
            DSTabItem(id: 0, label: tr("System", "系统"), value: "23%"),
            DSTabItem(id: 1, label: tr("Memory", "内存"), value: "71%"),
            DSTabItem(id: 2, label: tr("Power", "电源"), value: "82%"),
            DSTabItem(id: 3, label: tr("Devices", "设备"), value: "2"),
        ]
        let health = [
            DSTile(label: tr("Cycles", "循环次数"), value: .number("214")),
            DSTile(label: tr("Full charge", "充满容量"), value: .number("4,563", unit: "mAh")),
            DSTile(label: tr("Design", "设计容量"), value: .number("5,103", unit: "mAh")),
            DSTile(label: tr("Reported max", "系统上报"), value: .number("90", unit: "%")),
        ]
        let machine = [
            DSTile(label: tr("Thermal", "热状态"), value: .ladder(.thermal(level: 1), word: tr("Nominal", "正常"))),
            DSTile(label: tr("SoC", "芯片"), value: .number("48.2", unit: "°C")),
            DSTile(label: tr("SSD", "SSD"), value: .number("36.0", unit: "°C")),
            DSTile(label: tr("Low Power", "低功耗"), value: .word(tr("Off", "已关闭"))),
            DSTile(label: tr("Uptime", "运行时间"), value: .reading([
                DSReadingPart(text: "3"), DSReadingPart(text: "d ", isUnit: true),
                DSReadingPart(text: "04"), DSReadingPart(text: "h ", isUnit: true),
                DSReadingPart(text: "12"), DSReadingPart(text: "m", isUnit: true),
            ])),
        ]
        let degraded = [machine[0], machine[3], machine[4]]
        let hot = [
            DSTile(label: tr("Thermal", "热状态"), value: .ladder(.thermal(level: 3), word: tr("Serious", "严重"))),
            DSTile(label: tr("Charge", "电量"), value: .number("18", unit: "%"), tone: .warning),
            DSTile(label: tr("Charge", "电量") + " 2", value: .number("7", unit: "%"), tone: .critical),
        ]
        let topCPU = [
            DSTopItem.cpu(name: "Xcode", percent: 84.3), DSTopItem.cpu(name: "Google Chrome", percent: 38.6),
            DSTopItem.cpu(name: tr("Safari", "Safari 浏览器"), percent: 9.2),
        ].compactMap { $0 }
        let topMemory = [
            DSTopItem.memory(name: "Google Chrome", bytes: 1.02 * 1_073_741_824),
            DSTopItem.memory(name: "Xcode", bytes: 870 * 1_048_576),
            DSTopItem.memory(name: tr("Safari", "Safari 浏览器"), bytes: 610 * 1_048_576),
        ].compactMap { $0 }
        let topLong = [
            DSTopItem.memory(name: "Microsoft Teams (work or school)", bytes: 2.31 * 1_073_741_824),
            DSTopItem.memory(name: "Adobe Premiere Pro 2026", bytes: 1.84 * 1_073_741_824),
            DSTopItem.memory(name: "Visual Studio Code Insiders", bytes: 912 * 1_048_576),
        ].compactMap { $0 }
        let content = VStack(alignment: .leading, spacing: 0) {
            DSTabStrip(tabs: tabs, selection: 1, onSelect: { _ in })
            DSSection(showsRule: false) {
                DSSectionHeader("CPU", meta: [
                    DSMetaItem(key: tr("load 1·5·15 m", "负载 1·5·15 分"),
                               values: [.init(text: "2.14", strong: true), .init(text: "1.87"), .init(text: "1.62")]),
                ])
                HStack(alignment: .top, spacing: 16) {
                    DSReadout(value: "23", unit: "%", width: 84)
                    DSReadout(value: "5.71", unit: "GB", sub: "\(tr("of", "共")) 8.00 GB · 71%", width: 132)
                    DSReadout(value: nil, unit: "%")
                    DSReadout(value: "64", unit: "%", size: .device)
                    DSReadout(value: "18", unit: "%", size: .device, tone: .warning)
                }
                DSGalleryNote("DSReadout · hero 84 pt column · hero + sub 132 pt · (missing: nothing) · device · device warn")
                HStack(alignment: .top, spacing: 24) {
                    DSReadout(value: "82", unit: "%", size: .power, width: 96)
                    DSReadout(value: "9", unit: "%", size: .power, tone: .critical, width: 96)
                }
                DSGalleryNote("DSReadout .power · normal · critical")
            }
            DSSection {
                DSSectionHeader(tr("Memory", "内存"), meta: [
                    .level(tr("pressure", "压力"), .pressure(level: 1), word: tr("normal", "正常")),
                    DSMetaItem(values: [.init(text: "5.71", strong: true), .init(text: "/ 8.00 GB")]),
                ])
                DSTopLine(items: topCPU)
                DSGalleryNote("DSTopLine · CPU (values ink2)")
                DSTopLine(items: topMemory, showsChevron: true)
                DSGalleryNote("DSTopLine · memory (number ink1, unit ink2) + chevron")
                DSTopLine(items: topLong, showsChevron: true)
                DSGalleryNote("DSTopLine · long names truncate, values never")
            }
            DSSection {
                DSSectionHeader(tr("Battery", "电池"), meta: [
                    .symbolReading("bolt.fill", tr("Charging", "充电中")),
                    .reading(tr("full in", "充满还需"), "1:12", strong: true),
                ])
                DSGalleryNote("DSMetaItem.symbolReading · leading SF Symbol in accent, not spoken")
            }
            DSSection {
                DSSectionHeader(tr("By app", "按应用"), meta: [.note(tr("footprint", "占用量")), .reading(nil, "10.4 GB")]) {
                    DSViewToggle(labels: [DSStrings.viewList, DSStrings.viewMap], selection: 0, onSelect: { _ in })
                }
                DSSectionHeader(tr("Per core", "各核心"), meta: [.note(tr("2 min", "2 分钟"))]) {
                    DSViewToggle(labels: [tr("now", "当前"), tr("2 min", "2 分钟")], selection: 1, onSelect: { _ in })
                }
                DSGalleryNote("DSSectionHeader + DSViewToggle (first selected · second selected)")
                DSSectionHeader(tr("Network", "网络"), meta: [
                    .note("Wi-Fi · en0"), .reading(nil, "−52 dBm"), .reading(nil, "866 Mbps"), .reading(nil, "ch 149"),
                ])
                DSSectionHeader(tr("USB devices", "USB 设备"), meta: [
                    .reading(nil, tr("2 connected", "已连接 2 台")), .note(tr("updated 14:32:08", "更新于 14:32:08")),
                ])
                DSGalleryNote("header meta: items carry their own separator; a missing item closes up")
                HStack(spacing: 18) {
                    DSLevelLadder(level: .pressure(level: 1), word: tr("normal", "正常"), style: .meta)
                    DSLevelLadder(level: .pressure(level: 2), word: tr("warning", "警告"), style: .meta)
                    DSLevelLadder(level: .pressure(level: 3), word: tr("critical", "危急"), style: .meta)
                    Spacer(minLength: 0)
                }
                .frame(height: 16)
                HStack(spacing: 14) {
                    DSLevelLadder(level: .thermal(level: 1), word: tr("Nominal", "正常"))
                    DSLevelLadder(level: .thermal(level: 2), word: tr("Fair", "偏热"))
                    DSLevelLadder(level: .thermal(level: 3), word: tr("Serious", "过热"))
                    DSLevelLadder(level: .thermal(level: 4), word: tr("Critical", "危急"))
                    Spacer(minLength: 0)
                }
                .frame(height: 18)
                DSGalleryNote("DSLevelLadder · pressure 3 steps (meta) · thermal 4 steps (tile)")
            }
            DSSection {
                DSSectionHeader(tr("Health", "健康"), meta: [
                    .reading(tr("capacity ratio", "容量比"), "89.4%", strong: true),
                    .reading(tr("condition", "状况"), tr("Normal", "正常")),
                ])
                DSTileRow(tiles: health)
                DSGalleryNote("DSTileRow · four tiles on the 97 pt pitch")
                DSTileRow(tiles: machine)
                DSGalleryNote("five tiles wrap as 3 + 2 · ladder, number, word and multi-part values")
                DSTileRow(tiles: degraded)
                DSGalleryNote("two readings missing: tiles flow left, no hole · last tile takes the rest")
                DSTileRow(tiles: hot)
                DSGalleryNote("abnormal states: ladder crit · number warn · number crit")
            }
            DSSection {
                DSCaption(text: tr("Battery power is measured at the battery, not whole-system draw. Capacity ratio is an estimate, not Apple’s health rating.",
                                   "电池功率在电池端测得，并非整机功耗。容量比为估算值，并非 Apple 的健康度评级。"))
                DSGalleryNote("DSCaption")
            }
            DSRule()
            DSGalleryHints()
                .padding(.horizontal, DSGrid.inset)
                .frame(height: 34)
        }
        return DSGallerySheet(name: "b-chrome", title: "b · chrome primitives", content: AnyView(content))
    }
}
