import SwiftUI

// Gallery sheet c: bars and gauges, with their degraded and abnormal states.

extension DSGallery {
    static let sampleGB = 1_073_741_824.0
    static let sampleMB = 1_048_576.0
    /// Footprints of the sample apps in MB, in rank order.
    static let sampleFootprints: [Double] = [1020, 870, 610, 380, 310, 120, 100, 80]

    static func barsSheet() -> DSGallerySheet {
        let kind = DSComposition(app: 3.59 * sampleGB, compressed: 0.72 * sampleGB, wired: 1.40 * sampleGB,
                                 cached: 1.49 * sampleGB, free: 0.80 * sampleGB, total: 8 * sampleGB)
        let partial = DSComposition(app: 3.59 * sampleGB, wired: 1.40 * sampleGB, free: 0.80 * sampleGB, total: 8 * sampleGB)
        let manyPerformance: [Double] = (0..<16).map { (index: Int) -> Double in Double((index * 37 + 11) % 97) }
        let manyEfficiency: [Double] = (0..<8).map { (index: Int) -> Double in Double((index * 13 + 3) % 23) }
        let content = VStack(alignment: .leading, spacing: 0) {
            DSSection(showsRule: false) {
                DSSectionHeader("CPU", meta: [.note("DSCoreStrip")])
                DSCoreStrip(performance: [62, 48, 31, 22], efficiency: [9, 7, 4, 3])
                DSGalleryNote("4P + 4E · 25 segments of 4 % · last segment partial")
                DSCoreStrip(cores: [71, 12, 44, 3.4, 0.4, 100])
                DSGalleryNote("no P/E split: C1…Cn in two balanced columns")
                DSCoreStrip(performance: [88, 76, 64, 52, 41, 33, 27, 18, 12, 6], efficiency: [9, 7, 4, 3])
                DSGalleryNote("10P + 4E: more than 8 rows in a column, rows shrink to 12 pt")
                DSCoreStrip(performance: manyPerformance, efficiency: manyEfficiency)
                DSGalleryNote("16P + 8E (> 16 cores): one row of cells per cluster, 5 opacity steps, cluster mean")
                DSCoreStrip(performance: [], efficiency: [])
                DSGalleryNote("(no per-core data: nothing above this line)")
            }
            DSSection {
                DSSectionHeader(tr("By kind", "按类型"), meta: [.note(tr("what the kernel says", "内核统计")), .reading(nil, "GB")])
                DSCompositionBar(composition: kind)
                DSGalleryNote("DSCompositionBar · App, Compressed, Wired, Cached, Free on 0…RAM")
                DSCompositionBar(composition: partial)
                DSGalleryNote("compressed and cached not read: segments and legend items disappear")
                DSCompositionBar(composition: kind, showsLegend: false)
                DSGalleryNote("without legend (System tab uses the legend too; this is the bare bar)")
            }
            DSSection {
                DSSectionHeader(tr("By app", "按应用"), meta: [.note(tr("footprint", "占用量")), .reading(nil, "3.77 GB")])
                DSAttributionBar(apps: sampleFootprints, other: 370)
                DSGalleryNote("DSAttributionBar · ranked apps + other, scaled to their sum; keys under segments ≥ 9 pt")
                DSAttributionBar(apps: sampleFootprints, other: 370, highlighted: 2)
                DSGalleryNote("row 3 under the pointer: the other segments drop to 45 %")
                DSAttributionBar(apps: [2400, 300], other: nil)
                DSGalleryNote("two apps, no other bucket")
            }
            DSSection {
                DSSectionHeader(tr("Disk", "磁盘"), meta: [.note("DSFineBar")])
                DSFineBar.disk(usedFraction: 0.743)
                DSGalleryNote(".disk 188 pt · 47 segments")
                DSFineBar.disk(usedFraction: 0.912, width: DSGrid.column)
                DSGalleryNote(".disk 388 pt (no GPU cell) · 97 segments")
                DSFineBar.deviceCharge(percent: 64)
                DSGalleryNote(".deviceCharge 64 %")
                DSFineBar.deviceCharge(percent: 18)
                DSGalleryNote(".deviceCharge 18 % · warn")
                DSFineBar.deviceCharge(percent: 7)
                DSGalleryNote(".deviceCharge 7 % · crit")
            }
            DSSection {
                DSSectionHeader(tr("Battery", "电池"), meta: [.note(".macCharge")])
                HStack(alignment: .top, spacing: 0) {
                    DSReadout(value: "82", unit: "%", size: .power, width: 106)
                    DSFineBar.macCharge(percent: 82).padding(.top, 9)
                }
                HStack(alignment: .top, spacing: 0) {
                    DSReadout(value: "16", unit: "%", size: .power, tone: .warning, width: 106)
                    DSFineBar.macCharge(percent: 16).padding(.top, 9)
                }
                .padding(.top, 8)
                DSGalleryNote("Mac charge 82 % · 16 % warn (number and fill)")
            }
            DSSection {
                DSSectionHeader(tr("Health", "健康"), meta: [.reading(tr("capacity ratio", "容量比"), "89.4%", strong: true)])
                DSTickGauge(percent: 89.4)
                DSGalleryNote("DSTickGauge · 89.4 %")
                DSTickGauge(percent: 74.2)
                DSGalleryNote("below the service threshold: warn fill, label moves right of the tick")
                DSTickGauge(percent: 97, threshold: nil)
                DSGalleryNote("no threshold")
            }
            DSSection {
                DSSectionHeader(tr("Accessories", "配件"), meta: [.note(tr("3 accessories", "3 个配件"))])
                DSAccessoryRow(name: "AirPods", gauges: [
                    DSGaugeReading(key: "L", percent: 80), DSGaugeReading(key: "R", percent: 85), DSGaugeReading(key: "C", percent: 62),
                ])
                DSAccessoryRow(name: tr("Keyboard", "键盘"), gauges: [DSGaugeReading(percent: 100)])
                DSAccessoryRow(name: tr("Mouse", "鼠标"), gauges: [DSGaugeReading(percent: 14)])
                DSAccessoryRow(name: tr("Trackpad", "触控板"), gauges: [DSGaugeReading(percent: 6)])
                DSGalleryNote("DSAccessoryRow + DSMiniGauge · warn at 20 %, crit at 10 %")
            }
        }
        return DSGallerySheet(name: "c-bars", title: "c · bars and gauges", content: AnyView(content))
    }
}
