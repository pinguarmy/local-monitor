import AppKit
import SwiftUI
import Combine
import BatteryCore
import IOKit.ps

/// Resolves the first SF Symbol that exists on this system from a fallback list.
/// `NSImage(systemSymbolName:)` returns nil for names the running macOS does not know.
enum StatusItemGlyph {
    static func firstAvailable(_ names: [String], accessibilityDescription: String? = nil) -> (name: String, image: NSImage)? {
        for name in names {
            if let image = NSImage(systemSymbolName: name, accessibilityDescription: accessibilityDescription) {
                return (name: name, image: image)
            }
        }
        return nil
    }
}

/// Owner of the status item button's tracking area: reports the pointer arriving over the item.
private final class StatusItemHoverObserver: NSResponder {
    var onEnter: (() -> Void)?

    override func mouseEntered(with event: NSEvent) { onEnter?() }
    override func mouseExited(with event: NSEvent) {}
}

/// Menu bar item, popover and system event wiring. Launch-argument test modes live in
/// AppDelegate+Harness.swift.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    /// The first read happens here, synchronously (a few milliseconds): the status item and
    /// the menu bar default need it at launch. Every later read runs off the main thread.
    let model = BatteryModel(readsInBackground: true)
    let monitor = MonitorModel()
    let launchAtLogin = LaunchAtLogin()
    /// Menu bar choice; `--menu-bar-metric` overrides it for one run without persisting.
    lazy var menuBar: MenuBarSettings = MenuBarSettings(hasBattery: self.model.snapshot.availability != .absent,
                                                        override: HarnessOptions().menuBarMetric)
    let loadSampler = LoadSampler()
    private(set) var item: NSStatusItem?
    /// SF Symbol name currently shown in the status item, nil when no glyph resolved.
    private(set) var statusGlyphName: String?
    private let hoverObserver = StatusItemHoverObserver()
    /// The panel's view hierarchy has been built and laid out once (by `prewarmPanel` or a show).
    private(set) var panelIsWarm = false
    let popover = NSPopover()
    private var wakeObserver: NSObjectProtocol?
    private var sleepObserver: NSObjectProtocol?
    private var powerModeObserver: NSObjectProtocol?
    private var changeObserver: AnyCancellable?
    private var metricObserver: AnyCancellable?
    private var loadObserver: AnyCancellable?
    private(set) var powerSource: CFRunLoopSource?
    private var pendingPowerRefresh: DispatchWorkItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        self.item = item
        if let button = item.button {
            button.target = self
            button.action = #selector(togglePanel)
            button.sendAction(on: [.leftMouseUp])
            button.setAccessibilityLabel(L10n.appName)
            hoverObserver.onEnter = { [weak self] in self?.prewarmPanel() }
            button.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                                  owner: hoverObserver, userInfo: nil))
        }
        popover.behavior = .transient
        popover.delegate = self
        monitor.battery = model
        popover.contentViewController = NSHostingController(rootView: MonitorPanel(
            battery: model, monitor: monitor, launchAtLogin: launchAtLogin, menuBar: menuBar) { NSApp.terminate(nil) })
        popover.contentSize = NSSize(width: 420, height: 650)
        changeObserver = model.$snapshot.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.updateStatus() }
        }
        // @Published emits before the new value is stored; read it on the next main-queue turn.
        metricObserver = menuBar.$metric.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.menuBarMetricChanged() }
        }
        loadObserver = loadSampler.$sample.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.updateStatus() }
        }
        powerSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor [weak delegate] in delegate?.schedulePowerRefresh() }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let powerSource { CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .commonModes) }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.model.refresh()
                self.monitor.updateVisibility(self.popover.isShown)
                self.loadSampler.setSleeping(false)
            }
        }
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.monitor.updateVisibility(false, sleeping: true)
                self.loadSampler.setSleeping(true)
            }
        }
        powerModeObserver = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.monitor.updateVisibility(self.popover.isShown)
                self.loadSampler.powerStateChanged()
            }
        }
        loadSampler.update(metric: menuBar.metric)
        updateStatus()
        startHarnessIfRequested()
    }

    private func schedulePowerRefresh() {
        guard pendingPowerRefresh == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingPowerRefresh = nil
            self.model.refresh()
        }
        pendingPowerRefresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func popoverDidClose(_ notification: Notification) { monitor.stop() }

    private func menuBarMetricChanged() {
        loadSampler.update(metric: menuBar.metric)
        updateStatus()
    }

    /// All content decisions come from `StatusItemPresentation`; this only applies them.
    private func updateStatus() {
        guard let button = item?.button else { return }
        let content = StatusItemPresentation.content(metric: menuBar.metric, battery: model.snapshot, load: loadSampler.sample)
        let resolved = StatusItemGlyph.firstAvailable(content.symbols, accessibilityDescription: content.accessibilityValue)
        statusGlyphName = resolved?.name
        let glyph = resolved?.image
        button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        if content.showsChargingIndicator, let glyph,
           let bolt = NSImage(systemSymbolName: "bolt.fill", accessibilityDescription: L10n.chargingIndicator) {
            // SF Symbols provides only battery.100.bolt, not per-level bolt variants.
            // Compose the actual battery level with a separate charging indicator.
            let image = NSImage(size: NSSize(width: 32, height: 14), flipped: false) { _ in
                glyph.draw(in: NSRect(x: 0, y: 1, width: 23, height: 12))
                bolt.draw(in: NSRect(x: 25, y: 1, width: 7, height: 12))
                return true
            }
            image.isTemplate = true
            button.image = image
        } else {
            button.image = glyph
        }
        let layout = StatusItemPresentation.layout(title: content.title, hasGlyph: glyph != nil)
        button.title = layout.title
        switch layout.image {
        case .imageOnly: button.imagePosition = .imageOnly
        case .imageLeading: button.imagePosition = .imageLeading
        case .titleOnly: button.imagePosition = .noImage
        }
        button.toolTip = content.toolTip
        button.setAccessibilityValue(content.accessibilityValue)
    }

    /// Builds the panel's view hierarchy and runs its first layout before the first click.
    /// The first `popover.show` otherwise does this inside the click (the largest part of the
    /// time to open the panel for the first time). Called when the pointer reaches the status
    /// item, so a Mac where the panel is never opened pays neither the time nor the memory.
    /// Does nothing once the panel has been laid out, by this or by an actual show.
    func prewarmPanel() {
        guard !panelIsWarm, !popover.isShown, let view = popover.contentViewController?.view else { return }
        panelIsWarm = true
        view.frame = NSRect(origin: .zero, size: popover.contentSize)
        view.layoutSubtreeIfNeeded()
    }

    @objc func togglePanel() {
        guard let button = item?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
            return
        }
        // Sampling starts before the popover is shown, so the first system read runs on its
        // queue while the main thread lays the panel out, instead of after it.
        monitor.updateVisibility(true)
        // Accessory apps launched in the background must activate on an explicit click,
        // otherwise a transient popover can dismiss immediately before accepting input.
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        panelIsWarm = true
        guard popover.isShown else {
            monitor.stop()
            return
        }
        // Refreshed after the panel is on screen; neither call blocks (both read on their own
        // queues and publish when done), so a click never waits for IOKit or ServiceManagement.
        model.refresh()
        launchAtLogin.reload()
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
        loadSampler.stop()
        pendingPowerRefresh?.cancel()
        pendingPowerRefresh = nil
        if let powerSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .commonModes)
            CFRunLoopSourceInvalidate(powerSource)
            self.powerSource = nil
        }
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let sleepObserver { NSWorkspace.shared.notificationCenter.removeObserver(sleepObserver) }
        if let powerModeObserver { NotificationCenter.default.removeObserver(powerModeObserver) }
        if let item { NSStatusBar.system.removeStatusItem(item) }
    }
}
