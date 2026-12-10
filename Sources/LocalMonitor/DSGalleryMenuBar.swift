import AppKit
import SwiftUI

// Gallery sheet h: the menu bar images, composited on a light and a dark menu-bar-like strip
// at their real size and enlarged three times, plus their degraded states.

/// One menu bar image as the gallery shows it: its drawing, its size and what it is.
struct DSGalleryMenuItem: Identifiable {
    let name: String
    let note: String
    let size: CGSize
    let draw: (CGContext) -> Void
    /// The status item's ordinary title beside the image (the sparkline's percentage).
    var title: String? = nil
    /// Pixels per point of the bitmap; nil renders at 2x (a Retina menu bar). A 1x specimen
    /// shows the pixel grid of a non-Retina display, enlarged without smoothing.
    var renderScale: CGFloat? = nil

    var id: String { name }
}

/// A menu bar image tinted like a template image, at `magnification` times its size.
private struct DSGalleryMenuImage: View {
    let item: DSGalleryMenuItem
    let magnification: CGFloat
    let color: Color

    var body: some View {
        // The sheets are rendered at 2x: the bitmap gets two pixels per magnified point, so
        // what is on the sheet is what a Retina menu bar shows, pixel for pixel.
        let scale = item.renderScale ?? 2 * magnification
        if let image = DSMenuBar.render(size: item.size, scale: scale, draw: item.draw) {
            Image(decorative: image, scale: item.renderScale.map { $0 / magnification } ?? 2)
                .renderingMode(.template)
                .interpolation(.none)
                .foregroundColor(color)
                .frame(width: item.size.width * magnification, height: item.size.height * magnification)
        }
    }
}

private struct DSGalleryMenuTile: View {
    let item: DSGalleryMenuItem
    let ink: Color
    let dim: Color
    let edge: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .center, spacing: 9) {
                DSGalleryMenuImage(item: item, magnification: 3, color: ink)
                if let title = item.title {
                    Text(verbatim: title).font(.system(size: 39)).monospacedDigit().foregroundColor(ink).fixedSize()
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(edge, lineWidth: 1))
            Text(verbatim: item.name).font(.system(size: 11, weight: .semibold)).foregroundColor(ink)
            Text(verbatim: item.note).font(.system(size: 9, design: .monospaced)).foregroundColor(dim)
        }
    }
}

/// A strip in the colours of a light or dark menu bar: the items at 1x in context, then at 3x.
private struct DSGalleryMenuStrip: View {
    let items: [DSGalleryMenuItem]
    let dark: Bool

    var body: some View {
        let ink: Color = dark ? Color(.sRGB, white: 1, opacity: 0.92) : Color(.sRGB, white: 0, opacity: 0.85)
        let dim: Color = dark ? Color(.sRGB, white: 1, opacity: 0.55) : Color(.sRGB, white: 0, opacity: 0.55)
        let edge: Color = dark ? Color(.sRGB, white: 1, opacity: 0.16) : Color(.sRGB, white: 0, opacity: 0.14)
        let bar: Color = dark ? Color(.sRGB, red: 0.16, green: 0.17, blue: 0.22, opacity: 1)
                              : Color(.sRGB, red: 0.84, green: 0.86, blue: 0.91, opacity: 1)
        let panel: Color = dark ? Color(.sRGB, red: 0.10, green: 0.10, blue: 0.11, opacity: 1)
                                : Color(.sRGB, red: 0.96, green: 0.96, blue: 0.95, opacity: 1)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 13) {
                Text(verbatim: "Finder").font(.system(size: 13, weight: .semibold)).foregroundColor(ink)
                Spacer(minLength: 0)
                ForEach(items) { item in
                    HStack(alignment: .center, spacing: 4) {
                        DSGalleryMenuImage(item: item, magnification: 1, color: ink)
                        if let title = item.title {
                            Text(verbatim: title).font(.system(size: 13)).monospacedDigit().foregroundColor(ink).fixedSize()
                        }
                    }
                }
                Text(verbatim: "14:32").font(.system(size: 13)).monospacedDigit().foregroundColor(ink)
            }
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(bar)
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 14) {
                    ForEach(items.prefix(2)) { DSGalleryMenuTile(item: $0, ink: ink, dim: dim, edge: edge) }
                }
                HStack(alignment: .top, spacing: 14) {
                    ForEach(items.dropFirst(2)) { DSGalleryMenuTile(item: $0, ink: ink, dim: dim, edge: edge) }
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(panel)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// Degraded and extreme states at 2x on the sheet's own surface.
private struct DSGalleryMenuStates: View {
    let items: [DSGalleryMenuItem]
    @DSTheme() private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(items) { item in
                HStack(alignment: .center, spacing: 12) {
                    DSGalleryMenuImage(item: item, magnification: 2, color: palette.color(.ink1))
                        .frame(width: 136, alignment: .leading)
                    VStack(alignment: .leading, spacing: 1) {
                        DSType.text(item.name, .nameSmall, .ink1, in: palette).lineLimit(1)
                        DSType.text(item.note, .tick, .ink3, in: palette).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

/// The real `NSImage` of each variant, as the status item gets it: checks the template flag
/// and the flipped drawing handler, which the bitmaps above do not go through.
private struct DSGalleryMenuNative: View {
    let images: [NSImage]
    @DSTheme() private var palette

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            ForEach(Array(images.enumerated()), id: \.offset) { _, image in
                Image(nsImage: image)
                    .renderingMode(.template)
                    .foregroundColor(palette.color(.ink1))
            }
            Spacer(minLength: 0)
        }
        .frame(height: 22)
    }
}

extension DSGallery {
    /// "34 pt wide"
    private static func widthNote(_ size: CGSize, _ rest: String) -> String {
        "\(String(format: "%g", Double(size.width))) × 22 pt · \(rest)"
    }

    static func menuBarItems() -> [DSGalleryMenuItem] {
        let spark = DSMenuBarSparkline(samples: cpuSeries())
        let bars = DSMenuBarCoreBars(performance: [62, 48, 31, 22], efficiency: [9, 7, 4, 3])
        let dual = DSMenuBarDualLine(cpuPercent: 23, memoryPercent: 71)
        let network = DSMenuBarNetwork(uploadBytesPerSecond: 184 * 1024, downloadBytesPerSecond: 2.4 * sampleMB)
        return [
            DSGalleryMenuItem(name: tr("Sparkline", "CPU 曲线"), note: widthNote(DSMenuBarSparkline.size, "24 samples, 1.3 pt"),
                              size: DSMenuBarSparkline.size, draw: { spark.draw(in: $0) }, title: "23%"),
            DSGalleryMenuItem(name: tr("Core bars", "核心柱"), note: widthNote(bars.size, "4P + 4E, 2.5 pt"),
                              size: bars.size, draw: { bars.draw(in: $0) }),
            DSGalleryMenuItem(name: tr("Dual line", "双行"), note: widthNote(dual.size, "CPU / MEM, 9 pt"),
                              size: dual.size, draw: { dual.draw(in: $0) }),
            DSGalleryMenuItem(name: tr("Network", "网络"), note: widthNote(DSMenuBarNetwork.size, "fixed number field"),
                              size: DSMenuBarNetwork.size, draw: { network.draw(in: $0) }),
        ]
    }

    static func menuBarStates() -> [DSGalleryMenuItem] {
        let gaps = DSMenuBarSparkline(samples: sparse(cpuSeries()))
        let idle = DSMenuBarSparkline(samples: cpuSeries().map { sample -> Double? in sample.map { $0 / 6 } })
        let none = DSMenuBarSparkline(samples: [])
        let twelve = DSMenuBarCoreBars(performance: [88, 76, 64, 52, 41, 33, 27, 100], efficiency: [9, 7, 0, 0.4])
        let sixteen = DSMenuBarCoreBars(performance: [88, 76, 64, 52, 41, 33, 27, 18, 12, 6, 44, 95], efficiency: [9, 7, 4, 3])
        let unsplit = DSMenuBarCoreBars(performance: [], efficiency: [], other: [71, 12, 44, 3, 0, 100])
        let full = DSMenuBarDualLine(cpuPercent: 100, memoryPercent: 100)
        let partial = DSMenuBarDualLine(cpuPercent: 7, memoryPercent: nil)
        let unread = DSMenuBarDualLine(cpuPercent: nil, memoryPercent: nil)
        let bars = DSMenuBarCoreBars(performance: [62, 48, 31, 22], efficiency: [9, 7, 4, 3])
        let dual = DSMenuBarDualLine(cpuPercent: 23, memoryPercent: 71)
        let network = DSMenuBarNetwork(uploadBytesPerSecond: 184 * 1024, downloadBytesPerSecond: 2.4 * sampleMB)
        let slow = DSMenuBarNetwork(uploadBytesPerSecond: 0, downloadBytesPerSecond: 812)
        let fast = DSMenuBarNetwork(uploadBytesPerSecond: 999.4 * sampleMB, downloadBytesPerSecond: 1.26 * sampleGB)
        let half = DSMenuBarNetwork(uploadBytesPerSecond: nil, downloadBytesPerSecond: 15.2 * 1024)
        return [
            DSGalleryMenuItem(name: "sparkline · 34 samples with gaps", note: "the line breaks; an isolated sample is a dot",
                              size: DSMenuBarSparkline.size, draw: { gaps.draw(in: $0) }),
            DSGalleryMenuItem(name: "sparkline · peak 11 %", note: "ceiling 25: an idle Mac still has a shape",
                              size: DSMenuBarSparkline.size, draw: { idle.draw(in: $0) }),
            DSGalleryMenuItem(name: "sparkline · no samples", note: "the baseline only",
                              size: DSMenuBarSparkline.size, draw: { none.draw(in: $0) }),
            DSGalleryMenuItem(name: "core bars · 8P + 4E", note: widthNote(twelve.size, "100 % is 13 pt, 0.4 % is 1 pt, 0 % is track"),
                              size: twelve.size, draw: { twelve.draw(in: $0) }),
            DSGalleryMenuItem(name: "core bars · 12P + 4E", note: widthNote(sixteen.size, "more than 12 cores: 1.5 pt bars"),
                              size: sixteen.size, draw: { sixteen.draw(in: $0) }),
            DSGalleryMenuItem(name: "core bars · 6 cores, no P/E split", note: widthNote(unsplit.size, "one cluster, no extra gap"),
                              size: unsplit.size, draw: { unsplit.draw(in: $0) }),
            DSGalleryMenuItem(name: "dual line · 100 % / 100 %", note: "the widest value fills the field exactly",
                              size: full.size, draw: { full.draw(in: $0) }),
            DSGalleryMenuItem(name: "dual line · memory not read", note: "the row goes; CPU is centred, the width stays",
                              size: partial.size, draw: { partial.draw(in: $0) }),
            DSGalleryMenuItem(name: "dual line · nothing read", note: "no image (displayImage is nil): the icon alone",
                              size: unread.size, draw: { unread.draw(in: $0) }),
            DSGalleryMenuItem(name: "network · 0 B/s up, 812 B/s down", note: "K is the smallest unit: 0.0 K, 0.8 K",
                              size: DSMenuBarNetwork.size, draw: { slow.draw(in: $0) }),
            DSGalleryMenuItem(name: "network · 999.4 MB/s up, 1.26 GB/s down", note: "999 M, 1.3 G: never a fourth character",
                              size: DSMenuBarNetwork.size, draw: { fast.draw(in: $0) }),
            DSGalleryMenuItem(name: "network · upload not read", note: "the row goes; download is centred",
                              size: DSMenuBarNetwork.size, draw: { half.draw(in: $0) }),
            DSGalleryMenuItem(name: "core bars · 4P + 4E at 1x", note: widthNote(bars.size, "3 px bars, 1 px gaps on whole pixels"),
                              size: bars.size, draw: { bars.draw(in: $0) }, renderScale: 1),
            DSGalleryMenuItem(name: "dual line at 1x", note: "9 pt values; 7 pt labels (7.5 pt in zh-Hans), on whole pixels at 1x",
                              size: dual.size, draw: { dual.draw(in: $0) }, renderScale: 1),
            DSGalleryMenuItem(name: "network at 1x", note: "↓ download first, as in the panel",
                              size: DSMenuBarNetwork.size, draw: { network.draw(in: $0) }, renderScale: 1),
        ]
    }

    static func menuBarSheet() -> DSGallerySheet {
        let items = menuBarItems()
        let native: [NSImage] = [
            DSMenuBarSparkline(samples: cpuSeries()).image,
            DSMenuBarCoreBars(performance: [62, 48, 31, 22], efficiency: [9, 7, 4, 3]).image,
            DSMenuBarDualLine(cpuPercent: 23, memoryPercent: 71).image,
            DSMenuBarNetwork(uploadBytesPerSecond: 184 * 1024, downloadBytesPerSecond: 2.4 * sampleMB).image,
        ]
        let content = VStack(alignment: .leading, spacing: 0) {
            DSSection(showsRule: false) {
                DSSectionHeader(tr("Menu bar", "菜单栏"), meta: [.note("template images · 22 pt · 1x in context, 3x below")])
                DSGalleryMenuStrip(items: items, dark: false)
                DSGalleryMenuStrip(items: items, dark: true).padding(.top, 10)
            }
            DSSection {
                DSSectionHeader(tr("States", "状态"), meta: [.note("2x · quantised content")])
                DSGalleryMenuStates(items: menuBarStates())
            }
            DSSection {
                DSSectionHeader("NSImage", meta: [.note("isTemplate · drawing handler · 1x")])
                DSGalleryMenuNative(images: native)
                DSGalleryNote("the four variants through `image`, the way the status item receives them")
            }
        }
        return DSGallerySheet(name: "h-menubar", title: "h · menu bar images", content: AnyView(content))
    }
}
