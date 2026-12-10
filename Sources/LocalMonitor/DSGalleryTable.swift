import SwiftUI

// Gallery sheets d and e: the process table in its states, and the treemap.

extension DSGallery {
    /// The apps of the mockup, then twenty-one small ones that end up in "Other apps".
    static func sampleApps() -> [DSProcessApp] {
        let chrome = [
            DSProcessGroup(id: "renderer", name: tr("Renderer", "渲染进程"), count: 12, cpuPercent: 31.0, memoryBytes: 612 * sampleMB),
            DSProcessGroup(id: "gpu", name: "GPU Helper", cpuPercent: 5.9, memoryBytes: 148 * sampleMB),
            DSProcessGroup(id: "main", name: tr("Google Chrome (main)", "Google Chrome（主进程）"), cpuPercent: 1.5, memoryBytes: 131 * sampleMB),
            DSProcessGroup(id: "network", name: "Network Service", cpuPercent: 0.1, memoryBytes: 60 * sampleMB),
            DSProcessGroup(id: "storage", name: "Storage Service", cpuPercent: 0.1, memoryBytes: 40 * sampleMB),
            DSProcessGroup(id: "audio", name: "Audio Service", cpuPercent: 0.0, memoryBytes: 20 * sampleMB),
            DSProcessGroup(id: "crashpad", name: "Crashpad", cpuPercent: 0.0, memoryBytes: 9 * sampleMB),
        ]
        let xcode = [
            DSProcessGroup(id: "main", name: "Xcode", cpuPercent: 12.1, memoryBytes: 540 * sampleMB),
            DSProcessGroup(id: "swift", name: "swift-frontend", count: 4, cpuPercent: 71.0, memoryBytes: 250 * sampleMB),
            DSProcessGroup(id: "sourcekit", name: "SourceKitService", cpuPercent: 1.2, memoryBytes: 80 * sampleMB),
        ]
        func helper(_ name: String) -> [DSProcessGroup] {
            [DSProcessGroup(id: "main", name: name, memoryBytes: 10 * sampleMB)]
        }
        var apps = [
            DSProcessApp(id: "chrome", name: "Google Chrome", processCount: 18, cpuPercent: 38.6, memoryBytes: 1.02 * sampleGB, groups: chrome),
            DSProcessApp(id: "xcode", name: "Xcode", processCount: 7, cpuPercent: 84.3, memoryBytes: 870 * sampleMB, groups: xcode),
            DSProcessApp(id: "safari", name: tr("Safari", "Safari 浏览器"), processCount: 11, cpuPercent: 9.2, memoryBytes: 610 * sampleMB, groups: helper("Safari")),
            DSProcessApp(id: "wechat", name: tr("WeChat", "微信"), processCount: 4, cpuPercent: 2.1, memoryBytes: 380 * sampleMB, groups: helper("WeChat")),
            DSProcessApp(id: "slack", name: "Slack", processCount: 5, cpuPercent: 3.0, memoryBytes: 310 * sampleMB, groups: helper("Slack")),
            DSProcessApp(id: "terminal", name: tr("Terminal", "终端"), processCount: 3, cpuPercent: 1.4, memoryBytes: 120 * sampleMB, groups: helper("Terminal")),
            DSProcessApp(id: "finder", name: tr("Finder", "访达"), processCount: 1, cpuPercent: 0.4, memoryBytes: 100 * sampleMB),
            DSProcessApp(id: "music", name: tr("Music", "音乐"), processCount: 2, cpuPercent: 0.0, memoryBytes: 80 * sampleMB, groups: helper("Music")),
        ]
        let small = ["Notes", "Mail", "Calendar", "Preview", "Activity Monitor", "Messages", "Maps", "Photos", "Reminders",
                     "TextEdit", "Shortcuts", "Weather", "Stocks", "Books", "Podcasts", "Contacts", "Dictionary", "Font Book",
                     "Console", "Keychain Access", "System Settings"]
        for (index, name) in small.enumerated() {
            let megabytes = Double(34 - index) * 0.72
            apps.append(DSProcessApp(id: "small.\(index)", name: name, processCount: index % 5 == 0 ? 3 : 1,
                                     cpuPercent: index < 6 ? 0.7 : 0.025, memoryBytes: megabytes * sampleMB))
        }
        return apps
    }

    static func tableSheet() -> DSGallerySheet {
        let apps = sampleApps()
        let collapsed = DSProcessListState()
        var expanded = DSProcessListState()
        expanded.toggle("chrome")
        var byCPU = DSProcessListState()
        byCPU.clickHeader(.cpu, apps: apps)
        var more = DSProcessListState()
        more.toggle(DSProcessList.otherID)
        more.sort = DSProcessSort(key: .memory, ascending: true)
        let content = VStack(alignment: .leading, spacing: 0) {
            DSSection(showsRule: false, topPadding: 6, bottomPadding: 8) {
                DSProcessTable(content: DSProcessList.content(apps: apps, state: collapsed, unreadableCount: 328), sort: collapsed.sort)
                DSGalleryNote("DSProcessTable · collapsed, sorted by memory · 328 processes unreadable")
            }
            DSSection(topPadding: 6, bottomPadding: 8) {
                DSProcessTable(content: DSProcessList.content(apps: apps, state: expanded), sort: expanded.sort, hoveredID: "safari")
                DSGalleryNote("Google Chrome expanded (3 largest groups + n more) · pointer over row 03 · every process read")
            }
            DSSection(topPadding: 6, bottomPadding: 8) {
                DSProcessTable(content: DSProcessList.content(apps: Array(apps.prefix(8)), state: byCPU), sort: byCPU.sort)
                DSGalleryNote("sorted by CPU (25 % of a core or more is emphasised) · eight apps only: no \"Other apps\" row")
            }
            DSSection(topPadding: 6, bottomPadding: 8) {
                DSProcessTable(content: DSProcessList.content(apps: Array(apps.prefix(11)), state: more), sort: more.sort)
                DSGalleryNote("\"Other apps\" opened on eleven apps, smallest first: the bucket row stays as the way back")
            }
        }
        return DSGallerySheet(name: "d-table", title: "d · process table", content: AnyView(content))
    }

    static func treemapSheet() -> DSGallerySheet {
        let apps = sampleApps()
        let table = DSProcessList.content(apps: apps, state: DSProcessListState())
        var items: [DSTreemapItem] = []
        for row in table.rows where row.kind == .app {
            items.append(DSTreemapItem(id: row.id, name: row.name, bytes: row.memoryBytes ?? 0))
        }
        if let other = table.otherBytes {
            items.append(DSTreemapItem(id: DSProcessList.otherID, name: DSStrings.treemapOther, bytes: other, isOther: true))
        }
        let many: [DSTreemapItem] = apps.map { DSTreemapItem(id: $0.id, name: $0.name, bytes: $0.memoryBytes ?? 0) }
        let single = [DSTreemapItem(id: "only", name: "Final Cut Pro", bytes: 6.4 * sampleGB)]
        let pair = [
            DSTreemapItem(id: "a", name: "Visual Studio Code", bytes: 2.1 * sampleGB),
            DSTreemapItem(id: "b", name: "Docker Desktop", bytes: 1.9 * sampleGB),
            DSTreemapItem(id: "c", name: tr("Notes", "备忘录"), bytes: 60 * sampleMB),
            DSTreemapItem(id: "d", name: "bad", bytes: .nan),
            DSTreemapItem(id: "e", name: "zero", bytes: 0),
        ]
        let content = VStack(alignment: .leading, spacing: 0) {
            DSSection(showsRule: false) {
                DSSectionHeader(tr("By app", "按应用"), meta: [.note(tr("area = footprint", "面积 = 占用量")), .reading(nil, "3.77 GB")]) {
                    DSViewToggle(labels: [DSStrings.viewList, DSStrings.viewMap], selection: 1, onSelect: { _ in })
                }
                DSTreemap(items: items, size: CGSize(width: DSGrid.column, height: 280), hoveredID: "safari")
                DSGalleryNote("DSTreemap 388 × 280 · eight apps + other (last, bottom-right) · four tint steps by rank · pointer over Safari")
            }
            DSSection {
                DSTreemap(items: many, size: CGSize(width: DSGrid.column, height: 170))
                DSGalleryNote("29 apps without a bucket: whole name, else \"Name…\" (4+ characters), else the rank key, else blank under 12 × 14")
            }
            DSSection {
                HStack(alignment: .top, spacing: DSGrid.gutter) {
                    DSTreemap(items: single, size: CGSize(width: DSGrid.halfColumn, height: 80))
                    DSTreemap(items: pair, size: CGSize(width: DSGrid.halfColumn, height: 80))
                }
                DSGalleryNote("one item fills the map · two large + one small; a NaN and a zero are dropped")
                HStack(alignment: .top, spacing: DSGrid.gutter) {
                    DSTreemap(items: [
                        DSTreemapItem(id: "o", name: DSStrings.treemapOther, bytes: 1.4 * sampleGB, isOther: true),
                        DSTreemapItem(id: "a", name: "Microsoft Teams", bytes: 1.2 * sampleGB),
                        DSTreemapItem(id: "b", name: "Google Chrome Helper", bytes: 0.7 * sampleGB),
                        DSTreemapItem(id: "c", name: "Terminal", bytes: 120 * sampleMB),
                        DSTreemapItem(id: "d", name: "Finder", bytes: 100 * sampleMB),
                    ], size: CGSize(width: DSGrid.halfColumn, height: 80))
                    DSTreemap(items: (1...12).map { DSTreemapItem(id: "k\($0)", name: "Application \($0)", bytes: Double(13 - $0) * 90 * sampleMB) },
                              size: CGSize(width: DSGrid.halfColumn, height: 80))
                }
                DSGalleryNote("the largest is \"Other\": still laid out last · twelve small apps: truncated names and keys")
                DSTreemap(items: [], size: CGSize(width: DSGrid.column, height: 80))
                DSGalleryNote("(no items: nothing above this line)")
            }
        }
        return DSGallerySheet(name: "e-treemap", title: "e · treemap", content: AnyView(content))
    }
}
