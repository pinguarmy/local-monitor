import Foundation

// Strings of developer mode and the custom layout. Same contract as the rest of `L10n`: both
// languages or it does not compile.
extension L10n {
    // MARK: ⋯ menu

    static var developerMode: String { tr(en: "Developer Mode", zh: "开发者模式") }
    static var editLayout: String { tr(en: "Edit Layout", zh: "编辑布局") }
    static var openInWindow: String { tr(en: "Open in Window", zh: "在窗口中打开") }
    static var copyLayout: String { tr(en: "Copy Layout", zh: "拷贝布局") }
    static var pasteLayout: String { tr(en: "Paste Layout", zh: "粘贴布局") }
    static var resetLayout: String { tr(en: "Reset Layout", zh: "重置布局") }

    // MARK: Footer notes

    static var editingLayout: String { tr(en: "editing · ⌘E done", zh: "编辑中 · ⌘E 完成") }
    static var layoutCopied: String { tr(en: "layout copied", zh: "已拷贝布局") }
    static var layoutPasted: String { tr(en: "layout pasted", zh: "已粘贴布局") }
    static var notALayout: String { tr(en: "not a layout · nothing changed", zh: "不是布局 · 未作更改") }
    /// "reads system·battery": what the visible tab's blocks read.
    static func reads(_ sources: [String]) -> String {
        tr(en: "reads ", zh: "读取 ") + sources.joined(separator: "·")
    }
    /// "reads 3 sources": the same where the names do not fit.
    static func reads(count: Int) -> String {
        tr(en: "reads \(count) sources", zh: "读取 \(count) 类数据")
    }
    static func readSource(_ source: SamplingDemand.Source) -> String {
        switch source {
        case .system: return tr(en: "system", zh: "系统")
        case .processes: return tr(en: "apps", zh: "进程")
        case .link: return "Wi-Fi"
        case .sensors: return tr(en: "temps", zh: "温度")
        case .power: return tr(en: "battery", zh: "电池")
        case .devices: return "iPhone"
        case .accessories: return tr(en: "Bluetooth", zh: "蓝牙")
        case .peripherals: return tr(en: "peripherals", zh: "外设")
        case .activity: return tr(en: "activity", zh: "活动")
        case .gpuApps: return tr(en: "GPU apps", zh: "GPU 应用")
        case .capture: return tr(en: "mic/camera", zh: "麦克风/摄像头")
        case .purgeable: return tr(en: "purgeable", zh: "可清除")
        }
    }
    static var readsNothing: String { tr(en: "reads nothing", zh: "不读取") }

    // MARK: Tabs and edit mode

    static var newTab: String { tr(en: "New Tab", zh: "新页面") }
    static var addTab: String { tr(en: "Add Tab", zh: "添加页面") }
    static func deleteTab(_ name: String) -> String { tr(en: "Delete \(name)", zh: "删除\(name)") }
    static var renameTab: String { tr(en: "Rename", zh: "重命名") }
    static var emptyTab: String { tr(en: "This tab is empty", zh: "这一页是空的") }
    static var emptyTabDetail: String {
        tr(en: "Press ⌘E to edit the layout and add blocks.", zh: "按 ⌘E 编辑布局并添加数据块。")
    }
    static var addBlock: String { tr(en: "Add Block", zh: "添加数据块") }
    static var blockLibrary: String { tr(en: "Blocks", zh: "数据块") }
    static var libraryHint: String { tr(en: "click + or drag onto the grid", zh: "点 + 或拖到网格上") }
    static var done: String { tr(en: "Done", zh: "完成") }
    static var removeBlock: String { tr(en: "Remove", zh: "移除") }
    static var nextSize: String { tr(en: "Next Size", zh: "换个大小") }
    static var moveEarlier: String { tr(en: "Move Earlier", zh: "前移") }
    static var moveLater: String { tr(en: "Move Later", zh: "后移") }
    static var fullRow: String { tr(en: "full row", zh: "整行") }
    static func blockSize(_ size: BlockSize) -> String {
        size.isSection ? fullRow : "\(size.width)×\(size.height)"
    }
    /// "CPU chart, 4 by 2" for VoiceOver.
    static func blockSpoken(_ name: String, size: BlockSize) -> String {
        size.isSection ? name : tr(en: "\(name), \(size.width) by \(size.height)", zh: "\(name)，\(size.width)×\(size.height)")
    }

    // MARK: Library groups

    static func blockCategory(_ category: BlockCategory) -> String {
        switch category {
        case .system: return tr(en: "System", zh: "系统")
        case .memory: return tr(en: "Memory", zh: "内存")
        case .network: return tr(en: "Network and disk", zh: "网络与磁盘")
        case .power: return tr(en: "Power", zh: "电源")
        case .devices: return tr(en: "Devices", zh: "设备")
        case .tab(let page): return tr(en: "\(page.label) tab sections", zh: "\(page.label)页的分区")
        }
    }

    // MARK: Block names (the library and VoiceOver)

    static func blockName(_ kind: BlockKind) -> String {
        switch kind {
        case .systemCPU: return tr(en: "CPU and cores", zh: "CPU 与各核心")
        case .systemMemory: return memorySection
        case .systemNetwork: return networkSection
        case .systemGPUDisk: return "GPU · " + diskSection
        case .systemMachine: return thermalTile + " · " + uptimeTile
        case .memoryUsed: return memoryUsedSection
        case .memoryApps: return byKindSection + " · " + byAppSection
        case .memoryTable: return tr(en: "Process table", zh: "进程表")
        case .powerBattery: return batterySection
        case .powerFlow: return powerFlowSection
        case .powerHistory: return batteryPowerSection
        case .powerHealth: return healthSection
        case .powerElectrical: return electricalSection
        case .powerNotes: return tr(en: "Notes", zh: "说明")
        case .devicesPhone: return phoneSection
        case .devicesBluetooth: return bluetoothSection
        case .devicesUSB: return usbDevicesSection
        case .devicesDisplays: return displaysSection
        case .devicesAudio: return audioSection
        case .devicesControllers: return controllersSection
        case .devicesNote: return tr(en: "Note", zh: "说明")
        case .cpu: return tr(en: "CPU chart", zh: "CPU 曲线")
        case .cores: return tr(en: "Core bars", zh: "核心柱状")
        case .heat: return tr(en: "Core heat", zh: "核心热图")
        case .gpu: return gpuSection
        case .machine: return tr(en: "Thermal and temperatures", zh: "热状态与温度")
        case .topCPU: return tr(en: "Top CPU", zh: "CPU 占用前列")
        case .topMemory: return tr(en: "Top memory", zh: "内存占用前列")
        case .memory: return tr(en: "Memory chart", zh: "内存曲线")
        case .composition: return byKindSection
        case .treemap: return tr(en: "Memory treemap", zh: "内存树图")
        case .processes: return tr(en: "Process list", zh: "进程列表")
        case .network: return tr(en: "Network chart", zh: "网络曲线")
        case .disk: return diskSection
        case .battery: return tr(en: "Battery gauge", zh: "电池电量")
        case .flow: return powerFlowSection
        case .powerChart: return batteryPowerSection
        case .health: return tr(en: "Battery health", zh: "电池健康")
        case .electrical: return electricalSection
        case .accessories: return tr(en: "Bluetooth batteries", zh: "蓝牙配件电量")
        case .devices: return tr(en: "Device list", zh: "设备列表")
        case .gpuApps: return gpuAppsSection
        case .thermalPressure: return activityThermalPressure
        case .sleepWake: return tr(en: "Sleep and wake", zh: "睡眠与唤醒")
        case .inputIdle: return tr(en: "Input idle", zh: "输入闲置")
        case .processCounts: return tr(en: "Processes and threads", zh: "进程与线程")
        case .purgeable: return tr(en: "Purgeable space", zh: "可清除空间")
        case .capture: return tr(en: "Microphone and camera", zh: "麦克风与摄像头")
        }
    }

    // MARK: Labels inside blocks

    static var coresTile: String { tr(en: "Cores", zh: "各核心") }
}
