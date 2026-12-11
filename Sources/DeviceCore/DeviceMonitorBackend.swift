import Foundation
import CoreFoundation

/// An opaque device handle exactly as the notification callback delivered it. It is retained,
/// released, passed back to the framework and compared; it is never dereferenced here.
struct DeviceHandle: Hashable, @unchecked Sendable {
    let raw: UnsafeMutableRawPointer
}

/// Whether the framework could be loaded, and whether every required function was found.
struct DeviceBackendReadiness: Equatable {
    let loaded: Bool
    let ready: Bool
}

/// One notification subscription. `native` is the framework's handle for it and `context` the
/// retained callback context; both are owned by the backend that created them.
final class DeviceSubscription {
    let native: UnsafeMutableRawPointer?
    let context: UnsafeMutableRawPointer?
    init(native: UnsafeMutableRawPointer?, context: UnsafeMutableRawPointer?) {
        self.native = native
        self.context = context
    }
}

/// Every native call `DeviceMonitor` makes, behind a protocol so that the subscription's life
/// cycle, the cache and the stale-card rules can be tested with a fake and no hardware.
/// The comments say which thread calls what; the monitor relies on nothing else.
protocol DeviceMonitorBackend: AnyObject {
    /// Notification thread, before subscribing. Loads the framework if this is its first use.
    func prepare() -> DeviceBackendReadiness

    /// Notification thread. Subscribes on the calling thread; from then on `deliver` is called
    /// on that thread's run loop with a handle and an event code (it may already be called
    /// before this returns). Returns nil when the subscription was refused, in which case
    /// nothing is retained by the backend.
    func subscribe(deliver: @escaping (DeviceHandle, UInt32) -> Void) -> DeviceSubscription?

    /// Notification thread, at most once per subscription: a second unsubscribe of the same
    /// handle crashed the real framework. Returns the framework's code, 0 for success.
    func unsubscribe(_ subscription: DeviceSubscription) -> Int32

    /// Notification thread, only after `unsubscribe` returned 0: frees the callback context.
    /// After a failed unsubscribe the context is leaked on purpose, because a late callback
    /// into freed memory is worse than one lost object.
    func discard(_ subscription: DeviceSubscription)

    /// Any thread.
    func retain(_ handle: DeviceHandle)
    /// Any thread.
    func release(_ handle: DeviceHandle)

    /// Read queue (under the process-wide gate). Nil when the transport cannot be queried.
    func interfaceType(of handle: DeviceHandle) -> Int32?

    /// Read queue (under the process-wide gate). `knownProduct` are the facts cached for this
    /// attached handle; when given they are returned as they are and not requested again.
    /// `transport` is the handle's, as `interfaceType` reported it.
    func read(_ handle: DeviceHandle, knownProduct: DeviceProductFacts?, transport: DeviceTransport?,
              deadline: TimeInterval, progress: DeviceReadProgress) -> DeviceRawRead
}

/// Holds the monitor's delivery closure for the C callback. Retained by the subscription.
private final class DeviceCallbackBox {
    let deliver: (DeviceHandle, UInt32) -> Void
    init(_ deliver: @escaping (DeviceHandle, UInt32) -> Void) { self.deliver = deliver }
}

private let monitorNotificationCallback: MobileDeviceLibrary.Callback = { info, context in
    guard let info, let context, let (device, event) = DeviceNotificationInfo.parse(info) else { return }
    Unmanaged<DeviceCallbackBox>.fromOpaque(context).takeUnretainedValue()
        .deliver(DeviceHandle(raw: device), event)
}

/// The real backend: the same dlopen-resolved functions the one-shot read uses.
final class MobileDeviceMonitorBackend: DeviceMonitorBackend, @unchecked Sendable {
    static let shared = MobileDeviceMonitorBackend()

    /// The first access loads the framework (15-45 ms measured), which is why `prepare` is the
    /// first thing the notification thread does and nothing here runs on the caller of `start`.
    private var library: MobileDeviceLibrary { MobileDeviceBackend.library }

    func prepare() -> DeviceBackendReadiness {
        DeviceBackendReadiness(loaded: library.loaded, ready: library.ready)
    }

    func subscribe(deliver: @escaping (DeviceHandle, UInt32) -> Void) -> DeviceSubscription? {
        let context = Unmanaged.passRetained(DeviceCallbackBox(deliver))
        var native: UnsafeMutableRawPointer?
        let code = library.subscribeToDevices(monitorNotificationCallback, context: context.toOpaque(), reference: &native)
        guard code == 0, let native else {
            // On a failed subscription the framework must not retain the callback.
            context.release()
            return nil
        }
        return DeviceSubscription(native: native, context: context.toOpaque())
    }

    func unsubscribe(_ subscription: DeviceSubscription) -> Int32 {
        guard let native = subscription.native else { return -1 }
        return library.unsubscribe?(native) ?? -1
    }

    func discard(_ subscription: DeviceSubscription) {
        guard let context = subscription.context else { return }
        Unmanaged<DeviceCallbackBox>.fromOpaque(context).release()
    }

    func retain(_ handle: DeviceHandle) { library.retainDevice?(handle.raw) }
    func release(_ handle: DeviceHandle) { library.releaseDevice?(handle.raw) }

    func interfaceType(of handle: DeviceHandle) -> Int32? {
        library.interfaceType.map { $0(handle.raw) }
    }

    func read(_ handle: DeviceHandle, knownProduct: DeviceProductFacts?, transport: DeviceTransport?,
              deadline: TimeInterval, progress: DeviceReadProgress) -> DeviceRawRead {
        MobileDeviceBackend.readDevice(handle.raw, library: library, knownProduct: knownProduct,
                                       transport: transport, deadline: deadline, progress: progress)
    }
}
