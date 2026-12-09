import SwiftUI
import BatteryCore

/// Popover content: title, tab picker, the scrolling tab content and the footer.
///
/// Observation is deliberately narrow. This view observes only `MonitorModel`, which publishes
/// nothing but the selected tab and Low Power Mode, so the chrome is re-evaluated when one of
/// those changes and not when data arrives. Everything that shows data is a child view observing just the store it
/// displays: `SystemSection` the `SystemStore`, `BatterySection` the `BatteryModel`,
/// `DevicesSection` the `DeviceStore`, and the footer's caption, Refresh button and "more"
/// menu each their own inputs. The other objects are passed down as plain references, which
/// does not subscribe this view to them.
@MainActor
struct MonitorPanel: View {
    let battery: BatteryModel
    @ObservedObject var monitor: MonitorModel
    let launchAtLogin: LaunchAtLogin
    let menuBar: MenuBarSettings
    let quit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(L10n.appName).font(.system(size: 17, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(L10n.panelBadge).font(.caption).foregroundStyle(.secondary)
            }
            Picker(L10n.pagePickerLabel, selection: $monitor.page) {
                ForEach(MonitorPage.allCases, id: \.self) { page in Text(page.label).tag(page) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .background(pageShortcuts)
            .onChange(of: monitor.page) { page in
                monitor.pageChanged()
                if page == .battery { battery.refresh() }
            }
            PanelContent(page: monitor.page, battery: battery, systemStore: monitor.systemStore,
                         deviceStore: monitor.deviceStore)
            Divider()
            PanelFooter(page: monitor.page, lowPower: monitor.lowPower, monitor: monitor, battery: battery,
                        launchAtLogin: launchAtLogin, menuBar: menuBar, quit: quit)
        }
        .padding(18)
        .frame(width: PanelLayout.panelWidth)
        .frame(minHeight: PanelLayout.panelMinHeight,
               idealHeight: PanelLayout.panelIdealHeight,
               maxHeight: PanelLayout.panelMaxHeight)
    }

    /// Invisible buttons behind the picker that carry the ⌘1 / ⌘2 / ⌘3 tab shortcuts.
    private var pageShortcuts: some View {
        ZStack {
            Button(MonitorPage.system.label) { monitor.page = .system }
                .keyboardShortcut("1", modifiers: .command)
            Button(MonitorPage.battery.label) { monitor.page = .battery }
                .keyboardShortcut("2", modifiers: .command)
            Button(MonitorPage.devices.label) { monitor.page = .devices }
                .keyboardShortcut("3", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }
}

/// The scrolling tab content. Observes `DeviceStore` because the scroll position rule depends
/// on the device status and count (`PanelLayout.scrollIdentity`); device reads are rare and
/// happen only on the Devices tab. System samples and battery refreshes do not reach this view:
/// each section observes its own store.
@MainActor
private struct PanelContent: View {
    let page: MonitorPage
    let battery: BatteryModel
    let systemStore: SystemStore
    @ObservedObject var deviceStore: DeviceStore

    /// Top anchor of the content, used with ScrollViewReader to scroll back to the top.
    private let scrollTopID = "monitor-panel-scroll-top"

    /// Current scroll identity: switching tabs or a device status/count change scrolls to the top.
    private var scrollIdentity: PanelLayout.ScrollIdentity {
        PanelLayout.scrollIdentity(page: page, devices: deviceStore.snapshot)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    switch page {
                    case .system: SystemSection(store: systemStore)
                    case .battery: BatterySection(model: battery)
                    case .devices: DevicesSection(store: deviceStore)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 2)
                .id(scrollTopID)
            }
            .frame(minHeight: PanelLayout.viewportMinHeight,
                   idealHeight: PanelLayout.viewportIdealHeight,
                   maxHeight: PanelLayout.viewportMaxHeight)
            // A new identity rebuilds the scroll view, which naturally starts at the top;
            // no scroll offset is kept across tabs.
            .id(scrollIdentity)
            .onChange(of: scrollIdentity) { _ in
                proxy.scrollTo(scrollTopID, anchor: .top)
            }
        }
    }
}

/// Footer row: sampling caption, Refresh, Quit and the "more" menu. Holds no observed state of
/// its own; each part that depends on data is its own small view.
@MainActor
private struct PanelFooter: View {
    let page: MonitorPage
    let lowPower: Bool
    let monitor: MonitorModel
    let battery: BatteryModel
    let launchAtLogin: LaunchAtLogin
    let menuBar: MenuBarSettings
    let quit: () -> Void

    var body: some View {
        HStack {
            caption
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 8)
            RefreshButton(page: page, monitor: monitor, battery: battery, deviceStore: monitor.deviceStore)
            Button(L10n.quit, action: quit).keyboardShortcut("q", modifiers: .command)
            MoreMenu(launchAtLogin: launchAtLogin, menuBar: menuBar)
        }
        .font(.system(size: 11))
    }

    /// The caption explaining the current tab's sampling policy (`SamplingCaption`).
    @ViewBuilder
    private var caption: some View {
        switch page {
        case .system: SystemSamplingCaption(store: monitor.systemStore, lowPower: lowPower)
        case .battery: BatterySamplingCaption(battery: battery, lowPower: lowPower)
        case .devices: DeviceSamplingCaption(store: monitor.deviceStore, lowPower: lowPower)
        }
    }
}

@MainActor
private struct SystemSamplingCaption: View {
    @ObservedObject var store: SystemStore
    let lowPower: Bool

    var body: some View {
        Text(SamplingCaption.system(isSampling: store.isSampling, lowPower: lowPower))
    }
}

@MainActor
private struct BatterySamplingCaption: View {
    @ObservedObject var battery: BatteryModel
    let lowPower: Bool

    var body: some View {
        Text(SamplingCaption.battery(hasBattery: battery.snapshot.availability != .absent, lowPower: lowPower))
    }
}

@MainActor
private struct DeviceSamplingCaption: View {
    @ObservedObject var store: DeviceStore
    let lowPower: Bool

    var body: some View {
        Text(SamplingCaption.devices(lastIssue: store.snapshot?.issue, lowPower: lowPower))
    }
}

/// Refresh for the current tab (⌘R). Disabled only while a device read is showing progress,
/// which is why it observes `DeviceStore`.
@MainActor
private struct RefreshButton: View {
    let page: MonitorPage
    let monitor: MonitorModel
    let battery: BatteryModel
    @ObservedObject var deviceStore: DeviceStore

    var body: some View {
        Button(L10n.refresh) {
            switch page {
            case .system: monitor.refreshSystem()
            case .battery: battery.refresh()
            case .devices: monitor.refreshDevices()
            }
        }
        .keyboardShortcut("r", modifiers: .command)
        .disabled(page == .devices && deviceStore.showsProgress)
    }
}

/// The "more" menu: menu bar choice, Launch at Login and the version.
@MainActor
private struct MoreMenu: View {
    @ObservedObject var launchAtLogin: LaunchAtLogin
    @ObservedObject var menuBar: MenuBarSettings

    var body: some View {
        Menu {
            // A disabled item as the section title, then one checkmarked toggle per choice.
            Button(L10n.menuBarShows) {}
                .disabled(true)
            ForEach(MenuBarMetric.allCases, id: \.self) { metric in
                Toggle(metric.label, isOn: menuBarSelection(metric))
            }
            Divider()
            if launchAtLogin.isSupported {
                Toggle(L10n.launchAtLogin, isOn: $launchAtLogin.wantsEnabled)
            }
            if let version = AppInfo.version {
                Button(L10n.version(version)) {}
                    .disabled(true)
            }
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L10n.moreMenu)
        .help(L10n.moreMenu)
    }

    /// Checked for the current choice; unchecking the current choice is ignored, so exactly
    /// one item stays checked.
    private func menuBarSelection(_ metric: MenuBarMetric) -> Binding<Bool> {
        Binding(get: { menuBar.metric == metric },
                set: { selected in
                    guard selected else { return }
                    menuBar.select(metric)
                })
    }
}
