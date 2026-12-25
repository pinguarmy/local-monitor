import AppKit
import BatteryCore
import SystemCore

/// The harness flags of developer mode's composed menu bar; nothing they set is stored.
extension HarnessOptions {
    /// `--menu-bar-items cpuGraph,memory,network`: the composition for this run (shown with
    /// `--developer-mode on`). Unknown names are dropped, and a second style of a metric.
    var menuBarItems: [MenuBarMetric]? {
        value(after: "--menu-bar-items").flatMap { MenuBarMetric.composition(names: $0.components(separatedBy: ",")) }
    }

    /// `--render-menu-bar <directory>`: the composition drawn from fixed readings as PNGs.
    var menuBarRenderDirectory: String? { value(after: "--render-menu-bar") }
}

/// Fixed readings for `--render-menu-bar`: one row per case, each at the composition's width.
private struct MenuBarRenderRow {
    /// Nil: nothing read yet (placeholders).
    let values: MenuBarValues?
    /// The CPU loads before `values`, for the sparkline.
    let history: [Double]
    let battery: BatterySnapshot

    static func cores(_ load: Double, facts: MachineFacts = .current) -> [CPUCoreStats] {
        var kinds = [CPUCoreKind](repeating: .superCore, count: facts.superCores ?? 0)
        kinds += [CPUCoreKind](repeating: .performance, count: facts.performanceCores ?? 0)
        kinds += [CPUCoreKind](repeating: .efficiency, count: facts.efficiencyCores ?? 0)
        if kinds.isEmpty { kinds = [CPUCoreKind](repeating: .unknown, count: max(1, facts.logicalCores ?? 1)) }
        return kinds.indices.map { index in
            CPUCoreStats(index: index, kind: kinds[index], usagePercent: min(100, load * (0.4 + Double(index % 4) * 0.3)))
        }
    }

    static func wave(_ level: Double, _ swing: Double) -> [Double] {
        (0..<DSMenuBarSparkline.sampleCount).map { max(0, min(100, level + swing * sin(Double($0) / 2.5))) }
    }

    static let all: [MenuBarRenderRow] = [
        MenuBarRenderRow(values: nil, history: [],
                         battery: BatterySnapshot(isPresent: true, percentage: 100, powerSource: "AC Power", isCharging: false)),
        MenuBarRenderRow(values: MenuBarValues(cpu: 3, memory: 7, cores: cores(3), download: 0, upload: 820, gpu: 0),
                         history: wave(4, 2),
                         battery: BatterySnapshot(isPresent: true, percentage: 5, powerSource: "Battery Power", isCharging: false)),
        MenuBarRenderRow(values: MenuBarValues(cpu: 23, memory: 71, cores: cores(23), download: 2_527_000, upload: 188_000,
                                               gpu: 12),
                         history: wave(20, 12),
                         battery: BatterySnapshot(isPresent: true, percentage: 80, powerSource: "AC Power", isCharging: true)),
        MenuBarRenderRow(values: MenuBarValues(cpu: 100, memory: 100, cores: cores(100), download: 1_290_000_000,
                                               upload: 1_047_000_000, gpu: 100),
                         history: wave(80, 25),
                         battery: BatterySnapshot(isPresent: true, percentage: 100, powerSource: "Battery Power", isCharging: false)),
    ]

    func content(_ items: [MenuBarMetric]) -> StatusItemContent {
        var builder = MenuBarReadingBuilder()
        for load in history { _ = builder.reading(metric: .cpuGraph, MenuBarValues(cpu: load)) }
        let readings = values.map { values in items.map { builder.reading(metric: $0, values) } }
        return StatusItemPresentation.composed(items: items, battery: battery, readings: readings)
    }
}

extension AppDelegate {
    /// The end of `UI_STATUS_ITEM` while the menu bar is a composition: what it shows, the
    /// image's width and what VoiceOver says (` items=cpuGraph+memory width=103 value="…"`).
    /// Nothing for one style, so that line is as it was.
    var statusItemSuffix: String {
        guard menuBarItems.count > 1, let button = item?.button else { return "" }
        let value = button.accessibilityValue() as? String ?? ""
        return " items=\(menuBarItems.map { $0.rawValue }.joined(separator: "+")) width=\(Int(button.image?.size.width ?? 0)) value=\"\(value)\""
    }

    /// `--render-menu-bar <directory>`: developer mode's menu bar (`--menu-bar-items`, or the
    /// stored composition) from fixed readings, a row each for nothing read yet, low values,
    /// typical ones and every scale at its top, as menu-bar-light@1x.png, -light@2x, -dark@1x
    /// and -dark@2x. Prints UI_MENU_BAR_WRITTEN per file (`widths` of the rows: one value when
    /// the width holds); quits after them unless `--smoke-test` goes on.
    func renderMenuBarIfRequested() {
        let options = HarnessOptions()
        guard let directory = options.menuBarRenderDirectory else { return }
        let images = StatusItemImageCache()
        let items = menuBar.items
        let rows = MenuBarRenderRow.all.map { images.slots($0.content(items).parts) }
        let widths = rows.map { Int(DSMenuBarComposition.size($0).width) }
        var success = Set(widths).count == 1
        for dark in [false, true] {
            for scale in [1, 2] {
                let name = "menu-bar-\(dark ? "dark" : "light")@\(scale)x.png"
                let path = URL(fileURLWithPath: directory).appendingPathComponent(name).path
                let written = Self.writeMenuBarPNG(rows, dark: dark, scale: CGFloat(scale), to: path)
                success = success && written
                print("UI_MENU_BAR_WRITTEN items=\(items.map { $0.rawValue }.joined(separator: "+")) widths=\(widths.map { String($0) }.joined(separator: ",")) written=\(written) path=\(path)")
            }
        }
        guard !options.smokeTest else { return }
        applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        print("UI_SMOKE_RESULT success=\(success)")
        fflush(stdout)
        exit(success ? 0 : 1)
    }

    /// The rows on a menu bar's colour, the template tinted as the menu bar tints it: black on
    /// light, white on dark.
    private static func writeMenuBarPNG(_ rows: [[DSMenuBarComposition.Slot]], dark: Bool, scale: CGFloat, to path: String) -> Bool {
        let padding: CGFloat = 8
        let spacing: CGFloat = 6
        let width = (rows.map { DSMenuBarComposition.size($0).width }.max() ?? 0) + 2 * padding
        let height = CGFloat(rows.count) * DSMenuBar.height + CGFloat(max(0, rows.count - 1)) * spacing + 2 * padding
        guard let canvas = CGContext(data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8,
                                     bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        canvas.setFillColor(CGColor(gray: dark ? 0.17 : 0.93, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height))
        for (index, slots) in rows.enumerated() {
            let size = DSMenuBarComposition.size(slots)
            guard let template = DSMenuBar.render(size: size, scale: scale, draw: { DSMenuBarComposition.draw(slots, in: $0) }),
                  let layer = CGContext(data: nil, width: template.width, height: template.height, bitsPerComponent: 8,
                                        bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            let bounds = CGRect(x: 0, y: 0, width: template.width, height: template.height)
            layer.draw(template, in: bounds)
            layer.setBlendMode(.sourceIn)
            layer.setFillColor(CGColor(gray: dark ? 1 : 0, alpha: 1))
            layer.fill(bounds)
            guard let tinted = layer.makeImage() else { return false }
            // Rows from the top; a bitmap context's origin is its bottom left.
            let top = padding + CGFloat(index) * (DSMenuBar.height + spacing)
            canvas.draw(tinted, in: CGRect(x: padding * scale, y: (height - top - size.height) * scale,
                                           width: CGFloat(template.width), height: CGFloat(template.height)))
        }
        guard let image = canvas.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }
}
