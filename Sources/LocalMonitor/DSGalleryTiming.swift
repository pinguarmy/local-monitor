import AppKit
import SwiftUI

// `--render-gallery <dir> --gallery-timing`: a throwaway measurement of what one draw of each
// instrument costs. Every instrument is rendered offscreen 200 times at 2x with data that
// changes on every draw (so nothing is skipped as unchanged), and the mean is printed as
// `UI_GALLERY_TIMING name=<component> ms_per_draw=<x>`.
//
// A view draw goes through `ImageRenderer`, which also builds the view, lays it out and
// allocates the bitmap; the `baseline-empty` line is that overhead for an empty view of the
// same size, so an instrument's own cost is roughly its line minus the baseline.
//
// Lines ending in `-live` measure a 2 s tick instead of a first open: one NSHostingView is
// kept, its root view is replaced with the next sample's data, and it is laid out and drawn
// into a reused bitmap (`cacheDisplay`), so SwiftUI updates the existing views the way the
// panel does. The `-live` bitmaps are at the host's offscreen scale (1x).

extension DSGallery {
    static func runTiming(iterations: Int = 200) {
        let warmUp = 3
        let total = iterations + warmUp

        func time(_ name: String, _ body: (Int) -> Void) {
            for index in 0..<warmUp { body(index) }
            let start = DispatchTime.now().uptimeNanoseconds
            for index in warmUp..<total {
                autoreleasepool { body(index) }
            }
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000 / Double(iterations)
            print("UI_GALLERY_TIMING name=\(name) ms_per_draw=\(String(format: "%.3f", elapsed))")
        }

        func view<Content: View>(_ name: String, _ make: @escaping (Int) -> Content) {
            time(name) { index in
                let renderer = ImageRenderer(content: make(index).environment(\.colorScheme, .dark))
                renderer.scale = 2
                _ = renderer.cgImage
            }
        }

        // The data is prepared first so the loops time drawing, not the sample generators.
        let cpu: [[Double?]] = (0..<total).map { cpuSeries(shift: $0) }
        let memory: [[Double?]] = (0..<total).map { memorySeries(shift: $0) }
        let down: [[Double?]] = (0..<total).map { downloadSeries(shift: $0) }
        let up: [[Double?]] = (0..<total).map { uploadSeries(shift: $0) }
        let gpu: [[Double?]] = (0..<total).map { gpuSeries(shift: $0) }
        let battery: [[Double?]] = (0..<total).map { batterySeries(shift: $0) }
        let performance: [[[Double?]]] = (0..<total).map { performanceRows(shift: $0) }
        let efficiency: [[[Double?]]] = (0..<total).map { efficiencyRows(shift: $0) }
        let memoryScale = DSScopeScale.memory(totalBytes: 8 * sampleGB)
        func last(_ series: [Double?]) -> Double { (series.last ?? nil) ?? 0 }

        func live<Content: View>(_ name: String, size: CGSize, _ make: @escaping (Int) -> Content) {
            let host = NSHostingView(rootView: make(0).environment(\.colorScheme, .dark))
            host.frame = CGRect(origin: .zero, size: size)
            host.layoutSubtreeIfNeeded()
            guard let bitmap = host.bitmapImageRepForCachingDisplay(in: host.bounds) else {
                print("UI_GALLERY_TIMING name=\(name) ms_per_draw=unavailable")
                return
            }
            time(name) { index in
                host.rootView = make(index).environment(\.colorScheme, .dark)
                host.layoutSubtreeIfNeeded()
                host.cacheDisplay(in: host.bounds, to: bitmap)
            }
        }

        // Process table and treemap data: every app's CPU and memory change on every tick.
        let apps = sampleApps()
        func appsAt(_ index: Int) -> [DSProcessApp] {
            let wobble = Double(index % 17) / 100
            return apps.enumerated().map { position, app in
                var next = app
                next.cpuPercent = app.cpuPercent.map { $0 * (1 + wobble) + Double(position % 3) / 10 }
                next.memoryBytes = app.memoryBytes.map { $0 * (1 + wobble / 4) }
                return next
            }
        }
        let shortState = DSProcessListState()
        var longState = DSProcessListState()
        longState.showsMore = true
        longState.expanded = ["chrome", "xcode"]
        let shortTables = (0..<total).map { DSProcessList.content(apps: appsAt($0), state: shortState) }
        let longTables = (0..<total).map { DSProcessList.content(apps: appsAt($0), state: longState) }
        let maps: [[DSTreemapItem]] = (0..<total).map { index in
            let table = shortTables[index]
            var items = table.rows.filter { $0.kind == .app }.map { DSTreemapItem(id: $0.id, name: $0.name, bytes: $0.memoryBytes ?? 0) }
            if let other = table.otherBytes {
                items.append(DSTreemapItem(id: DSProcessList.otherID, name: DSStrings.treemapOther, bytes: other, isOther: true))
            }
            return items
        }
        let mapIDs = maps[0].map { $0.id }
        let mapSize = CGSize(width: DSGrid.column, height: 280)
        func tiles(_ index: Int) -> [DSTile] {
            [DSTile(label: "Thermal", value: .ladder(.thermal(level: 1 + index % 2), word: "Nominal")),
             DSTile(label: "SoC", value: .number(String(format: "%.1f", 40 + Double(index % 30) / 3), unit: "°C")),
             DSTile(label: "SSD", value: .number(String(format: "%.0f", 30 + Double(index % 20)), unit: "°C")),
             DSTile(label: "Low Power", value: .word(index % 2 == 0 ? "Off" : "On")),
             DSTile(label: "Uptime", value: .number("\(index % 99)d \(index % 24)h"))]
        }
        func lastRow(_ rows: [[Double?]]) -> [Double] { rows.map { last($0) } }

        view("baseline-empty") { _ in Color.clear.frame(width: 296, height: 62) }
        view("scope-system") { DSScopeTrace(samples: cpu[$0]) }
        view("scope-memory") { DSScopeTrace(samples: memory[$0], scale: memoryScale, size: .memory) }
        view("mirror-chart") { DSMirrorChart(download: down[$0], upload: up[$0]) }
        view("rate-readout") { DSRateReadout(download: last(down[$0]), upload: last(up[$0])) }
        view("dot-matrix") { DSDotMatrix(samples: gpu[$0]) }
        view("heat-strip") { DSHeatStrip(performance: performance[$0], efficiency: efficiency[$0]) }
        view("signed-history") { DSSignedHistory(samples: battery[$0]) }
        view("power-flow") { index in
            DSPowerFlow(adapterMaxWatts: 67, systemWatts: 10 + Double(index % 90) / 10,
                        batteryWatts: 18 - Double(index % 70) / 10, onBattery: false)
        }
        view("crosshair-overlay") { index in
            DSChartCrosshair.scope(samples: cpu[0], hovered: index % 60, onHover: { _ in })
        }
        view("core-strip") { DSCoreStrip(performance: lastRow(performance[$0]), efficiency: lastRow(efficiency[$0])) }
        view("composition-bar") { index in
            DSCompositionBar(composition: DSComposition(app: (3 + Double(index % 20) / 20) * sampleGB, compressed: 0.72 * sampleGB,
                                                        wired: 1.4 * sampleGB, cached: 1.49 * sampleGB,
                                                        free: (1.39 - Double(index % 20) / 20) * sampleGB, total: 8 * sampleGB))
        }
        view("fine-bar-disk") { DSFineBar.disk(usedFraction: 0.5 + Double($0 % 40) / 100) }
        view("process-table-8") { DSProcessTable(content: shortTables[$0], sort: shortState.sort).frame(width: DSGrid.column) }
        view("process-table-20+2expanded") { DSProcessTable(content: longTables[$0], sort: longState.sort).frame(width: DSGrid.column) }
        view("treemap") { DSTreemap(items: maps[$0], size: mapSize) }
        view("tile-row-5") { DSTileRow(tiles: tiles($0)).frame(width: DSGrid.column) }
        live("process-table-8-live", size: CGSize(width: DSGrid.column, height: 260)) { index in
            DSProcessTable(content: shortTables[index], sort: shortState.sort).frame(width: DSGrid.column)
        }
        live("process-table-20+2expanded-live", size: CGSize(width: DSGrid.column, height: 760)) { index in
            DSProcessTable(content: longTables[index], sort: longState.sort).frame(width: DSGrid.column)
        }
        live("treemap-live", size: mapSize) { DSTreemap(items: maps[$0], size: mapSize).equatable() }
        // Only the hovered cell changes: the map must not be redrawn, only its outline.
        live("treemap-hover-live", size: mapSize) { index in
            DSTreemap(items: maps[0], size: mapSize, hoveredID: mapIDs[index % mapIDs.count]).equatable()
        }
        live("tile-row-5-live", size: CGSize(width: DSGrid.column, height: 120)) { DSTileRow(tiles: tiles($0)).equatable() }
        live("page-ten-instruments-live", size: CGSize(width: DSGrid.panelWidth, height: 640)) { index in
            VStack(alignment: .leading, spacing: 8) {
                DSScopeTrace(samples: cpu[index])
                DSCoreStrip(performance: lastRow(performance[index]), efficiency: lastRow(efficiency[index]))
                DSHeatStrip(performance: performance[index], efficiency: efficiency[index])
                DSScopeTrace(samples: memory[index], scale: memoryScale, size: .memory)
                DSRateReadout(download: last(down[index]), upload: last(up[index]))
                DSMirrorChart(download: down[index], upload: up[index])
                DSDotMatrix(samples: gpu[index])
                DSFineBar.disk(usedFraction: 0.5 + Double(index % 40) / 100)
                DSSignedHistory(samples: battery[index])
            }
        }
        // What one 2 s tick of the System tab redraws, as one view: ten instruments.
        view("page-ten-instruments") { index in
            VStack(alignment: .leading, spacing: 8) {
                DSScopeTrace(samples: cpu[index])
                DSCoreStrip(performance: lastRow(performance[index]), efficiency: lastRow(efficiency[index]))
                DSHeatStrip(performance: performance[index], efficiency: efficiency[index])
                DSScopeTrace(samples: memory[index], scale: memoryScale, size: .memory)
                DSCompositionBar(composition: DSComposition(app: (3 + Double(index % 20) / 20) * sampleGB, compressed: 0.72 * sampleGB,
                                                            wired: 1.4 * sampleGB, cached: 1.49 * sampleGB,
                                                            free: (1.39 - Double(index % 20) / 20) * sampleGB, total: 8 * sampleGB))
                DSRateReadout(download: last(down[index]), upload: last(up[index]))
                DSMirrorChart(download: down[index], upload: up[index])
                DSDotMatrix(samples: gpu[index])
                DSFineBar.disk(usedFraction: 0.5 + Double(index % 40) / 100)
                DSSignedHistory(samples: battery[index])
            }
        }

        // Menu bar images: the pure drawing into a 2x bitmap, the cost of one regeneration.
        time("menubar-sparkline") { index in
            let content = DSMenuBarSparkline(samples: cpu[index])
            _ = DSMenuBar.render(size: DSMenuBarSparkline.size, scale: 2) { content.draw(in: $0) }
        }
        time("menubar-core-bars") { index in
            let content = DSMenuBarCoreBars(performance: lastRow(performance[index]), efficiency: lastRow(efficiency[index]))
            _ = DSMenuBar.render(size: content.size, scale: 2) { content.draw(in: $0) }
        }
        time("menubar-dual-line") { index in
            let content = DSMenuBarDualLine(cpuPercent: Double(index % 101), memoryPercent: Double((index * 7) % 101))
            _ = DSMenuBar.render(size: content.size, scale: 2) { content.draw(in: $0) }
        }
        time("menubar-network") { index in
            let content = DSMenuBarNetwork(uploadBytesPerSecond: last(up[index]), downloadBytesPerSecond: last(down[index]))
            _ = DSMenuBar.render(size: DSMenuBarNetwork.size, scale: 2) { content.draw(in: $0) }
        }
        print("UI_GALLERY_TIMING_DONE iterations=\(iterations)")
        fflush(stdout)
    }
}
