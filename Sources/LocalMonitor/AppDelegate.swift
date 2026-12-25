import AppKit
import SwiftUI
import Combine
import BatteryCore
import IOKit.ps

/// Status item images, resolved once and reused for the life of the app. Looking a symbol up
/// and composing the battery-with-bolt image on every update is wasted work, and handing the
/// button a new `NSImage` instance for the same picture still makes it redraw.
@MainActor
final class StatusItemImageCache {
    private var symbols: [String: NSImage] = [:]
    /// Names this macOS does not know, so they are not looked up again.
    private var unavailable: Set<String> = []
    private var charging: [String: NSImage] = [:]
    /// System symbol lookups performed so far (tests).
    private(set) var lookupCount = 0

    /// The symbol image for `name`, or nil when this macOS has no such symbol.
    func symbol(_ name: String) -> NSImage? {
        if let image = symbols[name] { return image }
        guard !unavailable.contains(name) else { return nil }
        lookupCount += 1
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) else {
            unavailable.insert(name)
            return nil
        }
        symbols[name] = image
        return image
    }

    /// The first candidate that exists on this system. `NSImage(systemSymbolName:)` returns
    /// nil for names the running macOS does not know, so content rules list fallbacks.
    func firstAvailable(_ names: [String]) -> (name: String, image: NSImage)? {
        for name in names {
            if let image = symbol(name) { return (name: name, image: image) }
        }
        return nil
    }

    /// The image the button shows for `content`: the resolved glyph, with a separate bolt next
    /// to it when charging. `name` is the glyph's symbol name either way.
    func image(for content: StatusItemContent) -> (name: String, image: NSImage)? {
        guard let glyph = firstAvailable(content.symbols) else { return nil }
        guard content.showsChargingIndicator, let bolt = symbol("bolt.fill") else { return glyph }
        if let image = charging[glyph.name] { return (name: glyph.name, image: image) }
        // SF Symbols provides only battery.100.bolt, not per-level bolt variants.
        // Compose the actual battery level with a separate charging indicator.
        let battery = glyph.image
        let image = NSImage(size: StatusItemPresentation.chargingGlyphSize, flipped: false) { _ in
            battery.draw(in: NSRect(x: 0, y: 1, width: 23, height: 12))
            bolt.draw(in: NSRect(x: 25, y: 1, width: 7, height: 12))
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = L10n.chargingIndicator
        charging[glyph.name] = image
        return (name: glyph.name, image: image)
    }

    /// Developer mode's composition: each part as it is drawn on its own (`DSMenuBarComposition`).
    func slots(_ parts: [StatusItemContent]) -> [DSMenuBarComposition.Slot] {
        parts.map { part in
            let glyph = image(for: part)?.image
            return DSMenuBarComposition.Slot(glyph: glyph, glyphWidth: part.glyphWidth ?? glyph?.size.width ?? 0,
                                             graphic: part.graphic, title: part.title)
        }
    }
}

/// Owner of the status item button's tracking area: reports the pointer resting on the item.
/// The pointer must stay for `dwell` before `onDwell` runs, so one that only crosses the item
/// on its way along the menu bar triggers nothing. A click follows the pointer's arrival by
/// a few hundred milliseconds, which leaves room for the dwell and the work it starts.
///
/// Not confirmed on a real menu bar: nobody has yet watched the tracking area of a status item
/// button deliver these events on macOS 27 (the tests drive `pointerEntered` directly). The
/// counters exist so that `--hover-test` can show whether it does.
final class StatusItemHoverObserver: NSResponder {
    static let defaultDwell: TimeInterval = 0.1
    var onDwell: (() -> Void)?
    /// Pointer arrivals seen, and those that stayed for the dwell.
    private(set) var enteredCount = 0
    private(set) var dwellCount = 0
    private let dwell: TimeInterval
    private var pending: DispatchWorkItem?

    init(dwell: TimeInterval = StatusItemHoverObserver.defaultDwell) {
        self.dwell = dwell
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func mouseEntered(with event: NSEvent) { pointerEntered() }
    override func mouseExited(with event: NSEvent) { pointerExited() }

    /// Starts the dwell; entering again restarts it.
    func pointerEntered() {
        enteredCount += 1
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pending = nil
            self.dwellCount += 1
            self.onDwell?()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + dwell, execute: work)
    }

    /// The pointer left before the dwell elapsed: nothing is reported.
    func pointerExited() {
        pending?.cancel()
        pending = nil
    }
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
    /// Menu bar choice; `--menu-bar-metric` and `--menu-bar-items` override it for one run without persisting.
    lazy var menuBar: MenuBarSettings = MenuBarSettings(hasBattery: self.model.snapshot.availability != .absent,
                                                        override: HarnessOptions().menuBarMetric,
                                                        itemsOverride: HarnessOptions().menuBarItems)
    /// "Record in Background"; `--recorder on|off` overrides it for one run without persisting.
    lazy var recorderSettings = RecorderSettings(override: HarnessOptions().recorder)
    private var recorderObserver: AnyCancellable?
    /// Pin and copy feedback, and the per-tab UI state; session only, never persisted.
    let ui = PanelUIState()
    let pages = PanelPageStates()
    /// Whether anything on screen can be seen at all (Mac, display, screen lock, session).
    private(set) var suspension = PanelSuspension()
    private(set) var item: NSStatusItem?
    /// SF Symbol name currently shown in the status item, nil when no glyph resolved.
    private(set) var statusGlyphName: String?
    /// What the button currently shows; nil until the first update.
    private var appliedStatus: StatusItemContent?
    /// Updates that touched the button. Each costs about 30 ms of CPU on an M2 (the redraw and
    /// the menu bar's copies of the item), so `--bench` reports how many fell in its window.
    private(set) var statusUpdateCount = 0
    private let statusImages = StatusItemImageCache()
    let hoverObserver = StatusItemHoverObserver()
    /// The panel's view hierarchy has been built and laid out once (by `prewarmPanel` or a show).
    private(set) var panelIsWarm = false
    let popover = NSPopover()
    /// Developer mode's window (`CustomPanelWindow`); its NSWindow is made when first shown.
    lazy var customWindow = CustomPanelWindow { [unowned self] in self.makeCustomWindowContent() }
    /// The image currently on the button for a graphic style, so an equal graphic is not drawn twice.
    private var appliedGraphic: MenuBarGraphic?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var lockObservers: [NSObjectProtocol] = []
    private var powerModeObserver: NSObjectProtocol?
    private var changeObserver: AnyCancellable?
    private var metricObserver: AnyCancellable?
    private var itemsObserver: AnyCancellable?
    private var developerObserver: AnyCancellable?
    private var loadObserver: AnyCancellable?
    private var pageObserver: AnyCancellable?
    private var occlusionObserver: NSObjectProtocol?
    /// The shown panel's window is entirely hidden: a pinned panel left on another Space,
    /// behind a full-screen app or under the screen saver. Set only from the window's own
    /// occlusion notifications while the panel is shown.
    private(set) var panelOccluded = false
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
            // Set once: tabular digits keep the title's width independent of the digits shown.
            button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            hoverObserver.onDwell = { [weak self] in self?.prewarmPanel() }
            button.addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                                  owner: hoverObserver, userInfo: nil))
        }
        popover.behavior = .transient
        popover.delegate = self
        monitor.battery = model
        monitor.recorderSettings = recorderSettings
        popover.contentViewController = NSHostingController(rootView: MonitorPanel(
            battery: model, monitor: monitor, launchAtLogin: launchAtLogin, menuBar: menuBar, ui: ui, pages: pages,
            togglePin: { [weak self] in self?.togglePin() }, quit: { NSApp.terminate(nil) }))
        popover.contentSize = MonitorPanel.size
        changeObserver = model.$snapshot.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.updateStatus() }
        }
        // @Published emits before the new value is stored; read it on the next main-queue turn.
        metricObserver = menuBar.$metric.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.menuBarMetricChanged() }
        }
        itemsObserver = menuBar.$composed.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.menuBarMetricChanged() }
        }
        developerObserver = pages.custom.developer.$enabled.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.menuBarMetricChanged() }
        }
        loadObserver = monitor.menuBar.$readings.sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.updateStatus() }
        }
        pageObserver = monitor.$page.removeDuplicates().dropFirst().sink { [weak self] _ in
            MainActor.assumeIsolated { self?.pages.pointerLeft() }
        }
        powerSource = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            let delegate = Unmanaged<AppDelegate>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor [weak delegate] in delegate?.schedulePowerRefresh() }
        }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
        if let powerSource { CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .commonModes) }
        observeVisibility()
        powerModeObserver = NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in self?.applyVisibility() }
        }
        recorderObserver = recorderSettings.$enabled.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { [weak self] in self?.applyRecorderSetting() }
        }
        applyRecorderSetting()
        setUpDeveloperMode()
        MenuBarSettings.forPinKeys = menuBar
        monitor.setMenuBarItems(menuBarItems)
        updateStatus()
        renderMenuBarIfRequested()
        startHarnessIfRequested()
    }

    /// What the menu bar shows, left to right: developer mode's composition, otherwise the one style.
    var menuBarItems: [MenuBarMetric] { menuBar.shown(developerMode: pages.custom.developer.enabled) }

    /// Record in Background on or off.
    private func applyRecorderSetting() {
        let enabled = recorderSettings.enabled
        monitor.setRecording(enabled)
        pages.range.setRecording(enabled)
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

    func popoverDidClose(_ notification: Notification) {
        stopObservingOcclusion()
        // Developer mode's window may still show the panel; otherwise everything stops.
        if customWindow.isVisible { applyVisibility() } else { monitor.stop() }
        // A popover dragged off the menu bar closes before its window is on screen: asked again
        // on the next turn, or the window would wait for another event to start reading.
        if pages.custom.developer.enabled {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.applyVisibility() }
            }
        }
        pages.memory.releaseOrder()
        pages.pointerLeft()
    }

    /// Sleep, display sleep, screen lock and fast user switching: while any of them holds,
    /// nothing on screen can be seen, so the panel and the menu bar item stop reading. Record in
    /// Background stops only while the Mac itself sleeps.
    private func observeVisibility() {
        let workspace = NSWorkspace.shared.notificationCenter
        let events: [(Notification.Name, PanelSuspension.Event)] = [
            (NSWorkspace.willSleepNotification, .willSleep), (NSWorkspace.didWakeNotification, .didWake),
            (NSWorkspace.screensDidSleepNotification, .screensDidSleep),
            (NSWorkspace.screensDidWakeNotification, .screensDidWake),
            (NSWorkspace.sessionDidResignActiveNotification, .sessionResigned),
            (NSWorkspace.sessionDidBecomeActiveNotification, .sessionBecameActive),
        ]
        workspaceObservers = events.map { name, event in
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.visibilityEvent(event) }
            }
        }
        let distributed = DistributedNotificationCenter.default()
        let lock: [(String, PanelSuspension.Event)] = [("com.apple.screenIsLocked", .screenLocked),
                                                        ("com.apple.screenIsUnlocked", .screenUnlocked)]
        lockObservers = lock.map { name, event in
            distributed.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.visibilityEvent(event) }
            }
        }
    }

    func visibilityEvent(_ event: PanelSuspension.Event) {
        let previous = suspension
        suspension.apply(event)
        if event == .didWake { model.refresh() }
        // The Mac falling asleep behind a locked screen changes nothing on screen, but it stops
        // the recorder.
        guard suspension.isSuspended != previous.isSuspended || suspension.systemAsleep != previous.systemAsleep else { return }
        applyVisibility()
    }

    /// Sampling follows what can really be seen: the panel only while it is shown (in the
    /// popover, or in developer mode's window), its window is not entirely hidden and nothing
    /// suspends the session; the menu bar item only while nothing does.
    func applyVisibility() {
        let suspended = suspension.isSuspended
        let seen = PanelVisibility.samples(shown: popover.isShown, occluded: panelOccluded, suspended: suspended)
            || PanelVisibility.samples(shown: customWindow.isVisible, occluded: false, suspended: suspended)
        // First what can be seen, so a recorder that starts again on wake knows whether the menu
        // bar is there to be fed.
        monitor.updateVisibility(seen, sleeping: suspended)
        monitor.setRecorderSuspended(suspension.systemAsleep)
    }

    /// Follows the shown panel's window: a pinned panel stays "shown" on another Space, behind
    /// a full-screen app or under the screen saver, and must not keep reading there
    /// (FINAL-SPEC O4). Only a change reported by the window counts, so the panel is never
    /// stopped by a state read before the window server has drawn it.
    private func observeOcclusion() {
        stopObservingOcclusion()
        guard let window = popover.contentViewController?.view.window else { return }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let window = self.popover.contentViewController?.view.window else { return }
                let occluded = !window.occlusionState.contains(.visible)
                guard occluded != self.panelOccluded else { return }
                self.panelOccluded = occluded
                // A panel opened while the app launches is never shown (`togglePanel`); its
                // sampling is the harness's to measure, not the window's to stop.
                if self.popover.isShown { self.applyVisibility() }
            }
        }
    }

    private func stopObservingOcclusion() {
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        panelOccluded = false
    }

    /// ⌘P: a pinned panel does not close when it loses focus. Sampling still follows visibility.
    func togglePin() {
        ui.setPinned(!ui.pinned)
        popover.behavior = ui.pinned ? .applicationDefined : .transient
    }

    /// The style, developer mode's composition or developer mode itself changed.
    private func menuBarMetricChanged() {
        monitor.setMenuBarItems(menuBarItems)
        updateStatus()
    }

    /// All content decisions come from `StatusItemPresentation`; this only applies them, and
    /// only the parts that changed. Assigning the button's image or title schedules a redraw
    /// of the status item even when the new value equals the old one, and that redraw (about
    /// 25 ms of CPU on an M2, measured) is nearly the whole cost of an update; the tooltip and
    /// the accessibility value are cheap. So an update with nothing new must not touch the
    /// button at all, and one with a new number must not also replace the image.
    private func updateStatus() {
        guard let button = item?.button else { return }
        let items = menuBarItems
        // Readings of other styles (an update before the model has followed a change) are not these.
        let readings = monitor.menuBarItems == items ? monitor.menuBar.readings : nil
        let content = StatusItemPresentation.content(items: items, battery: model.snapshot, readings: readings)
        let changes = StatusItemPresentation.changes(from: appliedStatus, to: content)
        guard !changes.isEmpty else { return }
        appliedStatus = content
        statusUpdateCount += 1
        if changes.contains(.image) {
            if !content.parts.isEmpty {
                // Developer mode's composition: one image, new only when a part changed.
                appliedGraphic = nil
                button.image = DSMenuBarComposition.image(statusImages.slots(content.parts))
                statusGlyphName = "composed:" + items.map { $0.rawValue }.joined(separator: "+")
            } else if let graphic = content.graphic {
                // A new image only when the quantised content changed (`changes` compared it).
                if graphic != appliedGraphic { button.image = graphic.image }
                appliedGraphic = graphic
                statusGlyphName = "graphic:\(items.first?.rawValue ?? "")"
            } else {
                appliedGraphic = nil
                let resolved = statusImages.image(for: content)
                statusGlyphName = resolved?.name
                if button.image !== resolved?.image { button.image = resolved?.image }
            }
        }
        if changes.contains(.image) || changes.contains(.title) {
            let layout = StatusItemPresentation.layout(title: content.title, hasGlyph: statusGlyphName != nil)
            if button.title != layout.title { button.title = layout.title }
            let position: NSControl.ImagePosition
            switch layout.image {
            case .imageOnly: position = .imageOnly
            case .imageLeading: position = .imageLeading
            case .titleOnly: position = .noImage
            }
            if button.imagePosition != position { button.imagePosition = position }
        }
        if changes.contains(.toolTip) { button.toolTip = content.toolTip }
        if changes.contains(.accessibilityValue) { button.setAccessibilityValue(content.accessibilityValue) }
    }

    /// Builds the panel's view hierarchy and runs its first layout before the first click.
    /// The first `popover.show` otherwise does this inside the click (the largest part of the
    /// time to open the panel for the first time). Called when the pointer rests on the status
    /// item, so a Mac where the panel is never opened pays neither the time nor the memory
    /// (measured on an M2: about 70 ms of main-thread work and 4.5 MB, against 30 to 40 ms
    /// saved on the first click; warming at launch instead would charge every user that
    /// memory for a saving that happens once per launch).
    /// The saving exists only if the hover is delivered (see `StatusItemHoverObserver`): a
    /// first click that nothing announced takes as long as it did without this.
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
        monitor.updateVisibility(!suspension.isSuspended, sleeping: suspension.isSuspended)
        // Accessory apps launched in the background must activate on an explicit click,
        // otherwise a transient popover can dismiss immediately before accepting input.
        NSApp.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
        observeOcclusion()
        panelIsWarm = true
        // `popover.isShown` is deliberately not consulted here. `--sampling-test` opens the
        // panel while the app is still launching, when AppKit does not show the popover at all
        // (isShown stays false), and it measures the sampling that this call starts.
        // `popoverDidClose` stops sampling after a real show.
        //
        // Refreshed after the panel is on screen; neither call blocks (both read on their own
        // queues and publish when done), so a click never waits for IOKit or ServiceManagement.
        model.refresh()
        launchAtLogin.reload()
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
        monitor.stopRecorder()
        pendingPowerRefresh?.cancel()
        pendingPowerRefresh = nil
        if let powerSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .commonModes)
            CFRunLoopSourceInvalidate(powerSource)
            self.powerSource = nil
        }
        workspaceObservers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        lockObservers.forEach { DistributedNotificationCenter.default().removeObserver($0) }
        if let powerModeObserver { NotificationCenter.default.removeObserver(powerModeObserver) }
        if let item { NSStatusBar.system.removeStatusItem(item) }
    }
}
