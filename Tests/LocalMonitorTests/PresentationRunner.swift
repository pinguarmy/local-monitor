import Foundation
import AppKit
import BatteryCore
import SystemCore
import DeviceCore

/// Standalone UI test runner (compiled with -D BATTERY_UI_TESTS by scripts/test-direct.sh).
/// Every check block sets `L10n.language` itself; nothing depends on the machine's locale.
@main
struct PresentationRunner {
    @MainActor static func main() {
        var assertions = 0
        var failures = 0
        func check(_ value: Bool, _ name: String) {
            assertions += 1
            if !value { failures += 1; print("FAIL \(name)") }
        }
        runBatteryPresentationChecks(check)
        runSamplingPolicyChecks(check)
        runSamplingDemandChecks(check)
        runCustomLayoutChecks(check)
        runModelChecks(check)
        runLocalizationChecks(check)
        runPageModelChecks(check)
        runMenuBarChecks(check)
        runDeviceNameChecks(check)
        runFormatterCacheChecks(check)
        runRingBufferChecks(check)
        runSystemHistoryChecks(check)
        runSnapshotContinuityChecks(check)
        runStoreChecks(check)
        runDeviceSamplingChecks(check)
        runPeripheralChecks(check)
        runBackgroundReadChecks(check)
        runStatusItemUpdateChecks(check)
        runHoverObserverChecks(check)
        runLoadSamplerDeliveryChecks(check)
        runLoadSamplerReaderRoutingChecks(check)
        runReadSchedulePolicyChecks(check)
        runSystemReadScheduleChecks(check)
        runJoinedProcessPublishChecks(check)
        runJoinedLinkChecks(check)
        runLoadSamplerEarlyReadChecks(check)
        runHarnessRuleChecks(check)
        runPanelReviewChecks(check)
        runExtraReadingChecks(check)
        runActivityReadingChecks(check)
        runReviewFixChecks(check)
        runRecorderChecks(check)
        runDesignSystemChecks(check)
        print("UI presentation/model: \(assertions) assertions, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}

private func sample(_ percent: Int?, charging: Bool = false) -> BatterySnapshot {
    BatterySnapshot(isPresent: true, percentage: percent, powerSource: "AC Power", isCharging: charging)
}

@MainActor
func runBatteryPresentationChecks(_ check: (Bool, String) -> Void) {
    for (percentage, level) in [(0, 0), (5, 0), (12, 0), (13, 25), (37, 25), (38, 50), (62, 50), (63, 75), (80, 75), (87, 75), (88, 100), (100, 100)] {
        for charging in [false, true] {
            let symbol = BatteryPresentation.symbol(sample(percentage, charging: charging))
            check(symbol == "battery.\(level)", "symbol \(percentage) charging=\(charging)")
            check(NSImage(systemSymbolName: symbol, accessibilityDescription: nil) != nil, "system symbol exists: \(symbol)")
        }
    }
    check(NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: nil) != nil, "charging indicator exists")
    check(BatteryPresentation.symbol(sample(nil)) == "battery.0", "unknown icon")

    // Status item for a Mac without a battery: neutral glyph that resolves, no title, app name only.
    let absent = BatterySnapshot(isPresent: false, availability: .absent)
    let unreadable = BatterySnapshot(isPresent: false, availability: .unknown, readErrors: [.registryUnavailable])
    let chosen = BatteryPresentation.noBatterySymbols[0]
    check(NSImage(systemSymbolName: chosen, accessibilityDescription: nil) != nil, "no-battery glyph resolves: \(chosen)")
    check(BatteryPresentation.statusItemSymbols(absent) == BatteryPresentation.noBatterySymbols, "absent uses neutral glyphs")
    let images = StatusItemImageCache()
    check(images.firstAvailable(BatteryPresentation.statusItemSymbols(absent))?.name == chosen,
          "absent resolves to the first neutral glyph")
    check(!BatteryPresentation.statusItemSymbols(absent).contains { $0.hasPrefix("battery") }, "absent never shows a battery glyph")
    check(BatteryPresentation.statusItemSymbols(unreadable).first == "battery.0", "read failure keeps a battery glyph")
    check(images.firstAvailable(BatteryPresentation.statusItemSymbols(unreadable)) != nil, "read failure glyph resolves")
    check(images.firstAvailable(["no.such.symbol.local-monitor", "battery.0"])?.name == "battery.0",
          "glyph fallback skips unknown names")
    check(BatteryPresentation.statusItemTitle(absent) == "", "absent has no title")
    check(BatteryPresentation.statusItemTitle(unreadable) == " —", "read failure title stays distinguishable")
    check(BatteryPresentation.statusItemTitle(sample(80)) == " 80%", "present title")
    // Plugged in and not charging (held at 80 %, or charged): the plug, so it never looks like
    // running on battery; it resolves through the same fallback, and the level glyph follows it.
    let plug = BatteryPresentation.pluggedInSymbol
    check(NSImage(systemSymbolName: plug, accessibilityDescription: nil) != nil, "plugged-in glyph resolves: \(plug)")
    check(BatteryPresentation.statusItemSymbols(sample(80)) == [plug, "battery.75", "battery.0"]
            && images.firstAvailable(BatteryPresentation.statusItemSymbols(sample(80)))?.name == plug,
          "plugged in, not charging: the plug first, then the battery")
    check(BatteryPresentation.statusItemSymbols(BatterySnapshot(isPresent: true, percentage: 100, powerSource: "AC Power",
                                                                isCharging: false, isCharged: true)).first == plug,
          "plugged in and charged: the plug")
    check(BatteryPresentation.statusItemSymbols(sample(80, charging: true)) == ["battery.75", "battery.0"]
            && BatteryPresentation.statusItemSymbols(BatterySnapshot(isPresent: true, percentage: 80,
                                                                     powerSource: "Battery Power")) == ["battery.75", "battery.0"],
          "charging (with its bolt) and on battery: the battery glyph")

    for language in AppLanguage.allCases {
        L10n.language = language
        check(BatteryPresentation.statusItemToolTip(absent) == L10n.appName, "absent tooltip is app name (\(language.rawValue))")
        check(BatteryPresentation.statusItemAccessibilityValue(absent) == L10n.appName, "absent a11y value is app name (\(language.rawValue))")
        check(BatteryPresentation.statusItemToolTip(unreadable).contains(L10n.batteryReadFailed), "read failure tooltip (\(language.rawValue))")
        check(BatteryPresentation.statusItemToolTip(sample(80)).contains("80%"), "present tooltip has percentage (\(language.rawValue))")
    }

    L10n.language = .simplifiedChinese
    check(BatteryPresentation.status(sample(80)) == "已接电 · 未充电", "zh AC not charging")
    let draining = BatterySnapshot(isPresent: true, percentage: 80, powerSource: "AC Power", isCharging: false,
                                   amperageMA: -356, powerWatts: -4.4)
    check(BatteryPresentation.status(draining) == "已接电 · 正在放电", "zh plugged in while the battery drains")
    let holding = BatterySnapshot(isPresent: true, percentage: 80, powerSource: "AC Power", isCharging: false,
                                  amperageMA: -12, powerWatts: -0.1)
    check(BatteryPresentation.status(holding) == "已接电 · 未充电", "zh a near-zero draw is still not charging")
    check(BatteryPresentation.status(sample(80, charging: true)) == "正在充电", "zh charging")
    check(BatteryPresentation.status(BatterySnapshot(isPresent: true, isCharged: true)) == "已充满", "zh full")
    check(BatteryPresentation.status(BatterySnapshot(isPresent: true, powerSource: "Battery Power")) == "使用电池", "zh battery power")
    check(BatteryPresentation.status(BatterySnapshot(isPresent: true)) == "电源状态未知", "zh power unknown")
    check(BatteryPresentation.status(absent) == "未检测到内置电池", "zh absent")
    check(BatteryPresentation.status(unreadable) == "电池数据读取失败", "zh read failure is not absent")
    check(BatteryPresentation.statusItemAccessibilityValue(sample(80)) == "80%，已接电 · 未充电", "zh a11y value")

    L10n.language = .english
    check(BatteryPresentation.status(sample(80)) == "Plugged in · not charging", "en AC not charging")
    check(BatteryPresentation.status(sample(80, charging: true)) == "Charging", "en charging")
    check(BatteryPresentation.status(BatterySnapshot(isPresent: true, isCharged: true)) == "Charged", "en full")
    check(BatteryPresentation.status(BatterySnapshot(isPresent: true, powerSource: "Battery Power")) == "On battery", "en battery power")
    check(BatteryPresentation.status(BatterySnapshot(isPresent: true)) == "Power source unknown", "en power unknown")
    check(BatteryPresentation.status(absent) == "No internal battery", "en absent")
    check(BatteryPresentation.status(unreadable) == "Couldn't read battery data", "en read failure is not absent")
    check(BatteryPresentation.statusItemToolTip(sample(80)) == "Local Monitor · Plugged in · not charging · 80%", "en tooltip")
    check(BatteryPresentation.statusItemAccessibilityValue(sample(80)) == "80%, Plugged in · not charging", "en a11y value")
}

@MainActor
func runSamplingPolicyChecks(_ check: (Bool, String) -> Void) {
    // System reader: System and Memory tabs of a visible panel, awake.
    for page in MonitorPage.allCases {
        for visible in [false, true] {
            for sleeping in [false, true] {
                for lowPower in [false, true] {
                    let interval = SamplingPolicy.systemInterval(panelVisible: visible, page: page, isSleeping: sleeping, lowPower: lowPower)
                    let sampled = visible && (page == .system || page == .memory) && !sleeping
                    let expected: TimeInterval? = sampled ? (lowPower ? 5 : 2) : nil
                    let name = "page=\(page.rawValue) visible=\(visible) sleeping=\(sleeping) lowPower=\(lowPower)"
                    check(interval == expected, "systemInterval \(name)")
                    // An early second sample exists exactly when a timer exists, and comes before the first tick.
                    let warmUp = SamplingPolicy.warmUpDelay(interval: interval)
                    check((warmUp == nil) == (interval == nil), "warm-up only while sampling \(name)")
                    if let warmUp, let interval { check(warmUp > 0 && warmUp < interval, "warm-up precedes first tick \(name)") }
                }
            }
        }
    }
    check(SamplingPolicy.warmUpDelay(interval: 2) == 0.25, "warm-up a quarter second after the first sample")
    check(SamplingPolicy.warmUpDelay(interval: 5) == 0.25, "same warm-up in Low Power Mode")
    check(SamplingPolicy.warmUpDelay(interval: 0.25) == nil && SamplingPolicy.warmUpDelay(interval: 0.1) == nil,
          "no warm-up when the interval is already that short")
    check(SamplingPolicy.warmUpDelay(interval: nil) == nil, "no warm-up without sampling")

    // Process list: rides on the system ticks, at least 3 s apart on Memory, every third tick on System.
    check(SamplingPolicy.processTickDivisor(page: .memory) == 2 && SamplingPolicy.processTickDivisor(page: .system) == 3
            && SamplingPolicy.processTickDivisor(page: .power) == nil && SamplingPolicy.processTickDivisor(page: .devices) == nil,
          "process reads per tab")
    check(SamplingPolicy.processTickDivisor(page: .memory, interval: 5) == 1
            && SamplingPolicy.processTickDivisor(page: .memory, interval: 3) == 1
            && SamplingPolicy.processTickDivisor(page: .memory, interval: 1) == 3
            && SamplingPolicy.processTickDivisor(page: .system, interval: 5) == 3,
          "Memory spaces sweeps by time, System by ticks")
    for interval in [1.0, 2, 3, 5] {
        let divisor = SamplingPolicy.processTickDivisor(page: .memory, interval: interval) ?? 0
        check(Double(divisor) * interval >= SamplingPolicy.memoryProcessSpacing
                && Double(divisor - 1) * interval < SamplingPolicy.memoryProcessSpacing,
              "Memory sweeps are the fewest ticks at least 3 s apart (\(interval) s ticks)")
    }
    check((1...9).filter { SamplingPolicy.readsProcesses(onTick: $0, page: .system) } == [3, 6, 9],
          "System reads processes on every third tick")
    check((1...6).filter { SamplingPolicy.readsProcesses(onTick: $0, page: .memory) } == [2, 4, 6]
            && (1...3).allSatisfy { SamplingPolicy.readsProcesses(onTick: $0, page: .memory, interval: 5) }
            && !SamplingPolicy.readsProcesses(onTick: 0, page: .memory)
            && !(1...6).contains { SamplingPolicy.readsProcesses(onTick: $0, page: .power) },
          "Memory reads processes every other 2 s tick and every 5 s tick, Power never")

    // Power tab refresh and the Devices subscription: only while visible on their own tab and awake.
    let issues: [DeviceReadIssue?] = [nil, .frameworkUnavailable, .subscriptionFailed, .notificationCleanupFailed,
                                      .readInProgress, .deviceUnreadable]
    for page in MonitorPage.allCases {
        for visible in [false, true] {
            for sleeping in [false, true] {
                for lowPower in [false, true] {
                    let name = "page=\(page.rawValue) visible=\(visible) sleeping=\(sleeping) lowPower=\(lowPower)"
                    let shown = visible && !sleeping
                    for hasBattery in [false, true] {
                        let battery = SamplingPolicy.batteryInterval(panelVisible: visible, page: page, isSleeping: sleeping,
                                                                     lowPower: lowPower, hasBattery: hasBattery)
                        let expected: TimeInterval? = (shown && page == .power && hasBattery) ? (lowPower ? 10 : 5) : nil
                        check(battery == expected, "batteryInterval \(name) hasBattery=\(hasBattery)")
                    }
                    check(SamplingPolicy.monitorsDevices(panelVisible: visible, page: page, isSleeping: sleeping)
                            == (shown && page == .devices), "monitorsDevices \(name)")
                    for issue in issues {
                        let devices = SamplingPolicy.deviceRefreshInterval(panelVisible: visible, page: page, isSleeping: sleeping,
                                                                           lowPower: lowPower, lastIssue: issue)
                        let expected: TimeInterval? = (shown && page == .devices && issue != .notificationCleanupFailed)
                            ? (lowPower ? 60 : 30) : nil
                        check(devices == expected, "deviceRefreshInterval \(name) issue=\(issue?.rawValue ?? "nil")")
                    }
                }
            }
        }
    }
    check(SamplingPolicy.deviceRetryDelay == 2, "one retry two seconds after an unreadable attach")
    check(SamplingPolicy.retriesDeviceRead(status: .requiresUnlockAndTrust, issue: nil)
            && SamplingPolicy.retriesDeviceRead(status: .timedOut, issue: nil)
            && SamplingPolicy.retriesDeviceRead(status: .unavailable, issue: .deviceUnreadable)
            && !SamplingPolicy.retriesDeviceRead(status: .unavailable, issue: .frameworkUnavailable)
            && !SamplingPolicy.retriesDeviceRead(status: .available, issue: nil)
            && !SamplingPolicy.retriesDeviceRead(status: .noDevice, issue: nil), "which reads are retried")

    // Menu bar: only the variants with a live reading sample, every 3 s (6 s in Low Power Mode), never while suspended.
    for metric in MenuBarMetric.allCases {
        for sleeping in [false, true] {
            for lowPower in [false, true] {
                let interval = SamplingPolicy.menuBarInterval(metric: metric, isSleeping: sleeping, lowPower: lowPower)
                let expected: TimeInterval? = (metric.needsLoadSampling && !sleeping) ? (lowPower ? 6 : 3) : nil
                check(interval == expected, "menuBarInterval metric=\(metric.rawValue) sleeping=\(sleeping) lowPower=\(lowPower)")
                if let interval { check(SamplingPolicy.warmUpDelay(interval: interval) == 0.25, "menu bar warm-up \(metric.rawValue)") }
            }
        }
    }
    check(SamplingPolicy.menuBarInterval(metric: .battery, isSleeping: false, lowPower: false) == nil, "battery mode never samples")
    check(SamplingPolicy.menuBarInterval(metric: .iconOnly, isSleeping: false, lowPower: false) == nil, "icon only never samples")
    for interval in [2.0, 3, 5, 6, 10, 30, 60] {
        let tolerance = SamplingPolicy.tolerance(interval: interval)
        check(tolerance > 0 && tolerance < interval / 2, "timer tolerance is a small share of \(interval) s")
    }
}

@MainActor
func runModelChecks(_ check: (Bool, String) -> Void) {
    var reads = 0
    let model = BatteryModel(read: {
        reads += 1
        return sample(reads)
    })
    check(reads == 1 && model.snapshot.percentage == 1, "initial read")
    model.refresh()
    check(reads == 2 && model.snapshot.percentage == 2, "injected reader refresh")
    check(model.percentage == "2%", "model percentage text")
    check(BatteryModel(read: { BatterySnapshot(isPresent: false, availability: .absent) }).percentage == "—",
          "smoke marker percentage without a battery")

    // Without a bundle identifier ServiceManagement is never touched and the toggle is hidden.
    let unsupported = LaunchAtLogin(bundleIdentifier: nil)
    check(!unsupported.isSupported && !unsupported.isEnabled, "launch at login unsupported without bundle id")
    unsupported.setEnabled(true)
    check(!unsupported.isEnabled, "unsupported launch at login stays off")

    let monitor = MonitorModel(usesDeviceMonitor: false)
    check(monitor.page == .system, "app opens on the System tab")
    check(!monitor.isSampling && monitor.system == nil, "monitor idle until the panel opens")
    check(monitor.devices == nil && monitor.systemStore.history.cpuUsagePercent.isEmpty, "no data or history before the first read")
    check(!monitor.isBatteryTimerRunning && !monitor.isDeviceTimerRunning && !monitor.isMonitoringDevices,
          "no panel timers until the panel opens")
    check(!monitor.showsDeviceProgress && !monitor.isReadingDevices, "no device read until the Devices tab opens")
    check(monitor.liveInterval == nil, "nothing live while closed")

    // Power timer: only on the Power tab of a visible panel, and only with a battery to read.
    let batteryMonitor = MonitorModel(systemRead: { makeSystemSnapshot(at: 1, usage: 1) }, processRead: { emptyProcesses() },
                                      usesDeviceMonitor: false)
    let present = BatteryModel(read: { sample(50) })
    batteryMonitor.battery = present
    batteryMonitor.select(.power)
    batteryMonitor.updateVisibility(true)
    check(batteryMonitor.isBatteryTimerRunning && !batteryMonitor.isSampling && !batteryMonitor.isDeviceTimerRunning
            && !batteryMonitor.isSamplingProcesses, "the Power tab runs only the battery timer")
    check(batteryMonitor.liveInterval == SamplingPolicy.batteryInterval(panelVisible: true, page: .power, isSleeping: false,
                                                                         lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
                                                                         hasBattery: true),
          "the header shows the battery interval")
    batteryMonitor.updateVisibility(false, sleeping: true)
    check(!batteryMonitor.isBatteryTimerRunning, "battery timer stops while suspended")
    batteryMonitor.updateVisibility(true)
    batteryMonitor.select(.system)
    check(!batteryMonitor.isBatteryTimerRunning && batteryMonitor.isSampling, "leaving the Power tab stops its timer")
    batteryMonitor.select(.memory)
    check(batteryMonitor.isSampling && batteryMonitor.isSamplingProcesses, "the Memory tab samples the system and processes")
    batteryMonitor.select(.devices)
    check(!batteryMonitor.isSampling && !batteryMonitor.isSamplingProcesses, "the Devices tab stops system sampling")
    batteryMonitor.stop()
    check(!batteryMonitor.isBatteryTimerRunning && !batteryMonitor.isSampling, "closing the panel stops every timer")
    let desktopMonitor = MonitorModel(usesDeviceMonitor: false)
    let desktopBattery = BatteryModel(read: { BatterySnapshot(isPresent: false, availability: .absent) })
    desktopMonitor.battery = desktopBattery
    desktopMonitor.select(.power)
    desktopMonitor.updateVisibility(true)
    check(!desktopMonitor.isBatteryTimerRunning, "no battery timer without a battery")
    desktopMonitor.stop()
    withExtendedLifetime(present) {}
    withExtendedLifetime(desktopBattery) {}
    // Preview models have no battery model attached and never read.
    let previewMonitor = MonitorModel(initialDevices: nil, initialSystem: nil, usesDeviceMonitor: false)
    previewMonitor.page = .power
    check(!previewMonitor.isBatteryTimerRunning, "preview monitor has no battery timer")
}

/// A process snapshot with nothing in it.
func emptyProcesses() -> ProcessSnapshot {
    ProcessSnapshot(timestamp: Date(), groups: [], groupCount: 0, readableProcessCount: 0, unreadableProcessCount: 0,
                    readableFootprintBytes: 0, readableCPUPercent: 0, intervalSeconds: nil, limitations: [])
}
