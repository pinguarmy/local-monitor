import Foundation
import CoreFoundation
import Darwin

/// Every MobileDevice symbol is resolved at runtime. There is no linker dependency on the private framework.
///
/// What this module reads, and nothing else:
///   - device attach/detach notifications (opaque handle + event code only, never am_device fields),
///     for USB devices and, with the options variant where it exists, for network devices this
///     Mac already paired with (never for devices that could be paired),
///     through a subscription that lasts for one read (`MobileDeviceBackend.read`, the one-shot
///     path) or for as long as the app shows its devices view (`DeviceMonitor`);
///   - the transport of each handle via AMDeviceGetInterfaceType (optional): USB handles are read
///     first, and a handle visible over the network (Wi-Fi sync) gets a longer diagnostics window;
///   - after an existing pairing is confirmed (never created), individual allowlisted lockdown keys:
///     ProductType, ProductVersion, DeviceClass, DeviceName (the name the owner gave the device,
///     which the app shows unless names are hidden) and four com.apple.mobile.battery keys;
///   - one fixed diagnostics_relay battery query (see DiagnosticsBatteryReader).
/// No UDID, serial number, ECID, phone number or pairing record is ever requested.
final class MobileDeviceLibrary {
    typealias DeviceCall = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    typealias DeviceLifetime = @convention(c) (UnsafeMutableRawPointer?) -> Void
    typealias Callback = @convention(c) (UnsafeRawPointer?, UnsafeMutableRawPointer?) -> Void
    typealias Subscribe = @convention(c) (Callback?, UInt32, UInt32, UnsafeMutableRawPointer?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> Int32
    typealias CopyValue = @convention(c) (UnsafeMutableRawPointer?, CFString?, CFString?) -> Unmanaged<CFTypeRef>?
    typealias Unsubscribe = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    // Optional diagnostics transport. Absence degrades battery details to nil, never to failure.
    typealias SecureStartService = @convention(c) (UnsafeMutableRawPointer?, CFString?, CFDictionary?, UnsafeMutablePointer<UnsafeMutableRawPointer?>?) -> Int32
    // Byte-counting semantics: bytes transferred, negative on error (facebook/idb, ios_instruments_client).
    typealias ConnSend = @convention(c) (UnsafeMutableRawPointer?, UnsafeRawPointer?, Int) -> Int
    typealias ConnReceive = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?, Int) -> Int
    typealias ConnInvalidate = @convention(c) (UnsafeMutableRawPointer?) -> Void
    typealias ConnGetSocket = @convention(c) (UnsafeMutableRawPointer?) -> Int32
    // Optional transport query: int AMDeviceGetInterfaceType(AMDeviceRef). Per ios-deploy MobileDevice.h,
    // 1 = USB/wired, 2 = Wi-Fi. Same C shape as DeviceCall. Absence never affects `ready`.
    typealias InterfaceType = DeviceCall
    // Optional: the subscription with an options dictionary (ios-deploy uses it the same way).
    // Absence never affects `ready`: the plain subscription is used instead.
    typealias SubscribeWithOptions = @convention(c) (Callback?, UInt32, UInt32, UnsafeMutableRawPointer?,
                                                     UnsafeMutablePointer<UnsafeMutableRawPointer?>?, CFDictionary?) -> Int32

    /// The one option given: also announce devices visible over the network that this Mac
    /// already paired with. Devices that could be paired are not searched for.
    static let pairedNetworkDevicesOption = "NotificationOptionSearchForPairedNetworkDevices"
    static var subscriptionOptions: CFDictionary { [pairedNetworkDevicesOption: true] as CFDictionary }

    static let paths = [
        "/Library/Apple/System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice",
        "/System/Library/PrivateFrameworks/MobileDevice.framework/MobileDevice"
    ]
    let loaded: Bool
    let subscribe: Subscribe?
    let unsubscribe: Unsubscribe?
    let connect: DeviceCall?
    let disconnect: DeviceCall?
    let isPaired: DeviceCall?
    let validatePairing: DeviceCall?
    let startSession: DeviceCall?
    let stopSession: DeviceCall?
    let retainDevice: DeviceLifetime?
    let releaseDevice: DeviceLifetime?
    let copyValue: CopyValue?
    let secureStartService: SecureStartService?
    let connSend: ConnSend?
    let connReceive: ConnReceive?
    let connInvalidate: ConnInvalidate?
    let connGetSocket: ConnGetSocket?
    let interfaceType: InterfaceType?
    let subscribeWithOptions: SubscribeWithOptions?
    // interfaceType and subscribeWithOptions are deliberately not required: without them every
    // handle is read as before, and only USB devices are announced.
    var ready: Bool {
        loaded && subscribe != nil && unsubscribe != nil && connect != nil && disconnect != nil &&
        isPaired != nil && validatePairing != nil && startSession != nil && stopSession != nil &&
        retainDevice != nil && releaseDevice != nil && copyValue != nil
    }

    init(paths: [String] = MobileDeviceLibrary.paths,
         resolve: (UnsafeMutableRawPointer, String) -> UnsafeMutableRawPointer? = { dlsym($0, $1) }) {
        let handle = paths.lazy.compactMap { dlopen($0, RTLD_LOCAL | RTLD_LAZY) }.first
        loaded = handle != nil
        func symbol<T>(_ name: String, _: T.Type) -> T? {
            guard let handle, let address = resolve(handle, name) else { return nil }
            return unsafeBitCast(address, to: T.self)
        }
        subscribe = symbol("AMDeviceNotificationSubscribe", Subscribe.self)
        unsubscribe = symbol("AMDeviceNotificationUnsubscribe", Unsubscribe.self)
        connect = symbol("AMDeviceConnect", DeviceCall.self)
        disconnect = symbol("AMDeviceDisconnect", DeviceCall.self)
        isPaired = symbol("AMDeviceIsPaired", DeviceCall.self)
        validatePairing = symbol("AMDeviceValidatePairing", DeviceCall.self)
        startSession = symbol("AMDeviceStartSession", DeviceCall.self)
        stopSession = symbol("AMDeviceStopSession", DeviceCall.self)
        retainDevice = symbol("AMDeviceRetain", DeviceLifetime.self)
        releaseDevice = symbol("AMDeviceRelease", DeviceLifetime.self)
        copyValue = symbol("AMDeviceCopyValue", CopyValue.self)
        secureStartService = symbol("AMDeviceSecureStartService", SecureStartService.self)
        connSend = symbol("AMDServiceConnectionSend", ConnSend.self)
        connReceive = symbol("AMDServiceConnectionReceive", ConnReceive.self)
        connInvalidate = symbol("AMDServiceConnectionInvalidate", ConnInvalidate.self)
        connGetSocket = symbol("AMDServiceConnectionGetSocket", ConnGetSocket.self)
        interfaceType = symbol("AMDeviceGetInterfaceType", InterfaceType.self)
        subscribeWithOptions = symbol("AMDeviceNotificationSubscribeWithOptions", SubscribeWithOptions.self)
        // Keep a successfully loaded private image resident. Its callbacks/CF classes may outlive a read.
        // No error text from dlerror is exposed because framework diagnostics are not our public API.
    }

    /// Subscribes to attach / detach notifications for USB devices and, where the framework has
    /// the options variant, for network devices with an existing pairing. Returns the code.
    func subscribeToDevices(_ callback: Callback, context: UnsafeMutableRawPointer?,
                            reference: UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32 {
        if let subscribeWithOptions {
            return subscribeWithOptions(callback, 0, 0, context, reference, MobileDeviceLibrary.subscriptionOptions)
        }
        return subscribe?(callback, 0, 0, context, reference) ?? -1
    }
}

/// Decides when the notification scan may stop. Pure, so it is testable without hardware.
/// The hard end always wins. Before any device is known the scan waits up to the hard end
/// (a first notification can legitimately take a while, so no-device behaviour is unchanged).
/// Once at least one device is known, the scan ends after `quietPeriod` without a new
/// attach/detach event, so a connected device does not cost the full scan window.
enum DeviceScanPolicy {
    static let quietPeriod: TimeInterval = 0.3

    static func shouldKeepWaiting(now: TimeInterval, scanStart: TimeInterval, hardEnd: TimeInterval,
                                  lastEventAt: TimeInterval?, deviceCount: Int,
                                  quietPeriod: TimeInterval = DeviceScanPolicy.quietPeriod) -> Bool {
        guard now < hardEnd else { return false }
        guard deviceCount > 0, let lastEventAt else { return true }
        // Events delivered synchronously during subscribe can predate scanStart; measure the
        // quiet period from whichever is later.
        return now - max(scanStart, lastEventAt) < quietPeriod
    }
}

/// USB and Wi-Fi handles are both read, over the device's existing pairing only. The rules that
/// differ: USB handles (and those whose transport is unknown) are read first, so a slow network
/// device never delays a cabled one; a Wi-Fi handle gets a longer diagnostics window and is not
/// started when too little of the read's time is left. A phone that is on USB and Wi-Fi at
/// once is shown once, from USB (`DeviceSnapshotAssembly.removingDuplicates`).
enum DeviceTransportPolicy {
    static let wifiInterfaceType: Int32 = 2

    /// The time the optional diagnostics query may take after the basic values: 1 s over USB,
    /// 2.5 s over Wi-Fi (measured round trips over Wi-Fi are several times those over USB).
    static func diagnosticsWindow(transport: DeviceTransport?) -> TimeInterval {
        transport == .wifi ? 2.5 : 1.0
    }

    /// A Wi-Fi handle is not connected to with less than this left before the read's deadline.
    static let minimumWiFiTime: TimeInterval = 2

    /// The order in which handles are read: positions into `transports`, USB and unknown first,
    /// each group in its original order.
    static func readOrder(_ transports: [DeviceTransport?]) -> [Int] {
        transports.indices.sorted { first, second in
            let a = transports[first] == .wifi ? 1 : 0
            let b = transports[second] == .wifi ? 1 : 0
            return a != b ? a < b : first < second
        }
    }

    /// Whether a Wi-Fi handle may still be started `remaining` seconds before the deadline.
    static func startsWiFiRead(remaining: TimeInterval) -> Bool {
        remaining >= minimumWiFiTime
    }
}

/// The notification callback's argument, reduced to the two fields this module uses.
enum DeviceNotificationInfo {
    /// A device was attached; the handle is valid until the matching detach.
    static let attached: UInt32 = 1
    /// A device was detached.
    static let detached: UInt32 = 2
    // Code 3 means "unsubscribed" and is delivered synchronously inside the unsubscribe call.
    // It and every unknown code are ignored by both subscribers.

    /// Reads only the documented callback prefix: opaque device handle, then uint32 event.
    /// Never inspects am_device fields or obtains a persistent device identifier.
    static func parse(_ info: UnsafeRawPointer) -> (device: UnsafeMutableRawPointer, event: UInt32)? {
        guard let device = info.load(as: UnsafeMutableRawPointer?.self) else { return nil }
        let event = info.load(fromByteOffset: MemoryLayout<UnsafeMutableRawPointer>.size, as: UInt32.self)
        return (device, event)
    }
}

/// Subscribing and unsubscribing are never run at the same moment on two threads. The one-shot
/// read does both on a utility thread and the monitor on its notification thread; whether the
/// private framework tolerates the two overlapping was never tested, so they take turns.
/// Held only for the duration of one such call. Callbacks delivered inside the call (attach
/// events during subscribe, code 3 during unsubscribe) run under it and must not call back in.
enum DeviceNotificationRegistration {
    private static let lock = NSLock()
    static func exclusively<T>(_ body: () -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        return body()
    }
}

private final class DeviceEnumeration {
    let library: MobileDeviceLibrary
    var handles: [UnsafeMutableRawPointer] = []
    /// systemUptime of the last attach/detach notification; nil until one arrives.
    /// Only touched on the reading thread (callbacks run inside its CFRunLoopRunInMode).
    var lastEventUptime: TimeInterval?
    init(_ library: MobileDeviceLibrary) { self.library = library }
    func receive(_ info: UnsafeRawPointer) {
        guard let (device, event) = DeviceNotificationInfo.parse(info) else { return }
        if event == DeviceNotificationInfo.attached || event == DeviceNotificationInfo.detached {
            lastEventUptime = ProcessInfo.processInfo.systemUptime
        }
        if event == DeviceNotificationInfo.attached && !handles.contains(device) {
            library.retainDevice?(device)
            handles.append(device)
        } else if event == DeviceNotificationInfo.detached, let index = handles.firstIndex(of: device) {
            handles.remove(at: index)
            library.releaseDevice?(device)
        }
    }
    deinit { for device in handles { library.releaseDevice?(device) } }
}

private let notificationCallback: MobileDeviceLibrary.Callback = { info, context in
    guard let info, let context else { return }
    Unmanaged<DeviceEnumeration>.fromOpaque(context).takeUnretainedValue().receive(info)
}

/// Lockdown values that do not change while a device stays attached: the model code, the OS
/// version (an update restarts the device, which detaches it), the device class and the
/// device's name (renaming a phone while it is attached is rare; the card shows the new name
/// after it reconnects). `DeviceMonitor` keeps them per attached handle so a refresh does not
/// ask for them again.
struct DeviceProductFacts: Equatable {
    /// The keys a complete answer has.
    static let requiredKeys = ["ProductType", "ProductVersion", "DeviceClass"]
    /// Every key asked for. A device that keeps its name to itself still gives a complete answer.
    static let keys = requiredKeys + ["DeviceName"]
    /// Only string values no longer than the decoder accepts; anything else is dropped here.
    let strings: [String: String]
    /// True when the device returned a value for none of the keys.
    let isEmpty: Bool
    /// Worth keeping only when every required key was answered; a partial answer is asked again.
    var isComplete: Bool { DeviceProductFacts.requiredKeys.allSatisfy { strings[$0] != nil } }
    var dictionary: [String: Any] { strings }

    /// The longest value kept per key, in UTF-8 bytes: a name is longer than a model code.
    static func maximumLength(_ key: String) -> Int { key == "DeviceName" ? 256 : 40 }

    init(values: [String: Any]) {
        isEmpty = values.isEmpty
        var kept: [String: String] = [:]
        for (key, value) in values {
            guard let text = value as? String, text.utf8.count <= DeviceProductFacts.maximumLength(key) else { continue }
            kept[key] = text
        }
        strings = kept
    }
}

/// What one device answered, before decoding.
enum DeviceRawRead {
    case values(product: DeviceProductFacts, battery: [String: Any], diagnostics: BatteryDiagnostics)
    case failure(DeviceReadStatus)
}

/// The fate of one attached handle in one read.
enum DeviceReadOutcome {
    case fresh(ConnectedDeviceSnapshot)
    /// The read failed and the previous good reading is shown instead (`DeviceMonitor` only).
    case stale(ConnectedDeviceSnapshot)
    case failure(DeviceReadStatus)
    /// Not an iPhone or iPad.
    case unsupported
    /// A Wi-Fi handle of a device that this read already has over USB: not connected to again.
    case duplicate
}

/// Turns the per-handle outcomes of one read into the snapshot's status and message.
/// Pure, and shared by the one-shot path and the monitor so both report the same way.
enum DeviceSnapshotAssembly {
    /// `unreadable`: a device reached over a cable could not be read. Beside the devices that
    /// were, it is the snapshot's issue, so that the one missing is not silent. A failed Wi-Fi
    /// handle does not count: it is usually a phone asleep or out of reach, or one that is on a
    /// cable as well and already shown.
    static func snapshot(outcomes: [DeviceReadOutcome], frameworkLoaded: Bool, unreadable: Bool = false,
                         capturedAt: Date = Date()) -> DeviceSnapshot {
        func result(_ status: DeviceReadStatus, _ message: String,
                    _ devices: [ConnectedDeviceSnapshot] = [], issue: DeviceReadIssue? = nil) -> DeviceSnapshot {
            DeviceSnapshot(capturedAt: capturedAt, status: status, devices: devices,
                           frameworkLoaded: frameworkLoaded, message: message, issue: issue)
        }
        guard !outcomes.isEmpty else { return result(.noDevice, DeviceMessage.noDevice) }
        var devices: [ConnectedDeviceSnapshot] = []
        var failures: [DeviceReadStatus] = []
        var anyStale = false
        for outcome in outcomes {
            switch outcome {
            case .fresh(let device): devices.append(device)
            case .stale(let device): devices.append(device); anyStale = true
            case .failure(let status): failures.append(status)
            case .unsupported, .duplicate: break
            }
        }
        devices = removingDuplicates(devices)
        anyStale = devices.contains { $0.isStale }
        if !devices.isEmpty {
            let message = anyStale ? DeviceMessage.staleShown
                : (failures.isEmpty ? DeviceMessage.available : DeviceMessage.partiallyAvailable)
            return result(.available, message, devices, issue: unreadable ? .deviceUnreadable : nil)
        }
        if failures.contains(.requiresUnlockAndTrust) {
            return result(.requiresUnlockAndTrust, DeviceMessage.requiresUnlockAndTrust)
        }
        if failures.contains(.timedOut) { return result(.timedOut, DeviceMessage.communicationTimedOut) }
        if !failures.isEmpty {
            return result(.unavailable, DeviceMessage.deviceUnreadable, issue: .deviceUnreadable)
        }
        return result(.noDevice, DeviceMessage.noReadableDevice)
    }

    /// A phone that is on USB and Wi-Fi at once arrives as two cards: the Wi-Fi card is dropped
    /// when a card reached another way is the same device (`isSameDevice`). Two Wi-Fi cards, or
    /// two USB cards, are never merged: they are two devices.
    static func removingDuplicates(_ cards: [ConnectedDeviceSnapshot]) -> [ConnectedDeviceSnapshot] {
        let wired = cards.filter { $0.transport != .wifi }
        return cards.filter { card in
            card.transport != .wifi || !wired.contains { $0.isSameDevice(as: card) }
        }
    }
}

enum MobileDeviceBackend {
    /// Loaded (dlopen) the first time it is touched: by the first one-shot read, or on the
    /// monitor's notification thread. Never on the main thread.
    static let library = MobileDeviceLibrary()

    static func read(timeout: TimeInterval, progress: DeviceReadProgress) -> DeviceSnapshot {
        read(library: library, timeout: timeout, progress: progress)
    }

    static func read(library: MobileDeviceLibrary, timeout: TimeInterval,
                     progress: DeviceReadProgress) -> DeviceSnapshot {
        if library.loaded { progress.markLoaded() }
        guard library.ready else {
            return result(.unavailable, library, DeviceMessage.frameworkUnavailable, issue: .frameworkUnavailable)
        }
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        let enumeration = DeviceEnumeration(library)
        let context = Unmanaged.passRetained(enumeration)
        var subscription: UnsafeMutableRawPointer?
        let subscribeCode = DeviceNotificationRegistration.exclusively {
            library.subscribeToDevices(notificationCallback, context: context.toOpaque(), reference: &subscription)
        }
        guard subscribeCode == 0, let subscription else {
            // On a failed subscription the framework must not retain the callback.
            context.release()
            return result(.unavailable, library, DeviceMessage.subscriptionFailed, issue: .subscriptionFailed)
        }
        // A short bounded runloop allows initial connected-device notifications to arrive.
        // No notifications is reported as noDevice, not a successful hardware read.
        // The scan ends early once a device is known and the list has been quiet (DeviceScanPolicy);
        // scanEnd remains the hard cap and cancellation is checked on every slice, as before.
        let scanStart = ProcessInfo.processInfo.systemUptime
        let scanEnd = min(deadline - 0.02, scanStart + min(1.5, timeout * 0.65))
        while !progress.isCancelled {
            let now = ProcessInfo.processInfo.systemUptime
            guard DeviceScanPolicy.shouldKeepWaiting(now: now, scanStart: scanStart, hardEnd: scanEnd,
                                                     lastEventAt: enumeration.lastEventUptime,
                                                     deviceCount: enumeration.handles.count) else { break }
            let slice = min(0.05, max(0, scanEnd - now))
            // The subscription installs its sources on this thread's run loop, so the loop waits.
            // Should a future framework install none, the call returns at once with `.finished`;
            // sleep the slice instead of spinning a core until the scan ends.
            if CFRunLoopRunInMode(.defaultMode, slice, false) == .finished {
                Thread.sleep(forTimeInterval: slice)
            }
        }
        let unsubscribeCode = DeviceNotificationRegistration.exclusively { library.unsubscribe?(subscription) ?? -1 }
        guard unsubscribeCode == 0 else {
            // Leaking one retained context is safer than a late callback using freed memory.
            // Permanently quarantine the process-wide native gate to prevent repeated leaks.
            progress.quarantine()
            return result(.unavailable, library, DeviceMessage.notificationCleanupFailed,
                          issue: .notificationCleanupFailed)
        }
        context.release()
        // Keep the enumeration (and therefore every retained device handle) alive until the last
        // native call below. Swift may otherwise end its lifetime right after the last direct use
        // (copying `handles`), and its deinit would AMDeviceRelease the handles while they are
        // still being connected to and queried.
        return withExtendedLifetime(enumeration) { () -> DeviceSnapshot in
            guard !progress.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else {
                return result(.timedOut, library, DeviceMessage.timedOut)
            }
            var outcomes: [DeviceReadOutcome] = []
            var devices: [ConnectedDeviceSnapshot] = []
            var unreadable = false
            let handles = enumeration.handles
            let transports = handles.map { handle in DeviceTransport(interfaceType: library.interfaceType.map { $0(handle) }) }
            // USB first; a Wi-Fi handle is read over its existing pairing too, with more time.
            for index in DeviceTransportPolicy.readOrder(transports) {
                let now = ProcessInfo.processInfo.systemUptime
                guard !progress.isCancelled, now < deadline else {
                    return result(.timedOut, library, DeviceMessage.timedOutDuringRead, devices)
                }
                if transports[index] == .wifi, !DeviceTransportPolicy.startsWiFiRead(remaining: deadline - now) {
                    outcomes.append(.failure(.timedOut))
                    continue
                }
                let outcome = decode(readDevice(handles[index], library: library, knownProduct: nil,
                                                transport: transports[index], deadline: deadline, progress: progress),
                                     ordinal: devices.count + 1, readAt: nil, transport: transports[index])
                if case .fresh(let device) = outcome { devices.append(device) }
                if case .failure = outcome, transports[index] != .wifi { unreadable = true }
                outcomes.append(outcome)
            }
            return DeviceSnapshotAssembly.snapshot(outcomes: outcomes, frameworkLoaded: library.loaded, unreadable: unreadable)
        }
    }

    /// Decodes one device's answer. A device that is not an iPhone or iPad is `unsupported`;
    /// one that answered nothing at all could not really be read.
    ///
    /// "Nothing at all" has to be judged by what came back in this exchange. With
    /// `productWasCached` the product facts in `raw` are the ones kept from an earlier read
    /// (`readDevice` passes them through), so they say nothing about this one: a device whose
    /// session died after it was opened, or whose cable was pulled before the detach event
    /// was handled, answers no battery key and no diagnostics. That is a failed read, to be
    /// shown as the previous card marked stale, not a fresh card with every value missing.
    static func decode(_ raw: DeviceRawRead, ordinal: Int, readAt: Date?,
                       productWasCached: Bool = false, transport: DeviceTransport? = nil) -> DeviceReadOutcome {
        switch raw {
        case .failure(let status):
            return .failure(status)
        case .values(let product, let battery, let diagnostics):
            if productWasCached, battery.isEmpty, !diagnostics.hasValues { return .failure(.unavailable) }
            guard let decoded = DeviceDecoder.decode(product: product.dictionary, battery: battery,
                                                     diagnostics: diagnostics, ordinal: ordinal,
                                                     readAt: readAt, transport: transport) else {
                return product.isEmpty ? .failure(.unavailable) : .unsupported
            }
            return .fresh(decoded)
        }
    }

    /// One read-only exchange with one device over its existing trusted pairing, by cable or
    /// over the network. `knownProduct` are the product facts already read from this attached
    /// handle; when given, the product keys are not requested again and only the battery values
    /// are read. `transport` sets the diagnostics window (`DeviceTransportPolicy`).
    static func readDevice(_ device: UnsafeMutableRawPointer, library: MobileDeviceLibrary,
                           knownProduct: DeviceProductFacts?, transport: DeviceTransport? = nil,
                           deadline: TimeInterval, progress: DeviceReadProgress) -> DeviceRawRead {
        let connectCode = library.connect?(device) ?? -1
        guard connectCode == 0 else { return .failure(DeviceNativeFailure.status(for: connectCode)) }
        defer { _ = library.disconnect?(device) }
        guard !progress.isCancelled else { return .failure(.timedOut) }
        // IsPaired is the only precondition. Never attempt Pair, Unpair, Trust, activation, or writes.
        guard library.isPaired?(device) == 1 else { return .failure(.requiresUnlockAndTrust) }
        let validateCode = library.validatePairing?(device) ?? -1
        guard validateCode == 0 else { return .failure(DeviceNativeFailure.status(for: validateCode)) }
        guard !progress.isCancelled else { return .failure(.timedOut) }
        let sessionCode = library.startSession?(device) ?? -1
        guard sessionCode == 0 else { return .failure(DeviceNativeFailure.status(for: sessionCode)) }
        defer { _ = library.stopSession?(device) }
        func copy(_ key: String, domain: String? = nil) -> Any? {
            guard !progress.isCancelled else { return nil }
            return library.copyValue?(device, domain.map { $0 as CFString }, key as CFString)?.takeRetainedValue()
        }
        // Query individual keys, never whole root dictionaries or arbitrary domains.
        let product: DeviceProductFacts
        if let knownProduct {
            product = knownProduct
        } else {
            var values: [String: Any] = [:]
            for key in DeviceProductFacts.keys { values[key] = copy(key) }
            product = DeviceProductFacts(values: values)
        }
        var battery: [String: Any] = [:]
        for key in ["BatteryCurrentCapacity", "BatteryIsCharging", "FullyCharged", "ExternalConnected"] {
            battery[key] = copy(key, domain: "com.apple.mobile.battery")
        }
        guard !progress.isCancelled else { return .failure(.timedOut) }
        // Optional read-only diagnostics enrichment with its own tighter deadline to reserve
        // margin for the basic reading (min(global-0.5s, now+1s), 2.5 s over Wi-Fi). A hang
        // inside the private framework itself still cannot be bounded by this margin; see
        // README risk notes.
        var diagnostics: BatteryDiagnostics = .notAttempted
        let diagDeadline = min(deadline - 0.5, ProcessInfo.processInfo.systemUptime
                                   + DeviceTransportPolicy.diagnosticsWindow(transport: transport))
        if ProcessInfo.processInfo.systemUptime < diagDeadline {
            diagnostics = DiagnosticsBatteryReader.read(device: device, library: library,
                                                        deadline: diagDeadline, progress: progress)
        }
        guard !progress.isCancelled else { return .failure(.timedOut) }
        return .values(product: product, battery: battery, diagnostics: diagnostics)
    }

    private static func result(_ status: DeviceReadStatus, _ library: MobileDeviceLibrary,
                               _ message: String, _ devices: [ConnectedDeviceSnapshot] = [],
                               issue: DeviceReadIssue? = nil) -> DeviceSnapshot {
        DeviceSnapshot(status: status, devices: devices, frameworkLoaded: library.loaded,
                       message: message, issue: issue)
    }
}
