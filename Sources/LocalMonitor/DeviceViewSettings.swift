import Foundation

/// The Devices tab's two choices, kept in the app's own preferences: whether names are
/// replaced with kinds (the ⋯ menu's "Hide Device Names", which also covers everything that is
/// copied), and whether every connected Bluetooth device is listed (the tab's opt-in switch,
/// which needs the Bluetooth permission). Both are off by default.
@MainActor
final class DeviceViewSettings: ObservableObject {
    static let hidesNamesKey = "HideDeviceNames"
    static let showsAllBluetoothKey = "ShowAllBluetoothDevices"
    /// The app's settings, for the ⋯ menu's "Hide Device Names" item. Set by the app's own
    /// `MonitorModel`; nil in previews and checks that do not set it.
    static weak var forMenu: DeviceViewSettings?

    @Published private(set) var hidesNames: Bool
    @Published private(set) var showsAllBluetooth: Bool
    private let defaults: UserDefaults
    private let persists: Bool

    /// `persists` false (previews, checks) reads the stored choices but never writes them.
    init(defaults: UserDefaults = .standard, persists: Bool = true) {
        self.defaults = defaults
        self.persists = persists
        hidesNames = defaults.bool(forKey: Self.hidesNamesKey)
        showsAllBluetooth = defaults.bool(forKey: Self.showsAllBluetoothKey)
    }

    func setHidesNames(_ hides: Bool) {
        guard hides != hidesNames else { return }
        hidesNames = hides
        if persists { defaults.set(hides, forKey: Self.hidesNamesKey) }
    }

    func setShowsAllBluetooth(_ shows: Bool) {
        guard shows != showsAllBluetooth else { return }
        showsAllBluetooth = shows
        if persists { defaults.set(shows, forKey: Self.showsAllBluetoothKey) }
    }
}
