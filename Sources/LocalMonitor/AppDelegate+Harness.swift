import AppKit
import SwiftUI
import Darwin
import DeviceCore
import SystemCore

/// Launch arguments of the smoke / diagnostics harness. CI and the owner's scripts parse the
/// stdout markers printed below (UI_SMOKE_READY, UI_STATUS_ITEM, UI_SMOKE_RESULT success=,
/// UI_PREVIEW_WRITTEN, SAMPLING_TEST, DEVICE_LAYOUT), so their formats must not change.
///
/// --smoke-test, --interaction-test, --sampling-test, --device-layout-test,
/// --render-preview <path>, --preview-page system|memory|power|devices ("battery" still means
/// power), --language en|zh-Hans (`--language` is read by `AppLanguage.launchDefault()`),
/// --appearance light|dark (of the rendered preview; light by default),
/// --preview-fixture (render built-in representative data instead of live data),
/// --hide-names (the rendered preview hides device names, as the ⋯ menu's choice does),
/// --preview-full-height (the rendered page at its natural height, without the scroll view),
/// --memory-view list|map (the Memory tab's "By app" view in the rendered preview),
/// --menu-bar-metric battery|cpu|cpuGraph|cores|memory|cpuMemory|network|iconOnly (this run
/// only, never persisted), --menu-bar-items and --render-menu-bar (developer mode's composed
/// menu bar, MenuBarHarness.swift; `UI_STATUS_ITEM` then ends with what it shows),
/// --recorder on|off (Record in Background for this run only, never persisted; off keeps the
/// history only while the panel is open),
/// --chart-range 2m|10m|1h|24h (the chart range of the rendered preview),
/// --bench <seconds> [--bench-panel] [--bench-prewarm] (self-measurement, see AppDelegate+Bench.swift),
/// --hover-test <seconds> (waits for the pointer to rest on the status item, prints UI_HOVER),
/// --developer-mode on|off, --layout-preset default, --layout-file <path> (a layout as Copy
/// Layout writes it), --custom-tab N (1 is the first), --edit-mode, --library, --window-columns N
/// (developer mode for this run only, never persisted; see CustomLayoutStore.swift). With
/// developer mode on, `--sampling-test` also prints SAMPLING_CUSTOM and ends its SAMPLING_TEST
/// line with `demand=`. `--edit-gesture-test [directory]` edits a layout with real events
/// sent to the panel's window only, prints EDIT_GESTURE_TEST lines (CustomGestureTest.swift).
struct HarnessOptions {
    let arguments: [String]

    init(arguments: [String] = CommandLine.arguments) { self.arguments = arguments }

    var smokeTest: Bool { arguments.contains("--smoke-test") }
    var interactionTest: Bool { arguments.contains("--interaction-test") }
    var samplingTest: Bool { arguments.contains("--sampling-test") }
    var deviceLayoutTest: Bool { arguments.contains("--device-layout-test") }
    var renderPreviewRequested: Bool { arguments.contains("--render-preview") }
    var previewPath: String? { value(after: "--render-preview") }
    /// Which tab `--render-preview` renders; nil keeps each mode's default.
    var previewPage: MonitorPage? { value(after: "--preview-page").flatMap { MonitorPage(argument: $0) } }
    /// `--appearance dark` renders the preview in Dark Mode.
    var previewDark: Bool { value(after: "--appearance") == "dark" }
    /// `--render-preview` uses `PreviewFixtures` instead of live battery, device and system data.
    var previewFixture: Bool { arguments.contains("--preview-fixture") }
    /// `--hide-names` renders the preview with device names replaced by kinds.
    var hideNames: Bool { arguments.contains("--hide-names") }
    /// `--preview-full-height` renders the whole page, however long, instead of the popover's viewport.
    var previewFullHeight: Bool { arguments.contains("--preview-full-height") }
    /// `--memory-view map` renders the Memory tab with the treemap instead of the table.
    var memoryView: MemoryPageState.ViewMode? {
        switch value(after: "--memory-view") {
        case "map": return .map
        case "list": return .list
        default: return nil
        }
    }
    /// Overrides the stored menu bar choice for this run; unknown values are ignored.
    var menuBarMetric: MenuBarMetric? { value(after: "--menu-bar-metric").flatMap { MenuBarMetric(rawValue: $0) } }
    /// `--recorder on|off` overrides "Record in Background" for this run; anything else is ignored.
    var recorder: Bool? {
        switch value(after: "--recorder") {
        case "on": return true
        case "off": return false
        default: return nil
        }
    }
    /// `--chart-range` of the rendered preview; unknown values are ignored.
    var chartRange: ChartRange? { value(after: "--chart-range").flatMap { ChartRange(argument: $0) } }

    /// How long `--hover-test` waits for the pointer, at most two minutes.
    var hoverTestSeconds: TimeInterval? {
        value(after: "--hover-test").flatMap { TimeInterval($0) }.flatMap { $0 > 0 ? min($0, 120) : nil }
    }

    func value(after flag: String) -> String? {
        guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }
}

/// How the interaction test judges the panel's close.
///
/// The popover closes with an animation, and AppKit reports it closed only when the animation
/// has completed. On a locked screen with the display asleep that does not happen (measured
/// on macOS 27: still shown three seconds later, on every run, on builds that close in a
/// fraction of a second with the display on). A panel that is still shown is therefore a
/// failure only when the session could have completed the close; otherwise the check is
/// reported as not verified, so a test run on an unattended Mac does not fail for a reason
/// that has nothing to do with the build.
enum PanelCloseVerdict: Equatable {
    case closed
    /// Still shown, in a session that cannot complete the close animation.
    case unverified
    case failed

    static func judge(stillShown: Bool, screenLocked: Bool, displayAsleep: Bool) -> PanelCloseVerdict {
        guard stillShown else { return .closed }
        return screenLocked || displayAsleep ? .unverified : .failed
    }

    var passes: Bool { self != .failed }
}

/// Whether this login session can currently draw: read once, at the moment a harness check
/// needs it. Never used outside the harness.
enum SessionDisplayState {
    static var isScreenLocked: Bool {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
        return session["CGSSessionScreenIsLocked"] as? Bool ?? false
    }

    static var isDisplayAsleep: Bool { CGDisplayIsAsleep(CGMainDisplayID()) != 0 }
}

extension AppDelegate {
    func startHarnessIfRequested() {
        let options = HarnessOptions()
        if let seconds = options.benchSeconds {
            runBench(seconds: seconds, options: options)
            return
        }
        if options.deviceLayoutTest {
            Task { @MainActor [self] in
                let devices = await DeviceReader().read(timeout: 8)
                print("DEVICE_LAYOUT status=\(devices.status.rawValue) count=\(devices.devices.count)")
                var success = devices.status == .available && !devices.devices.isEmpty
                if let path = options.previewPath {
                    success = renderPreview(to: path, page: options.previewPage ?? .devices, devices: devices,
                                            fixture: options.previewFixture, dark: options.previewDark) && success
                }
                finishSmoke(success: success)
            }
            return
        }
        if options.editGestureTest {
            runEditGestureTest(options)
            return
        }
        if options.samplingTest {
            runSamplingTest(options)
            return
        }
        if let seconds = options.hoverTestSeconds {
            runHoverTest(seconds: seconds)
            return
        }
        if options.smokeTest {
            runSmokeTest(options)
        }
    }

    private func runSmokeTest(_ options: HarnessOptions) {
        print("UI_SMOKE_READY statusItem=\(item?.button != nil) percentage=\(model.percentage) state=\(model.status) powerEvents=\(powerSource != nil) temperature=\(String(describing: model.snapshot.temperatureCelsius))")
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in
            var success = item?.button != nil && powerSource != nil
            let statusTitle = item?.button?.title ?? ""
            print("UI_STATUS_ITEM metric=\(menuBar.metric.rawValue) title=\"\(statusTitle)\" glyph=\(statusGlyphName ?? "none")\(statusItemSuffix)")
            if options.renderPreviewRequested {
                if let path = options.previewPath {
                    success = renderPreview(to: path, page: options.previewPage, fixture: options.previewFixture,
                                            dark: options.previewDark) && success
                } else {
                    print("UI_PREVIEW_FAILED missing output path")
                    success = false
                }
            }
            if options.interactionTest {
                togglePanel()
                print("UI_PANEL_OPEN shown=\(popover.isShown)")
                success = success && popover.isShown
                model.refresh()
                popover.performClose(nil)
                // Closing is animated; isShown stays true until AppKit completes it.
                let precedingChecksPassed = success
                whenPanelCloses(timeout: 3) { [self] stillShown in
                    let locked = SessionDisplayState.isScreenLocked
                    let asleep = SessionDisplayState.isDisplayAsleep
                    let verdict = PanelCloseVerdict.judge(stillShown: stillShown, screenLocked: locked, displayAsleep: asleep)
                    print("UI_PANEL_CLOSED shown=\(stillShown)")
                    if verdict == .unverified {
                        print("UI_PANEL_CLOSE_UNVERIFIED screenLocked=\(locked) displayAsleep=\(asleep)")
                    }
                    finishSmoke(success: precedingChecksPassed && verdict.passes)
                }
                return
            }
            finishSmoke(success: success)
        }
    }

    /// Calls `done` as soon as the popover reports closed, or after `timeout` with it still
    /// shown. A fixed wait would have to be as long as the slowest close animation.
    private func whenPanelCloses(timeout: TimeInterval, started: TimeInterval = ProcessInfo.processInfo.systemUptime,
                                 _ done: @escaping @MainActor (_ stillShown: Bool) -> Void) {
        let stillShown = popover.isShown
        if !stillShown || ProcessInfo.processInfo.systemUptime - started >= timeout {
            done(stillShown)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
            whenPanelCloses(timeout: timeout, started: started, done)
        }
    }

    /// `--hover-test <seconds>`: reports whether the status item's tracking area delivered the
    /// pointer and whether that pre-warmed the panel. Needs a person: rest the pointer on this
    /// run's menu bar item for a moment within the window. `entered` counts arrivals, `dwelled`
    /// those that stayed long enough to start the pre-warm.
    private func runHoverTest(seconds: TimeInterval) {
        print("UI_HOVER_READY seconds=\(Int(seconds)) trackingAreas=\(item?.button?.trackingAreas.count ?? 0)")
        fflush(stdout)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [self] in
            print("UI_HOVER entered=\(hoverObserver.enteredCount) dwelled=\(hoverObserver.dwellCount) panelWarm=\(panelIsWarm)")
            finishSmoke(success: hoverObserver.dwellCount > 0 && panelIsWarm)
        }
    }

    /// `--sampling-test`: the panel samples the System tab for 3.2 s, then closes, and nothing
    /// the panel reads may be read afterwards (process list, Wi-Fi, temperatures, batteries,
    /// devices). The recorder's reads while the panel is closed are `hiddenRecorderReads`: with
    /// Record in Background on (`recorder=on`) at least one, of the counters it records; with
    /// `--recorder off` only what the menu bar style shows (at least one), and none for battery
    /// and icon only. With `--preview-page power` or `devices` the live panel then
    /// visits that tab long enough for its own reads (three battery samples, the accessory and
    /// device reads) before the preview is rendered, so live accessory rows and the battery
    /// power history can be seen; `accessoryRows` and `batteryHistory` count them.
    /// `SAMPLING_ACTIVITY` says whether the visible content read the activity readings and that
    /// none were read once the panel closed.
    private func runSamplingTest(_ options: HarnessOptions) {
        togglePanel()
        let initialBatteryReads = model.readCount
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { [self] in
            // Developer mode: what the visible tab's blocks need, and only that (SAMPLING_CUSTOM).
            let sampled = customSamplingCheck()
                ?? (monitor.systemReadCount >= 2 && monitor.system != nil && monitor.processReadCount >= 1
                    && (monitor.activity.readCount >= 1) == monitor.demand.readsActivity)
            let visit = options.previewPage.flatMap { $0 == .power || $0 == .devices ? $0 : nil }
            if let visit { monitor.select(visit) }
            let dwell: TimeInterval = visit == .power ? 11 : visit == .devices ? 4 : 0
            DispatchQueue.main.asyncAfter(deadline: .now() + dwell) { [self] in
                let visibleReads = monitor.systemReadCount
                let processReads = monitor.processReadCount
                var success = sampled
                if let path = options.previewPath {
                    success = renderPreview(to: path, page: options.previewPage, fixture: options.previewFixture,
                                            dark: options.previewDark) && success
                }
                let accessoryRows = monitor.extrasStore.readings.accessories.map { String($0.count) } ?? "none"
                let batteryHistory = monitor.systemStore.history.batteryPower.values.compactMap { $0 }.count
                let peripherals = monitor.peripheralStore.readings.snapshot
                print("SAMPLING_PERIPHERALS visible=\(monitor.isWatchingPeripherals) reads=\(monitor.peripheralReadCount) usb=\(peripherals?.usb.map { String($0.count) } ?? "none") displays=\(peripherals?.displays.map { String($0.count) } ?? "none") audio=\(peripherals?.audio.map { String($0.count) } ?? "none") controllers=\(peripherals?.controllers.map { String($0.count) } ?? "none") tabCount=\(monitor.tabValues.values.deviceCount.map { String($0) } ?? "none")")
                let activityReads = monitor.activity.readCount
                let activityVisible = monitor.activity.isRunning
                popover.performClose(nil)
                monitor.stop()
                // Nothing of the Devices tab may run once the panel is closed: no event source, no read.
                let peripheralReadsAtClose = monitor.peripheralReadCount
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [self] in
                    print("SAMPLING_PERIPHERALS_HIDDEN watching=\(monitor.isWatchingPeripherals) reads=\(monitor.peripheralReadCount - peripheralReadsAtClose)")
                }
                // Nor the activity readings (sleep and wake, idle, counts, capture, GPU by app, purgeable).
                let activityReadsAtClose = monitor.activity.readCount
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [self] in
                    print("SAMPLING_ACTIVITY demand=\(monitor.demand.readsActivity) visibleTimer=\(activityVisible) visibleReads=\(activityReads) hiddenTimer=\(monitor.activity.isRunning) hiddenReads=\(monitor.activity.readCount - activityReadsAtClose)")
                }
                let checks = success
                // Requested reads; one requested just before the close may still come back.
                let extrasRequested = monitor.extras.lastLinkReadAt
                let recording = monitor.recorderEnabled
                let parts: SystemReadParts = recording ? .background : MenuBarMetric.parts(of: menuBarItems)
                let recorderReadsAtClose = monitor.recorder.hiddenReadCount
                // The recorder's next tick comes at most an interval and its leeway (4.5 s at the
                // menu bar's 3 s) after the close: so long, so a busy machine still shows one.
                DispatchQueue.main.asyncAfter(deadline: .now() + (parts.isEmpty ? 3.2 : 4.5)) { [self] in
                    let stopped = monitor.systemReadCount == visibleReads && !monitor.isSampling
                        && !monitor.isBatteryTimerRunning && !monitor.isDeviceTimerRunning
                        && !monitor.isSamplingProcesses && monitor.processReadCount == processReads
                        && !monitor.isMonitoringDevices && !monitor.isAccessoryTimerRunning
                        && monitor.extras.lastLinkReadAt == extrasRequested
                        && !monitor.activity.isRunning && monitor.activity.readCount <= activityReadsAtClose + 1
                    let hiddenRecorderReads = monitor.recorder.hiddenReadCount - recorderReadsAtClose
                    let recorderOK = parts.isEmpty ? hiddenRecorderReads == 0
                        : hiddenRecorderReads >= 1 && monitor.recorder.lastHiddenParts == parts
                    // Battery and device timers exist only on their own tabs; after the panel closes both must be off.
                    print("SAMPLING_TEST visibleSystemReads=\(visibleReads) hiddenSystemReads=\(monitor.systemReadCount - visibleReads) batteryReadsDuringTest=\(model.readCount - initialBatteryReads) batteryTimer=\(monitor.isBatteryTimerRunning) deviceTimer=\(monitor.isDeviceTimerRunning) hostReads=\(monitor.extras.hostReadCount) linkReads=\(monitor.extras.linkReadCount) wifi=\(monitor.extrasStore.readings.wifi != nil) temperatures=\(monitor.extrasStore.readings.temperatures != nil) systemPower=\(monitor.extrasStore.readings.systemPower != nil) accessoryRows=\(accessoryRows) batteryHistory=\(batteryHistory) recorder=\(recording ? "on" : "off") hiddenRecorderReads=\(hiddenRecorderReads)\(customDemandSuffix)")
                    finishSmoke(success: checks && stopped && recorderOK)
                }
            }
        }
    }

    private func finishSmoke(success: Bool) {
        applicationWillTerminate(Notification(name: NSApplication.willTerminateNotification))
        print("UI_SMOKE_RESULT success=\(success)")
        fflush(stdout)
        exit(success ? 0 : 1)
    }

    /// Renders this app's own SwiftUI view only. It never captures the user's desktop.
    /// With no page, no devices and no fixture the live monitor is rendered; otherwise a
    /// separate, non-sampling model seeded with the current data (or with `PreviewFixtures`)
    /// shows the requested tab, so the live model's sampling and device reads are never touched.
    private func renderPreview(to path: String, page: MonitorPage?, devices: DeviceSnapshot? = nil,
                               fixture: Bool = false, dark: Bool = false) -> Bool {
        let previewMonitor: MonitorModel
        let previewBattery: BatteryModel
        if fixture {
            previewBattery = BatteryModel(read: { PreviewFixtures.battery })
            previewMonitor = MonitorModel(initialDevices: devices ?? PreviewFixtures.devices,
                                          initialSystem: PreviewFixtures.system,
                                          initialProcesses: PreviewFixtures.processes,
                                          extras: PreviewFixtures.extras,
                                          usesDeviceMonitor: false, previewSampling: true,
                                          initialRecorded: PreviewFixtures.recorded)
            previewMonitor.battery = previewBattery
            previewMonitor.page = page ?? .system
        } else if page != nil || devices != nil {
            previewBattery = model
            previewMonitor = MonitorModel(initialDevices: devices ?? monitor.devices, initialSystem: monitor.system,
                                          initialProcesses: monitor.processStore.snapshot,
                                          extras: monitor.extrasStore.readings, usesDeviceMonitor: false,
                                          previewSampling: monitor.isSampling,
                                          initialRecorded: monitor.systemStore.recorded)
            // For the Power tab's value: the preview model is never visible, so it starts no battery timer.
            previewMonitor.battery = model
            previewMonitor.page = page ?? .devices
        } else {
            previewBattery = model
            previewMonitor = monitor
        }
        let harness = HarnessOptions()
        if previewMonitor !== monitor {
            // The Devices tab's peripherals and name choice, as the live panel has them (or the fixture's).
            previewMonitor.seedPeripherals(fixture ? PreviewFixtures.peripherals : monitor.peripheralStore.readings)
            // The activity readings likewise: a preview model never reads them.
            if fixture {
                PreviewFixtures.seedActivity(previewMonitor.activityStore)
            } else {
                previewMonitor.activityStore.publish(monitor.activityStore.readings)
                previewMonitor.activityStore.publish(gpuApps: monitor.activityStore.gpuApps)
                previewMonitor.activityStore.publish(purgeable: monitor.activityStore.purgeable)
            }
            previewMonitor.deviceSettings.setHidesNames(harness.hideNames || monitor.deviceSettings.hidesNames)
            previewMonitor.deviceSettings.setShowsAllBluetooth(fixture || monitor.deviceSettings.showsAllBluetooth)
        }
        let pages = PanelPageStates()
        if let mode = HarnessOptions().memoryView { pages.memory.setMode(mode) }
        if let range = HarnessOptions().chartRange { pages.range.select(range) }
        pages.range.setRecording(recorderSettings.enabled)
        let view = NSHostingView(rootView: MonitorPanel(battery: previewBattery, monitor: previewMonitor,
                                                        launchAtLogin: launchAtLogin, menuBar: menuBar, ui: PanelUIState(),
                                                        pages: pages, togglePin: {}, quit: {},
                                                        fullHeight: harness.previewFullHeight,
                                                        windowColumns: harness.windowColumns)
            .environment(\.colorScheme, dark ? .dark : .light)
            .background(Color(nsColor: .windowBackgroundColor)))
        view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let size = view.fittingSize
        view.frame = NSRect(origin: .zero, size: size)
        view.layoutSubtreeIfNeeded()
        guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
            print("UI_PREVIEW_FAILED bitmap unavailable")
            return false
        }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        // The cached bitmap is in Generic RGB: converted, the PNG's pixels are the sRGB values
        // the tokens are written in, so a colour picked from it compares with them directly.
        guard let data = (bitmap.converting(to: .sRGB, renderingIntent: .default) ?? bitmap)
            .representation(using: .png, properties: [:]) else {
            print("UI_PREVIEW_FAILED PNG encoding")
            return false
        }
        do {
            try data.write(to: URL(fileURLWithPath: path))
            print("UI_PREVIEW_WRITTEN width=\(Int(size.width)) height=\(Int(size.height)) path=\(path)")
            return true
        } catch {
            print("UI_PREVIEW_FAILED \(error.localizedDescription)")
            return false
        }
    }
}
