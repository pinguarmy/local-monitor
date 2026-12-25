import AppKit
import SwiftUI

/// Developer mode's window: the custom panel in a plain resizable window, as many columns as
/// its width holds (`CustomGrid.columns`), its frame remembered between launches. While it is
/// on screen, not minimized and not entirely covered, the panel's reads run for it as they do
/// for the popover (`AppDelegate.applyVisibility`).
@MainActor
final class CustomPanelWindow: NSObject, NSWindowDelegate {
    static let defaultHeight: CGFloat = 720
    private static let autosaveName = "CustomPanelWindow"

    private(set) var window: NSWindow?
    /// Set only from the window's own occlusion notifications, as for the popover.
    private var occluded = false
    /// Called when the window shows, closes, is minimized or restored, or is covered.
    var visibilityChanged: () -> Void = {}
    private let makeContent: () -> NSView

    init(makeContent: @escaping () -> NSView) {
        self.makeContent = makeContent
    }

    /// Whether the window shows the panel to someone: on screen, not minimized, not covered.
    var isVisible: Bool {
        guard let window else { return false }
        return window.isVisible && !window.isMiniaturized && !occluded
    }

    func show() {
        let window = prepared()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        visibilityChanged()
    }

    func close() { window?.close() }

    /// The window, made the first time it is needed (also the one a popover detaches into).
    func prepared() -> NSWindow {
        if let window { return window }
        let width = CustomGrid.panelWidth(columns: 8)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: Self.defaultHeight),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = L10n.appName
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: CustomGrid.panelWidth(columns: 4), height: 420)
        window.contentView = makeContent()
        window.center()
        window.setFrameAutosaveName(Self.autosaveName)
        window.delegate = self
        self.window = window
        return window
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window else { return }
        let covered = !window.occlusionState.contains(.visible)
        guard covered != occluded else { return }
        occluded = covered
        visibilityChanged()
    }

    func windowDidMiniaturize(_ notification: Notification) { visibilityChanged() }
    func windowDidDeminiaturize(_ notification: Notification) { visibilityChanged() }

    func windowWillClose(_ notification: Notification) {
        occluded = false
        // Still visible while it closes: read the state on the next turn.
        DispatchQueue.main.async { [weak self] in self?.visibilityChanged() }
    }
}

/// The window's content: the custom panel, as many columns wide as the window holds.
@MainActor
private struct CustomPanelWindowRoot: View {
    let battery: BatteryModel
    /// Observed, as the popover does: Low Power Mode changes the header's interval.
    @ObservedObject var monitor: MonitorModel
    let launchAtLogin: LaunchAtLogin
    let menuBar: MenuBarSettings
    let ui: PanelUIState
    let pages: PanelPageStates
    let quit: () -> Void

    var body: some View {
        GeometryReader { proxy in
            CustomPanel(battery: battery, monitor: monitor, launchAtLogin: launchAtLogin, menuBar: menuBar, ui: ui,
                        pages: pages, custom: pages.custom, layout: pages.custom.layout, togglePin: nil, quit: quit,
                        columns: CustomGrid.columns(width: proxy.size.width), inWindow: true)
                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
        }
    }
}

extension AppDelegate {
    /// Developer mode at launch: the model reads what the custom layout's visible tab needs
    /// (while the mode is on), and the panel can open its window (closed when the mode goes off).
    func setUpDeveloperMode() {
        pages.custom.attach(monitor)
        pages.custom.openWindow = { [weak self] in self?.openCustomWindow() }
        pages.custom.closeWindow = { [weak self] in self?.customWindow.close() }
        customWindow.visibilityChanged = { [weak self] in self?.applyVisibility() }
    }

    func makeCustomWindowContent() -> NSView {
        NSHostingView(rootView: CustomPanelWindowRoot(battery: model, monitor: monitor, launchAtLogin: launchAtLogin,
                                                      menuBar: menuBar, ui: ui, pages: pages, quit: { NSApp.terminate(nil) }))
    }

    /// "Open in Window" and the header's button: the window comes forward, the popover goes.
    func openCustomWindow() {
        customWindow.show()
        if popover.isShown { popover.performClose(nil) }
    }

    /// In developer mode the popover can be dragged off the menu bar: it becomes the window.
    @objc func popoverShouldDetach(_ popover: NSPopover) -> Bool {
        pages.custom.developer.enabled
    }

    @objc func detachableWindow(for popover: NSPopover) -> NSWindow? {
        pages.custom.developer.enabled ? customWindow.prepared() : nil
    }

    @objc func popoverDidDetach(_ popover: NSPopover) {
        applyVisibility()
    }

    // MARK: Harness

    /// `--sampling-test` in developer mode: what the visible tab's blocks need has been read
    /// (and nothing they do not need runs), printed as `SAMPLING_CUSTOM`. Nil in standard mode.
    func customSamplingCheck() -> Bool? {
        guard let demand = monitor.demandOverride else { return nil }
        let system = monitor.systemReadCount >= 2 && monitor.system != nil
        let processes = monitor.processReadCount >= 1
        let devices = monitor.isMonitoringDevices
        let battery = monitor.isBatteryTimerRunning
        let activity = monitor.activity.readCount >= 1 && monitor.activity.isRunning
        print("SAMPLING_CUSTOM demand=\(demand.summary) systemReads=\(monitor.systemReadCount) processReads=\(monitor.processReadCount) deviceSubscription=\(devices) deviceReads=\(monitor.deviceReadCount) peripheralsWatched=\(monitor.isWatchingPeripherals) batteryTimer=\(battery) accessoryTimer=\(monitor.isAccessoryTimerRunning) activityReads=\(monitor.activity.readCount)")
        let hasBattery = model.snapshot.availability != .absent
        return system == demand.system && processes == (demand.processes != nil)
            && devices == (demand.devices || demand.peripherals) && battery == (demand.power && hasBattery)
            && activity == demand.readsActivity
    }

    /// The end of the `SAMPLING_TEST` line in developer mode: " demand=system+devices".
    var customDemandSuffix: String {
        monitor.demandOverride.map { " demand=\($0.summary)" } ?? ""
    }
}

extension SamplingDemand {
    /// "system+processes+devices": the reads the demand stands for; "none" without any.
    var summary: String {
        var parts: [String] = []
        if system { parts.append("system") }
        if let processes { parts.append(processes == .list ? "processList" : "processTops") }
        if link { parts.append("link") }
        if sensors { parts.append("sensors") }
        if power { parts.append("power") }
        if devices { parts.append("devices") }
        if accessories { parts.append("accessories") }
        if peripherals { parts.append("peripherals") }
        if activity { parts.append("activity") }
        if gpuApps { parts.append("gpuApps") }
        if capture { parts.append("capture") }
        if purgeable { parts.append("purgeable") }
        return parts.isEmpty ? "none" : parts.joined(separator: "+")
    }
}
