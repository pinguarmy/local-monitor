import Foundation
import IOKit
import CoreGraphics
import CoreAudio
import GameController

// Event sources that say when the peripheral list may have changed, so the app reads again on
// a change instead of polling: IOKit matching and termination notifications for USB devices,
// the CoreGraphics display reconfiguration callback, a CoreAudio listener on the device list
// and the defaults, and the GameController connect / disconnect notifications. The app holds
// them only while its Devices tab is visible. None of them reads anything about a device;
// each only calls back.

/// IOKit first-match and terminated notifications for IOUSBHostDevice. The notification port
/// delivers on the watcher's own serial queue, and `start` / `stop` run on that queue too, so
/// a callback can never run while the port is being destroyed.
public final class USBDeviceWatcher: @unchecked Sendable {
    private let queue = DispatchQueue(label: "LocalMonitor.usb-notifications", qos: .utility)
    private let onChange: () -> Void
    // Touched on `queue` only.
    private var port: IONotificationPortRef?
    private var iterators: [io_iterator_t] = []
    private var context: Unmanaged<USBDeviceWatcher>?

    /// `onChange` is called on the watcher's queue.
    public init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    /// False when IOKit refused the notification port. Safe to call when started.
    @discardableResult
    public func start() -> Bool {
        queue.sync { () -> Bool in
            if port != nil { return true }
            guard let created = IONotificationPortCreate(kIOMainPortDefault) else { return false }
            IONotificationPortSetDispatchQueue(created, queue)
            let retained = Unmanaged.passRetained(self)
            var made: [io_iterator_t] = []
            for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
                var iterator: io_iterator_t = 0
                let result = IOServiceAddMatchingNotification(created, type, IOServiceMatching("IOUSBHostDevice"),
                                                              usbWatcherCallback, retained.toOpaque(), &iterator)
                guard result == KERN_SUCCESS else { continue }
                // Emptying the iterator arms the notification; the devices already there are
                // not a change.
                USBDeviceWatcher.drain(iterator)
                made.append(iterator)
            }
            guard !made.isEmpty else {
                IONotificationPortDestroy(created)
                retained.release()
                return false
            }
            port = created
            iterators = made
            context = retained
            return true
        }
    }

    /// Safe to call when stopped. Never call it from `onChange`.
    public func stop() {
        queue.sync {
            for iterator in iterators { IOObjectRelease(iterator) }
            iterators = []
            if let port { IONotificationPortDestroy(port) }
            port = nil
            context?.release()
            context = nil
        }
    }

    @discardableResult
    static func drain(_ iterator: io_iterator_t) -> Int {
        var count = 0
        while true {
            let entry = IOIteratorNext(iterator)
            guard entry != 0 else { break }
            IOObjectRelease(entry)
            count += 1
        }
        return count
    }

    fileprivate func deliver(_ iterator: io_iterator_t) {
        if USBDeviceWatcher.drain(iterator) > 0 { onChange() }
    }
}

private let usbWatcherCallback: IOServiceMatchingCallback = { refcon, iterator in
    guard let refcon else { return }
    Unmanaged<USBDeviceWatcher>.fromOpaque(refcon).takeUnretainedValue().deliver(iterator)
}

/// The CoreGraphics display reconfiguration callback: a display was connected, removed,
/// changed mode or mirroring. Main thread only.
public final class DisplayWatcher {
    private let onChange: () -> Void
    private var box: Unmanaged<DisplayWatcherBox>?

    public init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    @MainActor @discardableResult
    public func start() -> Bool {
        if box != nil { return true }
        let retained = Unmanaged.passRetained(DisplayWatcherBox(onChange))
        guard CGDisplayRegisterReconfigurationCallback(displayWatcherCallback, retained.toOpaque()) == .success else {
            retained.release()
            return false
        }
        box = retained
        return true
    }

    @MainActor
    public func stop() {
        guard let box else { return }
        CGDisplayRemoveReconfigurationCallback(displayWatcherCallback, box.toOpaque())
        box.release()
        self.box = nil
    }
}

private final class DisplayWatcherBox {
    let onChange: () -> Void
    init(_ onChange: @escaping () -> Void) { self.onChange = onChange }
}

private let displayWatcherCallback: CGDisplayReconfigurationCallBack = { _, flags, userInfo in
    // Every change is announced twice, before and after; only the second one has a new state.
    guard let userInfo, !flags.contains(.beginConfigurationFlag) else { return }
    Unmanaged<DisplayWatcherBox>.fromOpaque(userInfo).takeUnretainedValue().onChange()
}

/// A CoreAudio listener on the device list and on the default input and output devices.
/// Start and stop on the main thread; `onChange` runs on the watcher's queue.
public final class AudioDeviceWatcher {
    private let queue = DispatchQueue(label: "LocalMonitor.audio-notifications", qos: .utility)
    private let onChange: () -> Void
    private var listener: AudioObjectPropertyListenerBlock?
    private var selectors: [AudioObjectPropertySelector] = []

    public init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    @discardableResult
    public func start() -> Bool {
        if listener != nil { return true }
        let onChange = self.onChange
        let block: AudioObjectPropertyListenerBlock = { _, _ in onChange() }
        let system = AudioObjectID(kAudioObjectSystemObject)
        var added: [AudioObjectPropertySelector] = []
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice,
                         kAudioHardwarePropertyDefaultInputDevice] {
            var address = AudioDeviceReader.propertyAddress(selector)
            if AudioObjectAddPropertyListenerBlock(system, &address, queue, block) == noErr { added.append(selector) }
        }
        guard !added.isEmpty else { return false }
        listener = block
        selectors = added
        return true
    }

    public func stop() {
        guard let listener else { return }
        let system = AudioObjectID(kAudioObjectSystemObject)
        for selector in selectors {
            var address = AudioDeviceReader.propertyAddress(selector)
            _ = AudioObjectRemovePropertyListenerBlock(system, &address, queue, listener)
        }
        self.listener = nil
        selectors = []
    }
}

/// GameController connect and disconnect notifications, on the main queue.
public final class ControllerWatcher {
    private let onChange: () -> Void
    private var observers: [NSObjectProtocol] = []

    public init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    public func start() {
        guard observers.isEmpty else { return }
        let onChange = self.onChange
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                onChange()
            })
        }
    }

    public func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
    }
}

/// All four sources behind one switch. `onChange` is called on the main thread, possibly in
/// bursts (a hub brings its devices with it); the caller coalesces. Start and stop on the main
/// thread.
@MainActor
public final class PeripheralWatcher {
    private let usb: USBDeviceWatcher
    private let displays: DisplayWatcher
    private let audio: AudioDeviceWatcher
    private let controllers: ControllerWatcher
    private(set) public var isRunning = false

    public init(onChange: @escaping @MainActor () -> Void) {
        let relay: () -> Void = {
            DispatchQueue.main.async { MainActor.assumeIsolated { onChange() } }
        }
        usb = USBDeviceWatcher(onChange: relay)
        displays = DisplayWatcher(onChange: relay)
        audio = AudioDeviceWatcher(onChange: relay)
        controllers = ControllerWatcher(onChange: relay)
    }

    public func start() {
        guard !isRunning else { return }
        isRunning = true
        usb.start()
        displays.start()
        audio.start()
        controllers.start()
    }

    public func stop() {
        guard isRunning else { return }
        isRunning = false
        usb.stop()
        displays.stop()
        audio.stop()
        controllers.stop()
    }
}
