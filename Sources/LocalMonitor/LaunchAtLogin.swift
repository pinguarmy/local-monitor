import Foundation
import Combine
import ServiceManagement

/// Bundle facts shown in the panel's "more" menu.
enum AppInfo {
    /// CFBundleShortVersionString; nil for a bare binary without an Info.plist.
    static var version: String? {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
    }
}

/// The ServiceManagement calls behind `LaunchAtLogin`, injectable so tests never register
/// anything. Each closure is a synchronous XPC round trip to the system's login item service
/// and is only ever called on `LaunchAtLogin`'s serial queue.
struct LoginItemService: Sendable {
    var isEnabled: @Sendable () -> Bool
    /// Registers (true) or unregisters (false) the app; throws when the system refuses.
    var setEnabled: @Sendable (Bool) throws -> Void

    static let mainApp = LoginItemService(
        isEnabled: { SMAppService.mainApp.status == .enabled },
        setEnabled: { enabled in
            if enabled {
                // Turned off in System Settings, the app cannot turn itself on again: only the
                // user can, there. Opened for them, or the menu item would seem to do nothing.
                defer {
                    if SMAppService.mainApp.status == .requiresApproval {
                        DispatchQueue.main.async { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        })
}

/// Thin wrapper over `SMAppService.mainApp` (macOS 13+) so views only bind a Bool.
/// Unsupported without a bundle identifier (bare test binary, `swift run`): the toggle is hidden
/// and ServiceManagement is never called. Errors are swallowed; `isEnabled` always reflects the
/// real registration status afterwards.
///
/// Every ServiceManagement call is an XPC round trip (about 10 ms for a status query, more
/// for a registration), so none of them runs on the main thread: they are issued in order on a
/// serial utility queue and the resulting status is published on the main actor. `isEnabled`
/// is therefore false for a moment after launch and catches up a moment after a toggle.
@MainActor
final class LaunchAtLogin: ObservableObject {
    let isSupported: Bool
    @Published private(set) var isEnabled = false
    private let service: LoginItemService
    private let queue = DispatchQueue(label: "local.monitor.launch-at-login", qos: .utility)
    /// Status results still on their way; tests wait for zero.
    private(set) var pendingOperations = 0

    init(bundleIdentifier: String? = Bundle.main.bundleIdentifier, service: LoginItemService = .mainApp) {
        isSupported = bundleIdentifier != nil
        self.service = service
        reload()
    }

    /// Re-reads the status, e.g. after the user changed it in System Settings.
    func reload() {
        guard isSupported else { return }
        perform { service in service.isEnabled() }
    }

    func setEnabled(_ enabled: Bool) {
        guard isSupported else { return }
        perform { service in
            // No alert on failure: the toggle simply keeps showing the real status.
            try? service.setEnabled(enabled)
            return service.isEnabled()
        }
    }

    /// Runs `operation` on the queue and publishes the status it returns. Operations and
    /// their results keep the order they were requested in.
    private func perform(_ operation: @escaping @Sendable (LoginItemService) -> Bool) {
        pendingOperations += 1
        queue.async { [service, weak self] in
            let enabled = operation(service)
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pendingOperations -= 1
                    // Assigning an unchanged value would still re-evaluate the "more" menu.
                    if self.isEnabled != enabled { self.isEnabled = enabled }
                }
            }
        }
    }
}
