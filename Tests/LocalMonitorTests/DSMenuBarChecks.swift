import AppKit

private func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.0001) -> Bool {
    abs(a - b) <= tolerance
}

/// What a rendered menu bar bitmap contains: its pixel size, whether any pixel is inked and
/// whether it is a pure template (no colour, only alpha).
private struct BitmapFacts {
    let width: Int
    let height: Int
    let inked: Int
    /// Inked pixels in the upper half of the image.
    let upperInked: Int
    let coloured: Int
    /// Every alpha value that occurs: a drawing on the pixel grid has no edge shades.
    let alphas: Set<UInt8>

    init?(_ image: CGImage?) {
        guard let image, let data = image.dataProvider?.data, let bytes = CFDataGetBytePtr(data) else { return nil }
        width = image.width
        height = image.height
        var inkedPixels = 0
        var upperPixels = 0
        var colouredPixels = 0
        var seen = Set<UInt8>()
        for y in 0..<image.height {
            for x in 0..<image.width {
                let offset = y * image.bytesPerRow + x * 4
                seen.insert(bytes[offset + 3])
                if bytes[offset + 3] > 0 {
                    inkedPixels += 1
                    // Row 0 of a bitmap's memory is the top row of the picture.
                    if y < image.height / 2 { upperPixels += 1 }
                }
                if bytes[offset] != 0 || bytes[offset + 1] != 0 || bytes[offset + 2] != 0 { colouredPixels += 1 }
            }
        }
        inked = inkedPixels
        upperInked = upperPixels
        coloured = colouredPixels
        alphas = seen
    }
}

/// Quantised content, width rules and the template property of the menu bar images.
@MainActor
func runDSMenuBarChecks(_ check: (Bool, String) -> Void) {
    L10n.language = .english
    let kb = 1024.0
    let mb = 1_048_576.0
    let gb = 1_073_741_824.0

    // Sparkline.
    typealias Spark = DSMenuBarSparkline
    check(Spark.size == CGSize(width: 30, height: 22) && Spark.plot == CGSize(width: 30, height: 14), "ds sparkline is 30 x 22 with a 30 x 14 plot")
    check(Spark.level(percent: 0, ceiling: 25) == 0 && Spark.level(percent: 25, ceiling: 25) == 23 && Spark.level(percent: 40, ceiling: 25) == 23, "ds sparkline levels span 0…23")
    check(Spark.level(percent: 12.5, ceiling: 25) == 12 && Spark.level(percent: .nan, ceiling: 25) == 0 && Spark.level(percent: 5, ceiling: 0) == 0, "ds sparkline level rounding")
    check(Spark(samples: [10, nil, 20]).levels == [9, nil, 18], "ds sparkline levels on a 25 % ceiling, gap kept")
    check(Spark(samples: [10, 60]).levels == [2, 14], "ds sparkline ceiling 100 above 50 %")
    let many: [Double?] = (0..<40).map { Double($0) }
    check(Spark(samples: many).levels.count == 24 && Spark(samples: many).levels.first == Spark.level(percent: 16, ceiling: 50), "ds sparkline uses the newest 24")
    check(Spark(samples: [10.0, 20.0]) == Spark(samples: [10.1, 20.05]), "ds sparkline: a change below one level is the same image")
    check(Spark(samples: [10.0, 20.0]) != Spark(samples: [10.0, 22.0]), "ds sparkline: a level change is a new image")
    check(Spark(samples: []).levels.isEmpty && Spark(samples: [nil]).levels == [nil], "ds sparkline without samples")
    check(near(Spark.point(index: 23, count: 24, level: 0).x, 29.25) && near(Spark.point(index: 0, count: 24, level: 0).x, 0.75), "ds sparkline spans the plot")
    check(near(Spark.point(index: 0, count: 1, level: 0).x, 29.25), "ds sparkline short window is right-aligned")
    check(near(Spark.point(index: 0, count: 24, level: 0).y, 16.3) && near(Spark.point(index: 0, count: 24, level: 23).y, 4.8), "ds sparkline level is half a point")
    check(Spark.point(index: 0, count: 24, level: 23).y - 0.65 >= 4 && Spark.point(index: 0, count: 24, level: 0).y + 0.65 <= 17, "ds sparkline stroke stays inside the plot")

    // Core bars.
    typealias Bars = DSMenuBarCoreBars
    check(Bars.height(percent: 0) == 0 && Bars.height(percent: 0.4) == 1 && Bars.height(percent: 100) == 13 && Bars.height(percent: 150) == 13, "ds core bar heights 0…13")
    check(Bars.height(percent: 50) == 7 && Bars.height(percent: 62) == 8 && Bars.height(percent: .nan) == 0 && Bars.height(percent: -5) == 0, "ds core bar height rounding")
    check(Bars.width(clusters: [4, 4]) == 34 && Bars.width(clusters: [8]) == 32 && Bars.width(clusters: [8, 4]) == 50, "ds core bars width for 8 and 12 cores")
    check(Bars.width(clusters: [12, 4]) == 42 && Bars.width(clusters: []) == 0 && Bars.width(clusters: [0, 4]) == Bars.width(clusters: [4]), "ds core bars width: thin bars beyond 12 cores")
    check(Bars.metrics(coreCount: 12).bar == 2.5 && Bars.metrics(coreCount: 13).bar == 1.5, "ds core bar metrics switch after 12 cores")
    check(near(Bars.barX(group: 0, index: 0, clusters: [4, 4]), 0.5) && near(Bars.barX(group: 1, index: 0, clusters: [4, 4]), 18.5), "ds core bars: P/E gap")
    check(Bars.barX(group: 1, index: 3, clusters: [4, 4]) + 2.5 <= Bars.width(clusters: [4, 4]), "ds last core bar is inside the image")
    check(Bars.barX(group: 1, index: 3, clusters: [12, 4]) + 1.5 <= Bars.width(clusters: [12, 4]), "ds last thin bar is inside the image")
    let m2 = Bars(performance: [62, 48, 31, 22], efficiency: [9, 7, 4, 3])
    check(m2.groups == [[8, 6, 4, 3], [1, 1, 1, 1]] && m2.size == CGSize(width: 34, height: 22), "ds core bars content for 4P+4E")
    check(Bars(performance: [62, 48], efficiency: [9]) == Bars(performance: [62.9, 47.6], efficiency: [9.4]), "ds core bars: no whole-point change is the same image")
    check(Bars(performance: [62, 48], efficiency: [9]) != Bars(performance: [70, 48], efficiency: [9]), "ds core bars: a whole point is a new image")
    check(Bars(performance: [], efficiency: [1, 2]).groups.count == 1 && Bars(performance: [], efficiency: [], other: [1, .nan]).groups == [[1, 0]], "ds core bars drop empty clusters, keep every core")
    check(Bars(performance: [1, 99], efficiency: [50]).size == Bars(performance: [80, 3], efficiency: [0]).size, "ds core bars width ignores the loads")
    check(Bars(performance: [], efficiency: []).displayImage == nil && m2.displayImage != nil, "ds no cores: no image")
    // On the pixel grid: 3 px bars and 1 px gaps at 1x, 2.5 pt bars kept at 2x, thin bars never under a pixel.
    let at1x = Bars.pixelBar(x: 0.5, bar: 2.5, pitch: 4, scale: 1)
    let next1x = Bars.pixelBar(x: 4.5, bar: 2.5, pitch: 4, scale: 1)
    check(at1x.x == 0 && at1x.width == 3 && next1x.x == 4 && next1x.width == 3, "ds core bars at 1x: 3 px bars, 1 px gaps")
    let at2x = Bars.pixelBar(x: 0.5, bar: 2.5, pitch: 4, scale: 2)
    check(at2x.x == 0.5 && at2x.width == 2.5, "ds core bars at 2x keep 2.5 pt")
    let thin = Bars.pixelBar(x: 3, bar: 1.5, pitch: 2.5, scale: 1)
    check(thin.x == 3 && thin.width == 1 && Bars.pixelBar(x: 18.5, bar: 2.5, pitch: 4, scale: 1).x == 18, "ds thin core bars at 1x are one pixel")
    check(Bars.pixelBar(x: 1.25, bar: 2.5, pitch: 4, scale: 3).x * 3 == (1.25 * 3).rounded(.down), "ds core bars snap at 3x")
    for scale in [CGFloat(1), 2] {
        if let facts = BitmapFacts(DSMenuBar.render(size: m2.size, scale: scale) { m2.draw(in: $0) }) {
            check(facts.alphas.isSubset(of: [0, 63, 64, 255]), "ds core bars at \(Int(scale))x have no half-covered pixels (\(facts.alphas.sorted()))")
        } else {
            check(false, "ds core bars render at \(Int(scale))x")
        }
    }

    // Dual line.
    typealias Dual = DSMenuBarDualLine
    check(Dual.whole(22.6) == 23 && Dual.whole(nil) == nil && Dual.whole(140) == 100 && Dual.whole(-3) == 0 && Dual.whole(.nan) == nil, "ds dual line whole percent")
    check(Dual(cpuPercent: 22.6, memoryPercent: 70.5) == Dual(cpuPercent: 23.4, memoryPercent: 71.4), "ds dual line: same whole percent is the same image")
    check(Dual(cpuPercent: 22.6, memoryPercent: 70.5) != Dual(cpuPercent: 23.6, memoryPercent: 70.5), "ds dual line: a whole percent is a new image")
    let dual = Dual(cpuPercent: 23, memoryPercent: 71)
    check(dual.cpuLabel == "CPU" && dual.memoryLabel == "MEM", "ds dual line labels")
    check(Dual(cpuPercent: 100, memoryPercent: 100).size == Dual(cpuPercent: 0, memoryPercent: nil).size && dual.size.height == 22, "ds dual line width ignores the readings")
    check(dual.size.width == dual.size.width.rounded() && dual.size.width >= 36 && dual.size.width <= 50, "ds dual line width is whole points near the specified 43 (\(dual.size.width))")
    let valueFont = DSMenuBar.valueFont()
    var widest: CGFloat = 0
    for value in 0...100 { widest = max(widest, DSMenuBar.textWidth("\(value)%", font: valueFont)) }
    check(widest <= Dual.valueFieldWidth() + 0.01, "ds every percentage fits the value field")
    check(near(DSMenuBar.textWidth("111%", font: valueFont), DSMenuBar.textWidth("888%", font: valueFont)), "ds value digits are all one width")
    let labelWidth = max(DSMenuBar.textWidth("CPU", font: DSMenuBar.labelFont(for: "CPU")), DSMenuBar.textWidth("MEM", font: DSMenuBar.labelFont(for: "MEM")))
    check(labelWidth + Dual.labelGap + Dual.valueFieldWidth() <= dual.size.width, "ds dual line label and value never touch")
    check(DSMenuBar.labelFont(for: "MEM").pointSize == 7 && DSMenuBar.labelFont(for: "内存").pointSize == 7.5, "ds label font: Latin 7 pt, Chinese 7.5 pt")
    check(DSMenuBar.labelFont(forLabels: ["CPU", "内存"]).pointSize == 7.5 && DSMenuBar.labelFont(forLabels: ["CPU", "MEM"]).pointSize == 7
          && DSMenuBar.labelSize(forLabels: ["CPU", "内存"]) == 7.5, "ds stacked labels share one size")
    // A missing reading removes its row; the row left is centred; nothing left, no image.
    check(DSMenuBar.baselines(rowCount: 2) == [9, 19] && DSMenuBar.baselines(rowCount: 1) == [14] && DSMenuBar.baselines(rowCount: 0).isEmpty,
          "ds menu bar row baselines: two rows, one centred")
    check((DSMenuBar.baselines(rowCount: 2) + DSMenuBar.baselines(rowCount: 1)).allSatisfy { $0 == $0.rounded() },
          "ds menu bar baselines are whole points (on the pixel grid at 1x)")
    if let probe = CGContext(data: nil, width: 40, height: 22, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) {
        probe.translateBy(x: 0, y: 22)
        probe.scaleBy(x: 1, y: -1)
        let aligned = DSMenuBar.pixelAligned(CGPoint(x: 17.38, y: 9), in: probe)
        check(aligned == CGPoint(x: 17, y: 9), "ds menu bar text origin snaps to the 1x pixel grid (\(aligned))")
        probe.scaleBy(x: 2, y: 2)
        let aligned2 = DSMenuBar.pixelAligned(CGPoint(x: 8.69, y: 4.5), in: probe)
        check(abs(aligned2.x - 8.5) < 0.001 && abs(aligned2.y - 4.5) < 0.001, "ds menu bar text origin snaps to the 2x pixel grid (\(aligned2))")
    }
    check(dual.rows == [Dual.Row(label: "CPU", value: 23), Dual.Row(label: "MEM", value: 71)], "ds dual line rows")
    check(Dual(cpuPercent: 50, memoryPercent: nil).rows == [Dual.Row(label: "CPU", value: 50)]
          && Dual(cpuPercent: nil, memoryPercent: 40).rows == [Dual.Row(label: "MEM", value: 40)], "ds dual line drops a row without its reading")
    check(Dual(cpuPercent: nil, memoryPercent: nil).rows.isEmpty && Dual(cpuPercent: nil, memoryPercent: nil).displayImage == nil
          && dual.displayImage != nil, "ds dual line without readings has no image")
    L10n.language = .simplifiedChinese
    let zhDual = Dual(cpuPercent: 23, memoryPercent: 71)
    check(zhDual.memoryLabel == "内存" && zhDual != dual, "ds zh dual line label is part of the content")
    check(DSMenuBar.textWidth("内存", font: DSMenuBar.labelFont(forLabels: [zhDual.cpuLabel, zhDual.memoryLabel])) + Dual.labelGap + Dual.valueFieldWidth() <= zhDual.size.width, "ds zh dual line fits its width")
    L10n.language = .english

    // Network.
    typealias Net = DSMenuBarNetwork
    check(Net.rate(0)?.text == "0.0 K" && Net.rate(812)?.text == "0.8 K" && Net.rate(184 * kb)?.text == "184 K" && Net.rate(2.4 * mb)?.text == "2.4 M", "ds network rate text")
    check(Net.rate(9.94 * kb)?.number == "9.9" && Net.rate(9.96 * kb)?.number == "10" && Net.rate(15.2 * kb)?.number == "15", "ds network rate: one decimal below 10")
    check(Net.rate(999.4 * kb)?.text == "999 K" && Net.rate(999.6 * kb)?.text == "1.0 M" && Net.rate(1.26 * gb)?.text == "1.3 G", "ds network rate steps up before a fourth character")
    check(Net.rate(nil) == nil && Net.rate(.nan) == nil && Net.rate(-1) == nil, "ds network rate without a reading")
    var longest = 0
    var widestNumber: CGFloat = 0
    var value = 1.0
    while value < 1e15 {
        if let rate = Net.rate(value) {
            longest = max(longest, rate.number.count)
            widestNumber = max(widestNumber, DSMenuBar.textWidth(rate.number, font: valueFont))
        }
        value *= 1.37
    }
    check(longest == 3, "ds network number is never longer than three characters")
    check(widestNumber <= Net.numberFieldWidth() + 0.01, "ds every network number fits its field")
    check(Net.size.height == 22 && Net.size.width == Net.size.width.rounded() && Net.size.width >= 32 && Net.size.width <= 46, "ds network width is whole points near the specified 40 (\(Net.size.width))")
    check(Net.arrow.width + Net.arrowGap + Net.numberFieldWidth() + Net.unitGap + Net.unitFieldWidth() <= Net.size.width, "ds network row fits its width")
    check(Net(uploadBytesPerSecond: 184.2 * kb, downloadBytesPerSecond: 2.41 * mb) == Net(uploadBytesPerSecond: 184.4 * kb, downloadBytesPerSecond: 2.44 * mb),
          "ds network: the same printed rates are the same image")
    check(Net(uploadBytesPerSecond: 184 * kb, downloadBytesPerSecond: 2.4 * mb) != Net(uploadBytesPerSecond: 185 * kb, downloadBytesPerSecond: 2.4 * mb),
          "ds network: a printed digit is a new image")
    check(Net(uploadBytesPerSecond: nil, downloadBytesPerSecond: 5).upload == nil, "ds network keeps a missing rate missing")
    check(Net(uploadBytesPerSecond: 184 * kb, downloadBytesPerSecond: 2.4 * mb).rows.map { $0.isUpload } == [false, true],
          "ds network: download on the first row, as in the panel")
    check(Net(uploadBytesPerSecond: nil, downloadBytesPerSecond: 5 * kb).rows.map { $0.rate.text } == ["5.0 K"]
          && Net(uploadBytesPerSecond: 5 * kb, downloadBytesPerSecond: nil).rows.map { $0.isUpload } == [true], "ds network drops a row without its rate")
    check(Net(uploadBytesPerSecond: nil, downloadBytesPerSecond: nil).displayImage == nil, "ds network without rates has no image")

    // Bitmaps: 22 pt tall at the requested scale, alpha only.
    let spark = Spark(samples: [5, 12, 9, 22, 18])
    let rendered: [(String, CGSize, CGImage?)] = [
        ("sparkline", Spark.size, DSMenuBar.render(size: Spark.size, scale: 2) { spark.draw(in: $0) }),
        ("core bars", m2.size, DSMenuBar.render(size: m2.size, scale: 2) { m2.draw(in: $0) }),
        ("dual line", dual.size, DSMenuBar.render(size: dual.size, scale: 2) { dual.draw(in: $0) }),
        ("network", Net.size, DSMenuBar.render(size: Net.size, scale: 2) {
            Net(uploadBytesPerSecond: 184 * kb, downloadBytesPerSecond: 2.4 * mb).draw(in: $0)
        }),
    ]
    for (name, size, image) in rendered {
        guard let facts = BitmapFacts(image) else {
            check(false, "ds \(name) renders a bitmap")
            continue
        }
        check(facts.width == Int(size.width * 2) && facts.height == 44, "ds \(name) bitmap is 2x of \(size.width) x 22")
        check(facts.inked > 0, "ds \(name) draws something")
        check(facts.coloured == 0, "ds \(name) is alpha only")
    }
    let emptySpark = Spark(samples: [])
    if let facts = BitmapFacts(DSMenuBar.render(size: Spark.size, scale: 1) { emptySpark.draw(in: $0) }) {
        check(facts.width == 30 && facts.height == 22 && facts.inked == 30, "ds empty sparkline is its baseline alone (30 px at 1x)")
    } else {
        check(false, "ds empty sparkline renders")
    }
    // Orientation: the sparkline's baseline (y 17) is in the lower half of the bitmap.
    if let facts = BitmapFacts(DSMenuBar.render(size: Spark.size, scale: 1) { emptySpark.draw(in: $0) }) {
        check(facts.upperInked == 0, "ds the drawing is not upside down")
    }
    // A single row is centred: ink in both halves, little of it far from the middle.
    let single = Dual(cpuPercent: 50, memoryPercent: nil)
    if let facts = BitmapFacts(DSMenuBar.render(size: single.size, scale: 1) { single.draw(in: $0) }) {
        check(facts.upperInked > 0 && facts.inked - facts.upperInked > 0, "ds a single dual-line row sits across the middle")
    } else {
        check(false, "ds dual line renders with a missing value")
    }
    check(DSMenuBar.render(size: .zero, scale: 2) { _ in } == nil, "ds an empty size renders nothing")

    let image = m2.image
    check(image.isTemplate && image.size == m2.size, "ds core bars image is a template of the right size")
    check(spark.image.isTemplate && dual.image.isTemplate && Net(uploadBytesPerSecond: 1, downloadBytesPerSecond: 1).image.isTemplate, "ds every variant is a template image")
}
