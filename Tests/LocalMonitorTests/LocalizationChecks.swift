import Foundation
import SystemCore
import DeviceCore

// Catalog sanity in both languages, language resolution and harness argument parsing.
@MainActor
func runLocalizationChecks(_ check: (Bool, String) -> Void) {
    // Resolution: --language wins, then the first preferred localization; "zh*" is Chinese, all else English.
    check(AppLanguage.resolve(arguments: ["app"], preferredLocalizations: ["zh-Hans", "en"]) == .simplifiedChinese, "zh-Hans preferred")
    check(AppLanguage.resolve(arguments: ["app"], preferredLocalizations: ["zh_CN"]) == .simplifiedChinese, "zh_CN preferred")
    check(AppLanguage.resolve(arguments: ["app"], preferredLocalizations: ["zh-Hant"]) == .simplifiedChinese, "any zh is Chinese")
    check(AppLanguage.resolve(arguments: ["app"], preferredLocalizations: ["en-GB", "zh-Hans"]) == .english, "first preference wins")
    check(AppLanguage.resolve(arguments: ["app"], preferredLocalizations: ["fr"]) == .english, "other languages fall back to English")
    check(AppLanguage.resolve(arguments: ["app"], preferredLocalizations: []) == .english, "no preference is English")
    check(AppLanguage.resolve(arguments: ["app", "--language", "zh-Hans"], preferredLocalizations: ["en"]) == .simplifiedChinese,
          "--language zh-Hans overrides")
    check(AppLanguage.resolve(arguments: ["app", "--smoke-test", "--language", "en"], preferredLocalizations: ["zh-Hans"]) == .english,
          "--language en overrides")
    check(AppLanguage.resolve(arguments: ["app", "--language"], preferredLocalizations: ["zh-Hans"]) == .simplifiedChinese,
          "--language without a value is ignored")

    // Harness arguments.
    let options = HarnessOptions(arguments: ["app", "--smoke-test", "--render-preview", "out.png", "--preview-page", "memory"])
    check(options.smokeTest && !options.samplingTest && !options.deviceLayoutTest, "harness mode flags")
    check(options.previewPath == "out.png" && options.previewPage == .memory, "preview path and page")
    check(HarnessOptions(arguments: ["app", "--preview-page", "bogus"]).previewPage == nil, "unknown preview page ignored")
    check(HarnessOptions(arguments: ["app", "--preview-page", "battery"]).previewPage == .power,
          "the old name of the Power tab still selects it")
    check(HarnessOptions(arguments: ["app", "--render-preview"]).renderPreviewRequested
            && HarnessOptions(arguments: ["app", "--render-preview"]).previewPath == nil, "render preview without path detected")
    check(HarnessOptions(arguments: ["app", "--appearance", "dark"]).previewDark
            && !HarnessOptions(arguments: ["app", "--appearance", "light"]).previewDark
            && !HarnessOptions(arguments: ["app"]).previewDark, "--appearance parsed")
    for page in MonitorPage.allCases {
        check(HarnessOptions(arguments: ["--preview-page", page.rawValue]).previewPage == page, "preview page \(page.rawValue)")
    }

    // Every user-facing entry without arguments must exist and differ between languages.
    let translated1: [(String, () -> String)] = [
        ("appName", { L10n.appName }), ("panelBadge", { L10n.panelBadge }), ("refresh", { L10n.refresh }),
        ("pin", { L10n.pin }), ("quit", { L10n.quit }), ("moreMenu", { L10n.moreMenu }),
        ("launchAtLogin", { L10n.launchAtLogin }), ("livePaused", { L10n.livePaused }), ("copy", { L10n.copy }),
        ("copyMachineSummary", { L10n.copyMachineSummary }), ("chargingIndicator", { L10n.chargingIndicator }), ("menuBarShows", { L10n.menuBarShows }),
        ("sampling", { L10n.sampling }), ("systemNotSampled", { L10n.systemNotSampled }), ("memorySection", { L10n.memorySection }),
        ("networkSection", { L10n.networkSection }), ("diskSection", { L10n.diskSection }), ("cpuUsageChart", { L10n.cpuUsageChart }),
        ("coresBars", { L10n.coresBars }), ("coresHeat", { L10n.coresHeat }), ("showMemoryTab", { L10n.showMemoryTab }),
        ("pressureKey", { L10n.pressureKey }), ("totalKey", { L10n.totalKey }), ("channelKey", { L10n.channelKey }),
        ("rootVolume", { L10n.rootVolume }), ("readKey", { L10n.readKey }), ("writeKey", { L10n.writeKey }),
        ("thermalTile", { L10n.thermalTile }), ("socTemperatureTile", { L10n.socTemperatureTile }), ("lowPowerTile", { L10n.lowPowerTile }),
        ("uptimeTile", { L10n.uptimeTile }), ("memoryUsedSection", { L10n.memoryUsedSection }), ("memoryUsedLabel", { L10n.memoryUsedLabel }),
        ("memoryUsedChart", { L10n.memoryUsedChart }), ("swapKey", { L10n.swapKey }), ("compressionKey", { L10n.compressionKey }),
        ("pagesKey", { L10n.pagesKey }), ("swapInKey", { L10n.swapInKey }), ("swapOutKey", { L10n.swapOutKey }),
        ("pageInKey", { L10n.pageInKey }), ("pageOutKey", { L10n.pageOutKey }), ("socAndSSDTile", { L10n.socAndSSDTile }),
        ("otherProcesses", { L10n.otherProcesses }),
        ("byKindSection", { L10n.byKindSection }), ("byKindNote", { L10n.byKindNote }), ("byAppSection", { L10n.byAppSection }),
        ("footprintKey", { L10n.footprintKey }), ("copyName", { L10n.copyName }), ("copyPIDs", { L10n.copyPIDs }),
        ("openActivityMonitor", { L10n.openActivityMonitor }), ("batterySection", { L10n.batterySection }), ("powerFlowSection", { L10n.powerFlowSection }),
        ("batteryPowerSection", { L10n.batteryPowerSection }), ("healthSection", { L10n.healthSection }), ("electricalSection", { L10n.electricalSection }),
        ("nowKey", { L10n.nowKey }), ("capacityRatioKey", { L10n.capacityRatioKey }), ("conditionKey", { L10n.conditionKey }),
        ("cyclesTile", { L10n.cyclesTile }), ("fullChargeTile", { L10n.fullChargeTile }), ("designTile", { L10n.designTile }),
        ("reportedMaxTile", { L10n.reportedMaxTile }), ("temperatureTile", { L10n.temperatureTile }), ("voltageTile", { L10n.voltageTile }),
    ]
    let translated2: [(String, () -> String)] = [
        ("currentTile", { L10n.currentTile }), ("powerTile", { L10n.powerTile }), ("batteryReadFailed", { L10n.batteryReadFailed }),
        ("batteryAbsent", { L10n.batteryAbsent }), ("batteryCharging", { L10n.batteryCharging }), ("batteryCharged", { L10n.batteryCharged }),
        ("batteryPluggedInNotCharging", { L10n.batteryPluggedInNotCharging }), ("batteryPluggedInDischarging", { L10n.batteryPluggedInDischarging }), ("batteryPluggedInUnknown", { L10n.batteryPluggedInUnknown }), ("batteryOnBattery", { L10n.batteryOnBattery }),
        ("batteryPowerUnknown", { L10n.batteryPowerUnknown }), ("batteryAbsentTitle", { L10n.batteryAbsentTitle }),
        ("batteryUnknownTitle", { L10n.batteryUnknownTitle }), ("batteryUnknownMessage", { L10n.batteryUnknownMessage }), ("batteryPartialReadWarning", { L10n.batteryPartialReadWarning }),
        ("batteryPowerFootnote", { L10n.batteryPowerFootnote }), ("capacityRatioFootnote", { L10n.capacityRatioFootnote }), ("usbDevicesSection", { L10n.usbDevicesSection }),
        ("bluetoothSection", { L10n.bluetoothSection }), ("reading", { L10n.reading }), ("devicesNotRead", { L10n.devicesNotRead }),
        ("deviceNote", { L10n.deviceNote }), ("noDeviceConnected", { L10n.noDeviceConnected }), ("unlockAndTrustRequired", { L10n.unlockAndTrustRequired }),
        ("interfaceUnavailable", { L10n.interfaceUnavailable }), ("readTimedOut", { L10n.readTimedOut }), ("availableButEmptyDetail", { L10n.availableButEmptyDetail }),
        ("noDeviceDetail", { L10n.noDeviceDetail }), ("unavailableDetail", { L10n.unavailableDetail }), ("timedOutDetail", { L10n.timedOutDetail }),
        ("stepConnectCable", { L10n.stepConnectCable }), ("stepUnlockAndTrustYourself", { L10n.stepUnlockAndTrustYourself }), ("stepKeepConnectedAndUnlock", { L10n.stepKeepConnectedAndUnlock }),
        ("stepConfirmTrust", { L10n.stepConfirmTrust }), ("stepClickRefresh", { L10n.stepClickRefresh }), ("externalPowerShort", { L10n.externalPowerShort }),
        ("capacityRatioTile", { L10n.capacityRatioTile }), ("notRefreshed", { L10n.notRefreshed }),
        ("maxCapacityKey", { L10n.maxCapacityKey }),
    ]
    // Entries with arguments, and the per-case labels.
    var translatedCalls: [(String, () -> String)] = [
        ("version", { L10n.version("1.0") }), ("live", { L10n.live(seconds: 2) }), ("copied", { L10n.copied("23%") }),
        ("coreCount", { L10n.coreCount(8) }), ("updated", { L10n.updated("12:00") }),
        ("loadKey", { L10n.loadKey(windows: ["1", "5"]) }), ("ofTotal", { L10n.ofTotal("8 GB", percent: "71%") }),
        ("toFull", { L10n.toFull("1:25") }), ("timeLeft", { L10n.timeLeft("1:25") }),
        ("fullChargeRatioFootnote", { L10n.fullChargeRatioFootnote("87.0%") }),
        ("windowMinutes", { L10n.windowMinutes(5) }), ("lastMinutes", { L10n.lastMinutes(5) }), ("gpuCores", { L10n.gpuCores(10) }), ("lastRead", { L10n.lastRead("12:00") }),
        ("accessoryCount", { L10n.accessoryCount(3) }), ("connectedCount", { L10n.connectedCount(2) }), ("on", { L10n.onOff(true) }), ("off", { L10n.onOff(false) }),
        ("cpuToolTip", { L10n.statusItemCPUToolTip(percentage: "23%") }),
        ("cpuToolTipPending", { L10n.statusItemCPUToolTip(percentage: nil) }),
        ("cpuA11yPending", { L10n.statusItemCPUAccessibilityValue(percentage: nil) }),
        ("memoryToolTip", { L10n.statusItemMemoryToolTip(percentage: "60%") }),
        ("memoryA11yPending", { L10n.statusItemMemoryAccessibilityValue(percentage: nil) }),
        ("cpuMemory", { L10n.statusItemCPUMemory(cpu: "23%", memory: "71%") }),
        ("networkPending", { L10n.statusItemNetwork(upload: nil, download: nil) }),
        ("networkRates", { L10n.statusItemNetwork(upload: "184 K", download: "2.4 M") }),
        ("ethernet", { L10n.interfaceKind(.ethernet) }), ("keyboard", { L10n.accessoryKind("Keyboard") }),
        ("conditionGood", { L10n.batteryConditionValue("Good") }), ("conditionFair", { L10n.batteryConditionValue("Fair") }),
        ("conditionPoor", { L10n.batteryConditionValue("Poor") }),
        ("conditionCheck", { L10n.batteryConditionValue("Check Battery") }),
        ("conditionFailure", { L10n.batteryConditionValue("Permanent Failure") }),
        ("pagesPerSecond", { L10n.pagesPerSecond("40") }), ("uptimeDays", { L10n.uptimeDays }),
        ("uptimeHours", { L10n.uptimeHours }), ("uptimeMinutes", { L10n.uptimeMinutes }),
    ]
    for page in MonitorPage.allCases { translatedCalls.append(("page \(page.rawValue)", { page.label })) }
    for metric in MenuBarMetric.allCases where metric != .cpu {
        translatedCalls.append(("menu bar \(metric.rawValue)", { metric.label }))
    }
    for pressure in [MemoryPressure.normal, .warning, .critical, .unknown] {
        translatedCalls.append(("pressure \(pressure)", { L10n.memoryPressureLevel(pressure) }))
    }
    for state in [ThermalState.nominal, .fair, .serious, .critical, .unknown] {
        translatedCalls.append(("thermal \(state)", { L10n.thermalLevel(state) }))
    }
    for state in [DeviceChargingState.charging, .full, .notCharging] {
        translatedCalls.append(("charging \(state)", { L10n.chargingState(state) }))
    }
    for issue in [DeviceReadIssue.frameworkUnavailable, .subscriptionFailed, .notificationCleanupFailed, .readInProgress,
                  .deviceUnreadable] {
        translatedCalls.append(("device issue \(issue.rawValue)", { L10n.deviceIssue(issue) }))
    }
    let translated = translated1 + translated2 + translatedCalls
    for (name, text) in translated {
        L10n.language = .english
        let english = text()
        L10n.language = .simplifiedChinese
        let chinese = text()
        check(!english.isEmpty && !chinese.isEmpty, "catalog \(name) non-empty")
        check(english != chinese, "catalog \(name) differs between languages")
        check(!containsCJK(english), "catalog \(name) English has no Chinese")
        check(containsCJK(chinese), "catalog \(name) Chinese is Chinese")
    }

    // Product names and units read the same in both languages but must still exist.
    let shared: [(String, () -> String)] = [
        ("cpuSection", { L10n.cpuSection }), ("gpuSection", { L10n.gpuSection }), ("ssd", { L10n.ssdTemperatureTile }),
        ("wifi", { L10n.interfaceKind(.wifi) }), ("airpods", { L10n.accessoryKind("AirPods") }),
        ("menu bar cpu", { MenuBarMetric.cpu.label }),
        ("iPhone", { L10n.deviceKind(.iPhone) }), ("iPad", { L10n.deviceKind(.iPad) }),
        ("osVersionValue", { L10n.osVersionValue(kind: .iPhone, version: "18.1") }),
    ]
    for (name, text) in shared {
        for language in AppLanguage.allCases {
            L10n.language = language
            check(!text().isEmpty, "catalog \(name) non-empty (\(language.rawValue))")
        }
    }

    L10n.language = .english
    check(MonitorPage.allCases.map { $0.label } == ["System", "Memory", "Power", "Devices"], "en tab labels")
    check(L10n.appName == "Local Monitor", "en app name")
    check(L10n.live(seconds: 2) == "live · 2 s" && L10n.livePaused == "paused", "en live state")
    check(L10n.version("0.3.4") == "Version 0.3.4", "en version item")
    check(L10n.loadKey(windows: ["1", "5", "15"]) == "load 1·5·15 m", "en load key")
    check(L10n.sentenceGap == " ", "en sentences are joined with a space")
    L10n.language = .simplifiedChinese
    check(MonitorPage.allCases.map { $0.label } == ["系统", "内存", "电源", "设备"], "zh tab labels")
    check(L10n.appName == "本机监控", "zh app name")
    check(L10n.live(seconds: 5) == "实时 · 5 秒", "zh live state")
    check(L10n.sentenceGap.isEmpty, "zh sentences are joined without a space")
    // The zh wording of the design review: the macOS terms, whole units, no clipped words.
    check(L10n.lowPowerTile == "低电量模式" && L10n.electricalSection == "电气参数" && L10n.busCurrentKey == "用电"
            && L10n.loadKey(windows: ["1", "5", "15"]) == "负载 1·5·15 分钟" && MenuBarMetric.memory.label == "内存使用率"
            && L10n.totalKey == "开机以来" && DSStrings.more(4) == "还有 4 个", "zh wording")
    check(DSStrings.powerFlow == L10n.powerFlowSection, "zh VoiceOver names the power flow as its header does")

    // One charging vocabulary for the Mac, iPhone and iPad, and controllers, in both languages.
    for language in AppLanguage.allCases {
        L10n.language = language
        check(Set([L10n.batteryCharging, L10n.chargingState(.charging), L10n.controllerCharging]).count == 1
                && Set([L10n.batteryCharged, L10n.chargingState(.full), L10n.controllerFull]).count == 1,
              "one word for charging and one for charged (\(language.rawValue))")
        // An open panel never says it has not read yet: it is reading.
        check(L10n.systemNotSampled == L10n.reading && L10n.devicesNotRead == L10n.reading,
              "a first read in progress says so (\(language.rawValue))")
    }
    L10n.language = .simplifiedChinese
    check(L10n.chargingState(.notCharging) == "未充电" && L10n.batteryCharging == "正在充电" && L10n.batteryCharged == "已充满",
          "zh charging words")
    L10n.language = .english
    check(L10n.batteryCharging == "Charging" && L10n.chargingState(.notCharging) == "Not charging" && L10n.batteryCharged == "Charged"
            && L10n.totalKey == "since boot", "en charging words and totals since boot")
}
