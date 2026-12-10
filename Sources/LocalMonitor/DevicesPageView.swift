import SwiftUI
import DeviceCore

/// Devices tab: USB iPhone / iPad blocks (or what to do when none can be read), then the
/// Bluetooth accessories the accessory reader returned, then the read-only note.
@MainActor
struct DevicesPageView: View {
    @ObservedObject var store: DeviceStore
    @ObservedObject var extras: ExtrasStore
    let ui: PanelUIState

    var body: some View {
        let page = DevicesPageModel.make(snapshot: store.snapshot, showsProgress: store.showsProgress,
                                         accessories: extras.readings.accessories)
        VStack(alignment: .leading, spacing: 0) {
            DSSection(showsRule: false) {
                DSSectionHeader(L10n.usbDevicesSection, meta: page.meta)
                if store.snapshot == nil {
                    PageStatement(title: page.isReading ? L10n.reading : L10n.devicesNotRead)
                } else if let status = page.status {
                    PageStatement(title: status.title, tone: status.tone, detail: status.detail, steps: status.steps)
                } else {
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
            if !page.accessories.isEmpty {
                DSSection {
                    DSSectionHeader(L10n.bluetoothSection, meta: [.reading(nil, L10n.accessoryCount(page.accessories.count))])
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(page.accessories) { accessory in
                            DSAccessoryRow(name: accessory.name, gauges: accessory.gauges).equatable()
                        }
                    }
                }
            }
            DSSection { DSCaption(text: L10n.deviceNote) }
        }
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
                    DSType.text(device.title, .deviceName, .ink1, in: palette).lineLimit(1)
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
