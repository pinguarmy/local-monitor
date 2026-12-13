import SwiftUI
import DeviceCore

/// Devices tab: iPhone & iPad blocks (or what to do when none can be read), Bluetooth (battery
/// accessories, and every connected device behind the opt-in switch), USB, displays, audio and
/// game controllers, then the read-only note. Sections without content are absent.
@MainActor
struct DevicesPageView: View {
    @ObservedObject var store: DeviceStore
    @ObservedObject var extras: ExtrasStore
    @ObservedObject var peripherals: PeripheralStore
    @ObservedObject var settings: DeviceViewSettings
    let ui: PanelUIState
    /// The user flipped "Show all Bluetooth devices".
    let setShowsAllBluetooth: (Bool) -> Void

    var body: some View {
        let page = DevicesPageModel.make(snapshot: store.snapshot, showsProgress: store.showsProgress,
                                         accessories: extras.readings.accessories, peripherals: peripherals.readings,
                                         hidesNames: settings.hidesNames, showsAllBluetooth: settings.showsAllBluetooth,
                                         waitsForFirstRead: true)
        let sections = page.visibleSections
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(sections.enumerated()), id: \.element) { index, section in
                DSSection(showsRule: index > 0) {
                    DevicesSectionView(section: section, page: page, hasSnapshot: store.snapshot != nil, ui: ui,
                                       setShowsAllBluetooth: setShowsAllBluetooth)
                }
            }
            DSSection(showsRule: !sections.isEmpty) {
                DSCaption(text: L10n.deviceNote + L10n.sentenceGap + L10n.peripheralNote)
            }
        }
    }
}

/// One section of the Devices tab; also a block of a custom layout.
@MainActor
struct DevicesSectionView: View {
    let section: DevicesPage.Section
    let page: DevicesPage
    let hasSnapshot: Bool
    let ui: PanelUIState
    let setShowsAllBluetooth: (Bool) -> Void

    var body: some View {
        switch section {
        case .empty:
            if let empty = page.emptyState {
                PageStatement(title: empty.title, tone: empty.tone, detail: empty.detail, steps: empty.steps)
            }
        case .phone:
            phone
        case .bluetooth:
            DSSectionHeader(L10n.bluetoothSection, meta: count(page.accessories.count + page.bluetoothDevices.count)) {
                if page.showsBluetoothSwitch {
                    DSCheckToggle(label: L10n.showAllBluetooth, isOn: page.bluetoothSwitchOn) {
                        setShowsAllBluetooth(!page.bluetoothSwitchOn)
                    }
                }
            }
            rows(page.accessories + page.bluetoothDevices)
            if let note = page.bluetoothNote {
                DSCaption(text: note).padding(.top, page.accessories.isEmpty && page.bluetoothDevices.isEmpty ? 0 : 6)
            }
        case .usb:
            DSSectionHeader(L10n.usbDevicesSection, meta: count(page.usb.count))
            rows(page.usb)
        case .displays:
            DSSectionHeader(L10n.displaysSection, meta: [.reading(nil, L10n.displayCount(page.displays.count))])
            rows(page.displays)
        case .audio:
            DSSectionHeader(L10n.audioSection, meta: count(page.audio.count))
            rows(page.audio)
        case .controllers:
            DSSectionHeader(L10n.controllersSection, meta: count(page.controllers.count))
            rows(page.controllers)
        }
    }

    @ViewBuilder
    private var phone: some View {
        DSSectionHeader(L10n.phoneSection, meta: page.meta)
        switch page.phoneSection {
        case .reading:
            PageStatement(title: L10n.reading)
        case .notRead, .hidden:
            PageStatement(title: L10n.devicesNotRead)
        case .status:
            if let status = page.status {
                PageStatement(title: status.title, tone: status.tone, detail: status.detail, steps: status.steps)
            }
        case .devices:
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(page.devices.enumerated()), id: \.element.id) { index, device in
                    if index > 0 { DSRule().padding(.horizontal, -DSGrid.inset).padding(.vertical, 10) }
                    DeviceBlockView(device: device, ui: ui).equatable()
                }
            }
            if let issue = page.issue {
                DSCaption(text: issue).padding(.top, 8)
            }
        }
    }

    private func count(_ value: Int) -> [DSMetaItem] {
        value > 0 ? [.reading(nil, L10n.deviceCount(value))] : []
    }

    private func rows(_ rows: [DevicesPage.Row]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                PeripheralRowView(row: row, ui: ui).equatable()
            }
        }
    }
}

/// A row of a peripheral section; see `DevicesPage.Row`. The list blocks of a custom layout
/// use it too.
struct PeripheralRowView: View, Equatable {
    let row: DevicesPage.Row
    let ui: PanelUIState
    @DSTheme() private var palette

    static func == (lhs: PeripheralRowView, rhs: PeripheralRowView) -> Bool { lhs.row == rhs.row }

    var body: some View {
        Group {
            if row.wraps {
                VStack(alignment: .leading, spacing: 2) {
                    nameText.lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        readings
                    }
                }
                .padding(.vertical, 3)
            } else {
                HStack(alignment: .center, spacing: 0) {
                    nameText.lineLimit(1).layoutPriority(1)
                    Spacer(minLength: DevicesLayout.nameGap)
                    readings
                }
                .frame(height: DevicesLayout.rowHeight)
            }
        }
        .padding(.leading, CGFloat(row.depth) * DevicesLayout.indent)
        .copyOnClick(row.copyText, ui)
        .accessibilityElement(children: .combine)
    }

    private var nameText: Text {
        let name = DSType.text(row.name, .name, .ink1, in: palette)
        guard let tag = row.tag else { return name }
        return name + DSType.text(DevicesLayout.tagSeparator + tag, .nameSmall, .ink3, in: palette)
    }

    private var readings: some View {
        HStack(alignment: .center, spacing: DevicesLayout.valuesGap) {
            if !row.values.isEmpty { DSMetaLine(items: row.values) }
            if !row.gauges.isEmpty {
                HStack(alignment: .center, spacing: DSAccessoryRow.gaugeSpacing) {
                    ForEach(Array(row.gauges.enumerated()), id: \.offset) { _, gauge in
                        DSMiniGauge(percent: gauge.percent, key: gauge.key)
                    }
                }
            }
        }
        .fixedSize()
    }
}

/// A small checkbox with its label in the meta style: the Bluetooth section's opt-in switch.
/// The box takes the accent when on; the words never do.
struct DSCheckToggle: View {
    let label: String
    let isOn: Bool
    let action: () -> Void
    @DSTheme() private var palette

    static let boxSize: CGFloat = 10
    static let gap: CGFloat = 5

    /// The toggle's width for `label`.
    static func width(label: String) -> CGFloat {
        boxSize + gap + DSTextRole.meta.style.width(of: label)
    }

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: Self.gap) {
                ZStack {
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(isOn ? palette.color(.accent) : Color.clear)
                    RoundedRectangle(cornerRadius: 2.5)
                        .strokeBorder(palette.color(isOn ? .accent : .ink3), lineWidth: 1)
                    if isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 7, weight: .bold))
                            .foregroundColor(.white)
                    }
                }
                .frame(width: Self.boxSize, height: Self.boxSize)
                DSType.text(label, .meta, .ink2, in: palette).dsSingleLine()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(verbatim: label))
        .accessibilityValue(Text(verbatim: L10n.onOff(isOn)))
        .transaction { $0.animation = nil }
    }
}

private struct DeviceBlockView: View, Equatable {
    let device: DevicesPage.Device
    let ui: PanelUIState
    @DSTheme() private var palette

    static func == (lhs: DeviceBlockView, rhs: DeviceBlockView) -> Bool { lhs.device == rhs.device }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        DSType.text(device.title, .deviceName, .ink1, in: palette)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        if let transport = device.transport {
                            DSType.text(transport, .keycap, .ink2, in: palette)
                                .dsSingleLine()
                                .padding(.horizontal, 4)
                                .frame(height: 14)
                                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(palette.color(.rule), lineWidth: 1))
                        }
                    }
                    if let detail = device.detail {
                        DSType.text(detail, .meta, .ink2, in: palette).lineLimit(1).truncationMode(.middle)
                    }
                    if let stale = device.staleNote {
                        DSType.text(stale, .meta, .ink3, in: palette).dsSingleLine()
                    }
                }
                Spacer(minLength: 0)
                VStack(alignment: .trailing, spacing: 2) {
                    if let percent = device.percent {
                        DSReadout(value: "\(percent)", unit: "%", size: .device, tone: device.tone)
                            .equatable()
                            .copyOnClick("\(device.title) \(percent)%", ui)
                    }
                    if device.state != nil || device.watts != nil {
                        HStack(spacing: 4) {
                            if device.isCharging {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundColor(palette.color(.accent))
                                    .accessibilityHidden(true)
                            }
                            stateText(device).dsSingleLine()
                        }
                    }
                }
            }
            if let percent = device.percent {
                DSFineBar.deviceCharge(percent: Double(percent)).equatable().padding(.top, 10)
            }
            if !device.tiles.isEmpty {
                CopyTileRow(tiles: device.tiles, ui: ui).equatable().padding(.top, 10)
            }
        }
        .opacity(device.staleNote == nil ? 1 : 0.55)
        .accessibilityElement(children: .contain)
    }

    /// The state in words (SF Pro), then the charging power as a number (SF Mono).
    private func stateText(_ device: DevicesPage.Device) -> Text {
        let words = device.state.map { DSType.text($0, .legendLabel, .ink2, in: palette) }
        let watts = device.watts.map { DSType.text($0, .meta, .ink2, in: palette) }
        switch (words, watts) {
        case let (words?, watts?): return words + DSType.text(" · ", .legendLabel, .ink2, in: palette) + watts
        case let (words?, nil): return words
        case let (nil, watts?): return watts
        case (nil, nil): return Text(verbatim: "")
        }
    }
}
