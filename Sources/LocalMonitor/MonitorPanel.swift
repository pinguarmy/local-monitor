import SwiftUI
import AppKit
import BatteryCore

/// Popover content, 420 × 650: header (36), tab strip (30), the scrolling page (550) and the
/// footer (34).
///
/// Observation is deliberately narrow. This view observes only `MonitorModel`, which publishes
/// nothing but the selected tab and Low Power Mode, so the chrome is re-evaluated when one of
/// those changes and not when data arrives. Everything that shows data is a child view that
/// observes just the store it draws; the other objects are passed down as plain references,
/// which does not subscribe this view to them.
@MainActor
struct MonitorPanel: View {
    static let size = CGSize(width: 420, height: 650)
    static let headerHeight: CGFloat = 36
    static let tabHeight: CGFloat = 30
    static let footerHeight: CGFloat = 34
    static var viewportHeight: CGFloat { size.height - headerHeight - tabHeight - footerHeight }

    let battery: BatteryModel
    @ObservedObject var monitor: MonitorModel
    let launchAtLogin: LaunchAtLogin
    let menuBar: MenuBarSettings
    let ui: PanelUIState
    let pages: PanelPageStates
    let togglePin: () -> Void
    let quit: () -> Void
    /// Renders the page at its natural height instead of in the 550 pt scroll view (harness
    /// previews of a long page; never in the popover).
    var fullHeight = false
    /// Renders developer mode's panel as its window, this many columns wide (harness previews).
    var windowColumns: Int? = nil

    var body: some View {
        // Developer mode off: exactly the standard panel. On: the custom layout's panel.
        PanelModeSwitch(developer: pages.custom.developer, standard: standard, custom: custom)
    }

    private var custom: some View {
        let columns = windowColumns ?? 4
        return CustomPanel(battery: battery, monitor: monitor, launchAtLogin: launchAtLogin, menuBar: menuBar, ui: ui,
                           pages: pages, custom: pages.custom, layout: pages.custom.layout, togglePin: togglePin, quit: quit,
                           columns: columns, inWindow: windowColumns != nil, fullHeight: fullHeight)
            .frame(width: CustomGrid.panelWidth(columns: columns),
                   height: fullHeight ? nil : (windowColumns == nil ? Self.size.height : CustomPanelWindow.defaultHeight))
    }

    private var standard: some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelHeader(page: monitor.page, lowPower: monitor.lowPower, system: monitor.systemStore, battery: battery,
                        devices: monitor.deviceStore, extras: monitor.extrasStore, ui: ui)
                .frame(height: Self.headerHeight)
            PanelTabs(values: monitor.tabValues, page: monitor.page) { monitor.select($0) }
                .frame(height: Self.tabHeight)
            if fullHeight {
                page.frame(maxWidth: .infinity, alignment: .topLeading)
            } else {
                ScrollView {
                    page.frame(maxWidth: .infinity, alignment: .topLeading)
                }
                // A new identity per tab: the scroll view starts at the top on every switch.
                .id(monitor.page)
                .frame(height: Self.viewportHeight)
            }
            PanelFooter(page: monitor.page, monitor: monitor, battery: battery, launchAtLogin: launchAtLogin,
                        menuBar: menuBar, ui: ui, togglePin: togglePin, quit: quit, custom: pages.custom)
                .frame(height: Self.footerHeight)
        }
        .frame(width: Self.size.width, height: fullHeight ? nil : Self.size.height)
        .background(shortcuts)
        .transaction { $0.animation = nil }
    }

    @ViewBuilder
    private var page: some View {
        switch monitor.page {
        case .system:
            SystemPageView(store: monitor.systemStore, processes: monitor.processStore, extras: monitor.extrasStore,
                           state: pages.system, hover: pages.hover, ui: ui, range: pages.range) { monitor.select(.memory) }
        case .memory:
            MemoryPageView(store: monitor.systemStore, processes: monitor.processStore, state: pages.memory,
                           hover: pages.hover, ui: ui, range: pages.range)
        case .power:
            PowerPageView(battery: battery, power: monitor.powerStore, extras: monitor.extrasStore, hover: pages.hover, ui: ui)
        case .devices:
            DevicesPageView(store: monitor.deviceStore, extras: monitor.extrasStore, peripherals: monitor.peripheralStore,
                            settings: monitor.deviceSettings, ui: ui) { monitor.setShowsAllBluetooth($0) }
        }
    }

    /// Invisible buttons that carry ⌘1…⌘4.
    private var shortcuts: some View {
        ZStack {
            ForEach(MonitorPage.allCases, id: \.self) { page in
                Button(page.label) { monitor.select(page) }
                    .keyboardShortcut(KeyEquivalent(Character("\(page.index + 1)")), modifiers: .command)
            }
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

/// Shows the standard panel or developer mode's, following the switch.
@MainActor
private struct PanelModeSwitch<Standard: View, Custom: View>: View {
    @ObservedObject var developer: DeveloperModeSettings
    let standard: Standard
    let custom: Custom

    var body: some View {
        if developer.enabled { custom } else { standard }
    }
}

/// The per-tab UI state objects, owned by `AppDelegate` for the life of the app.
@MainActor
final class PanelPageStates {
    let system = SystemPageState()
    let memory = MemoryPageState()
    let hover = ChartHoverState()
    /// The chart range of the System and Memory tabs.
    let range = ChartRangeState()
    /// Developer mode and its custom layout.
    let custom = CustomPanelState()

    /// The pointer is no longer over what it was over: the panel closed or the tab changed.
    /// Hover read-outs and the hovered table row are cleared (the views get no "ended" event
    /// for a pointer that rests while its chart or row leaves the screen).
    func pointerLeft() {
        hover.clear()
        memory.setHovered(nil)
    }
}

/// "Local Monitor", the machine chip (click copies a summary) and the live state.
@MainActor
struct PanelHeader: View {
    let page: MonitorPage
    let lowPower: Bool
    let system: SystemStore
    let battery: BatteryModel
    let devices: DeviceStore
    @ObservedObject var extras: ExtrasStore
    let ui: PanelUIState
    /// Developer mode: the live state of what the blocks read, and the button that opens the
    /// panel's window.
    var demand: SamplingDemand? = nil
    var openWindow: (() -> Void)? = nil
    @DSTheme() private var palette

    var body: some View {
        let host = extras.readings.host
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            DSType.text(L10n.productName, .deviceName, .ink1, in: palette)
                .dsSingleLine()
                .accessibilityAddTraits(.isHeader)
            if let chip = PanelChromeModel.chip(facts: .current, host: host) {
                DSType.text(chip, .meta, .ink2, in: palette)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .copyOnClick(PanelChromeModel.copySummary(facts: .current, host: host), ui)
                    .help(L10n.copyMachineSummary)
            }
            Spacer(minLength: 4)
            LiveStateView(page: page, lowPower: lowPower, sampling: system.sampling, battery: battery, devices: devices,
                          demand: demand)
            if let openWindow {
                Button(action: openWindow) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(palette.color(.ink2))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: L10n.openInWindow))
                .help(L10n.openInWindow)
            }
        }
        .padding(.horizontal, DSGrid.inset)
        .padding(.top, 4)
    }
}

/// A 6 × 6 square (accent while reading, ink3 when paused) and "live · 2 s". Observes the
/// state that decides it (the sampling flag, not the system store, which publishes every
/// sample); the square never pulses.
@MainActor
private struct LiveStateView: View {
    let page: MonitorPage
    let lowPower: Bool
    @ObservedObject var sampling: SamplingFlag
    let battery: BatteryModel
    @ObservedObject var devices: DeviceStore
    var demand: SamplingDemand? = nil
    @DSTheme() private var palette

    var body: some View {
        let interval: TimeInterval? = {
            if let demand {
                if demand.system && !sampling.isOn { return nil }
                return PanelChromeModel.liveInterval(demand: demand, lowPower: lowPower,
                                                     hasBattery: battery.snapshot.availability != .absent,
                                                     deviceIssue: devices.snapshot?.issue)
            }
            switch page {
            case .system, .memory:
                return sampling.isOn
                    ? PanelChromeModel.liveInterval(page: page, lowPower: lowPower, hasBattery: false, deviceIssue: nil) : nil
            case .power:
                return PanelChromeModel.liveInterval(page: page, lowPower: lowPower,
                                                     hasBattery: battery.snapshot.availability != .absent, deviceIssue: nil)
            case .devices:
                return PanelChromeModel.liveInterval(page: page, lowPower: lowPower, hasBattery: false,
                                                     deviceIssue: devices.snapshot?.issue)
            }
        }()
        HStack(alignment: .center, spacing: 5) {
            RoundedRectangle(cornerRadius: 1)
                .fill(palette.color(interval == nil ? .ink3 : .accent))
                .frame(width: 6, height: 6)
            DSType.text(PanelChromeModel.liveState(interval: interval), .meta, .ink2, in: palette).dsSingleLine()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: PanelChromeModel.liveState(interval: interval)))
    }
}

/// The tab strip; observes only the tab values, which publish when a whole number changes.
@MainActor
private struct PanelTabs: View {
    @ObservedObject var values: TabValuesStore
    let page: MonitorPage
    let select: (MonitorPage) -> Void

    var body: some View {
        DSTabStrip(tabs: PanelChromeModel.tabs(values.values), selection: page.index) { index in
            if let page = MonitorPage.at(index: index) { select(page) }
        }
    }
}

/// Key hints (⌘R Refresh, ⌘P Pin, ⌘Q Quit), the "local · read-only" caption (or what was
/// just copied) and the ellipsis menu.
@MainActor
struct PanelFooter: View {
    let page: MonitorPage
    let monitor: MonitorModel
    let battery: BatteryModel
    let launchAtLogin: LaunchAtLogin
    let menuBar: MenuBarSettings
    @ObservedObject var ui: PanelUIState
    let togglePin: () -> Void
    let quit: () -> Void
    /// Developer mode's caption in place of "local · read-only": what the visible tab reads,
    /// in forms from the longest to the shortest; the first that fits shows, the first is the
    /// tooltip.
    var caption: [String]? = nil
    var custom: CustomPanelState? = nil
    @DSTheme() private var palette

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            DSKeycapHint(key: "⌘R", label: L10n.refresh) { monitor.refreshVisiblePage() }
                .keyboardShortcut("r", modifiers: .command)
            DSKeycapHint(key: "⌘P", label: L10n.pin, inverted: ui.pinned, action: togglePin)
                .keyboardShortcut("p", modifiers: .command)
            DSKeycapHint(key: "⌘Q", label: L10n.quit, action: quit)
                .keyboardShortcut("q", modifiers: .command)
            Spacer(minLength: 4)
            if let caption, let first = caption.first, ui.copied == nil {
                ViewThatFits(in: .horizontal) {
                    ForEach(caption.indices, id: \.self) { index in
                        DSType.text(caption[index], .meta, .ink3, in: palette).lineLimit(1)
                    }
                }
                .help(first)
            } else {
                DSType.text(ui.copied.map { L10n.copied($0) } ?? L10n.panelBadge, .meta, .ink3, in: palette)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            MoreMenuButton(launchAtLogin: launchAtLogin, menuBar: menuBar, recorder: monitor.recorderSettings, custom: custom)
        }
        .padding(.horizontal, DSGrid.inset)
        .frame(maxHeight: .infinity)
        .background(alignment: .top) { DSRule() }
    }
}

/// The ellipsis: a plain button that pops an `NSMenu` built when it is clicked, so no AppKit
/// control sits in the panel on its first open. Menu bar style, Launch at Login, version.
@MainActor
private struct MoreMenuButton: View {
    let launchAtLogin: LaunchAtLogin
    let menuBar: MenuBarSettings
    let recorder: RecorderSettings?
    var custom: CustomPanelState? = nil
    @DSTheme() private var palette

    var body: some View {
        Button {
            MoreMenu.shared.popUp(launchAtLogin: launchAtLogin, menuBar: menuBar, recorder: recorder, custom: custom)
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 15))
                .foregroundColor(palette.color(.ink2))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: L10n.moreMenu))
        .help(L10n.moreMenu)
    }
}

/// Builds and shows the ellipsis menu at the pointer. Items act through this object.
@MainActor
final class MoreMenu: NSObject {
    static let shared = MoreMenu()
    private weak var launchAtLogin: LaunchAtLogin?
    private weak var menuBar: MenuBarSettings?
    private weak var recorder: RecorderSettings?
    private weak var custom: CustomPanelState?

    /// The menu for the current state; exposed so the checks can read its items.
    func makeMenu(launchAtLogin: LaunchAtLogin, menuBar: MenuBarSettings, recorder: RecorderSettings? = nil,
                  custom: CustomPanelState? = nil) -> NSMenu {
        self.launchAtLogin = launchAtLogin
        self.menuBar = menuBar
        self.recorder = recorder
        self.custom = custom
        let menu = NSMenu()
        menu.autoenablesItems = false
        let title = NSMenuItem(title: L10n.menuBarShows, action: nil, keyEquivalent: "")
        title.isEnabled = false
        menu.addItem(title)
        for metric in MenuBarMetric.allCases {
            let item = NSMenuItem(title: metric.label, action: #selector(selectMetric(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = metric.rawValue
            item.state = menuBar.metric == metric ? .on : .off
            item.indentationLevel = 1
            menu.addItem(item)
        }
        menu.addItem(.separator())
        if let recorder {
            let item = NSMenuItem(title: L10n.recordInBackground, action: #selector(toggleRecording), keyEquivalent: "")
            item.target = self
            item.state = recorder.enabled ? .on : .off
            menu.addItem(item)
        }
        if launchAtLogin.isSupported {
            let item = NSMenuItem(title: L10n.launchAtLogin, action: #selector(toggleLaunchAtLogin), keyEquivalent: "")
            item.target = self
            item.state = launchAtLogin.isEnabled ? .on : .off
            menu.addItem(item)
        }
        if let devices = DeviceViewSettings.forMenu {
            let item = NSMenuItem(title: L10n.hideDeviceNames, action: #selector(toggleHideDeviceNames), keyEquivalent: "")
            item.target = self
            item.state = devices.hidesNames ? .on : .off
            menu.addItem(item)
        }
        if let custom { addDeveloperItems(to: menu, custom: custom) }
        if let version = AppInfo.version {
            let item = NSMenuItem(title: L10n.version(version), action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        return menu
    }

    func popUp(launchAtLogin: LaunchAtLogin, menuBar: MenuBarSettings, recorder: RecorderSettings?,
               custom: CustomPanelState? = nil) {
        makeMenu(launchAtLogin: launchAtLogin, menuBar: menuBar, recorder: recorder, custom: custom)
            .popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    /// Developer Mode, and while it is on what it offers: Edit Layout (⌘E), Open in Window,
    /// Copy Layout, Paste Layout, Reset Layout.
    private func addDeveloperItems(to menu: NSMenu, custom: CustomPanelState) {
        menu.addItem(.separator())
        let toggle = NSMenuItem(title: L10n.developerMode, action: #selector(toggleDeveloperMode), keyEquivalent: "")
        toggle.target = self
        toggle.state = custom.developer.enabled ? .on : .off
        menu.addItem(toggle)
        guard custom.developer.enabled else { return }
        let items: [(String, Selector, String)] = [
            (L10n.editLayout, #selector(toggleEditing), "e"),
            (L10n.openInWindow, #selector(openWindow), ""),
            (L10n.copyLayout, #selector(copyLayout), ""),
            (L10n.pasteLayout, #selector(pasteLayout), ""),
            (L10n.resetLayout, #selector(resetLayout), ""),
        ]
        for (title, action, key) in items {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            item.indentationLevel = 1
            if action == #selector(toggleEditing) { item.state = custom.editing ? .on : .off }
            if action == #selector(openWindow) { item.isEnabled = custom.openWindow != nil }
            menu.addItem(item)
        }
    }

    @objc private func toggleDeveloperMode() {
        guard let custom else { return }
        custom.developer.setEnabled(!custom.developer.enabled)
    }

    @objc private func toggleEditing() { custom.map { $0.setEditing(!$0.editing) } }
    @objc private func openWindow() { custom?.openWindow?() }
    @objc private func copyLayout() { custom?.copyLayout() }
    @objc private func pasteLayout() { custom?.pasteLayout() }

    @objc private func resetLayout() {
        custom?.layout.reset()
    }

    @objc private func toggleRecording() {
        guard let recorder else { return }
        recorder.setEnabled(!recorder.enabled)
    }

    @objc private func selectMetric(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let metric = MenuBarMetric(rawValue: raw) else { return }
        menuBar?.select(metric)
    }

    @objc private func toggleLaunchAtLogin() {
        guard let launchAtLogin else { return }
        launchAtLogin.setEnabled(!launchAtLogin.isEnabled)
    }

    @objc private func toggleHideDeviceNames() {
        guard let devices = DeviceViewSettings.forMenu else { return }
        devices.setHidesNames(!devices.hidesNames)
    }
}
