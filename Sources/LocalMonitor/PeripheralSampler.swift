import Foundation
import DeviceCore

// The Devices tab's peripherals: USB devices, displays, audio devices, game controllers and,
// behind an opt-in switch, every connected Bluetooth device. Read while the tab is visible
// only: once when it appears, again when an event source says something changed (USB
// attach / detach, display reconfiguration, the audio device list, a controller connecting),
// on ⌘R, and on the accessory timer (30 s, 60 s in Low Power Mode) for what has no event
// (controller batteries, the Bluetooth list). The event sources exist only while the tab is
// visible, as the iPhone subscription does.

/// The connected Bluetooth list behind its switch.
enum BluetoothListState: Equatable {
    /// The switch is off: nothing is listed and IOBluetooth is never touched.
    case off
    /// macOS is asking the user for Bluetooth access.
    case requesting
    /// The switch is on, but the user has not been asked yet (access was reset since).
    case notAsked
    /// The user said no, or a profile does not allow it.
    case denied
    /// This Mac cannot list Bluetooth devices.
    case unavailable
    case listed([BluetoothDeviceInfo])
}

/// Everything the Devices tab shows besides iPhones, iPads and battery accessories.
struct PeripheralReadings: Equatable {
    /// Nil until the first read.
    var snapshot: PeripheralSnapshot?
    var bluetooth: BluetoothListState = .off

    static let none = PeripheralReadings()
}

/// The Devices tab's peripheral readings; written by `PeripheralSampler` only.
@MainActor
final class PeripheralStore: ObservableObject {
    @Published private(set) var readings: PeripheralReadings

    init(readings: PeripheralReadings = .none) {
        self.readings = readings
    }

    func publish(_ readings: PeripheralReadings) {
        if readings != self.readings { self.readings = readings }
    }

    func update(_ change: (inout PeripheralReadings) -> Void) {
        var next = readings
        change(&next)
        publish(next)
    }
}

/// Stops the event sources that `PeripheralSources.watch` started. Once.
final class PeripheralWatchToken {
    private var stopAction: (() -> Void)?

    init(stop: @escaping () -> Void) {
        stopAction = stop
    }

    func stop() {
        stopAction?()
        stopAction = nil
    }
}

/// Where the readings come from: the core readers in the app, fakes in the checks.
final class PeripheralSources: @unchecked Sendable {
    /// On the sampler's utility queue: the IORegistry walk and the CoreAudio device list.
    let background: () -> (usb: [USBDeviceInfo]?, audio: [AudioDeviceInfo]?)
    /// On the main thread: displays (AppKit names them) and game controllers.
    let foreground: @MainActor () -> (displays: [DisplayInfo]?, controllers: [ControllerInfo]?)
    /// On the main thread; never asks.
    let bluetoothAccess: @MainActor () -> BluetoothAuthorization
    /// On the main thread, only when the user turned the switch on: lets macOS ask.
    let requestBluetooth: @MainActor (@escaping @MainActor (BluetoothAuthorization) -> Void) -> Void
    /// On the main thread, only while the switch is on and access is allowed.
    let bluetooth: @MainActor () -> [BluetoothDeviceInfo]?
    /// On the main thread: starts the event sources, which call back on the main thread.
    let watch: @MainActor (@escaping @MainActor () -> Void) -> PeripheralWatchToken

    init(background: @escaping () -> (usb: [USBDeviceInfo]?, audio: [AudioDeviceInfo]?),
         foreground: @escaping @MainActor () -> (displays: [DisplayInfo]?, controllers: [ControllerInfo]?),
         bluetoothAccess: @escaping @MainActor () -> BluetoothAuthorization,
         requestBluetooth: @escaping @MainActor (@escaping @MainActor (BluetoothAuthorization) -> Void) -> Void,
         bluetooth: @escaping @MainActor () -> [BluetoothDeviceInfo]?,
         watch: @escaping @MainActor (@escaping @MainActor () -> Void) -> PeripheralWatchToken) {
        self.background = background
        self.foreground = foreground
        self.bluetoothAccess = bluetoothAccess
        self.requestBluetooth = requestBluetooth
        self.bluetooth = bluetooth
        self.watch = watch
    }

    /// The core readers and watchers.
    static func live() -> PeripheralSources {
        PeripheralSources(
            background: { (USBDeviceReader.read(), AudioDeviceReader.read()) },
            foreground: { (DisplayReader.read(), ControllerReader.read()) },
            bluetoothAccess: { BluetoothAccess.status },
            requestBluetooth: { completion in BluetoothAccess.request(completion) },
            bluetooth: { BluetoothDeviceReader.read() },
            watch: { onChange in
                let watcher = PeripheralWatcher(onChange: onChange)
                watcher.start()
                return PeripheralWatchToken { MainActor.assumeIsolated { watcher.stop() } }
            })
    }

    /// Reads nothing: previews and checks that are not about peripherals.
    static var none: PeripheralSources {
        PeripheralSources(background: { (nil, nil) }, foreground: { (nil, nil) },
                          bluetoothAccess: { .unsupported }, requestBluetooth: { completion in completion(.unsupported) },
                          bluetooth: { nil }, watch: { _ in PeripheralWatchToken {} })
    }
}

/// Runs the peripheral reads and publishes them into the `PeripheralStore`. `MonitorModel`
/// makes it active exactly while the Devices tab is visible; inactive, it holds no event
/// source, no timer and reads nothing.
@MainActor
final class PeripheralSampler {
    /// Events closer together than this become one read.
    static let coalescing: TimeInterval = 0.3
    /// An event-driven read comes no sooner than this after the previous read: a cable with a
    /// bad contact costs a read a second, not one per event.
    static let minimumEventSpacing: TimeInterval = 1

    private let queue = DispatchQueue(label: "local.monitor.peripherals", qos: .utility)
    private let sources: PeripheralSources
    private let store: PeripheralStore
    private let settings: DeviceViewSettings
    /// Called after every publish; the model updates the tab strip's device count.
    var onPublish: (() -> Void)?
    private var token: PeripheralWatchToken?
    private var generation = 0
    private var inFlight = false
    private var pending = false
    private var changeTimer: Timer?
    private var lastReadAt: TimeInterval?
    private var requestingBluetooth = false
    /// Reads requested so far (counted when they start).
    private(set) var readCount = 0
    /// Events from the watchers so far.
    private(set) var eventCount = 0

    init(store: PeripheralStore, settings: DeviceViewSettings, sources: PeripheralSources) {
        self.store = store
        self.settings = settings
        self.sources = sources
    }

    /// True while the event sources are held (the Devices tab is visible).
    var isWatching: Bool { token != nil }
    var isChangePending: Bool { changeTimer != nil }

    /// Starts or stops: the event sources, and one read on start.
    func setActive(_ active: Bool) {
        guard active != isWatching else { return }
        generation += 1
        changeTimer?.invalidate()
        changeTimer = nil
        if active {
            token = sources.watch { [weak self] in self?.eventArrived() }
            read()
        } else {
            token?.stop()
            token = nil
            pending = false
        }
    }

    /// One read now, or right after the one in flight. Nothing while inactive.
    func read() {
        guard isWatching else { return }
        guard !inFlight else {
            pending = true
            return
        }
        inFlight = true
        readCount += 1
        lastReadAt = ProcessInfo.processInfo.systemUptime
        let session = generation
        let sources = self.sources
        queue.async { [weak self] in
            let background = sources.background()
            Task { @MainActor [weak self] in
                self?.finishRead(usb: background.usb, audio: background.audio, session: session)
            }
        }
    }

    private func finishRead(usb: [USBDeviceInfo]?, audio: [AudioDeviceInfo]?, session: Int) {
        inFlight = false
        if session == generation, isWatching {
            let foreground = sources.foreground()
            let snapshot = PeripheralSnapshot(usb: usb, displays: foreground.displays, audio: audio,
                                              controllers: foreground.controllers)
            store.publish(PeripheralReadings(snapshot: snapshot, bluetooth: bluetoothState()))
            onPublish?()
        }
        if pending, isWatching {
            pending = false
            read()
        }
    }

    /// A watcher reported a change: one read after the coalescing delay, spaced from the last.
    func eventArrived() {
        guard isWatching else { return }
        eventCount += 1
        guard changeTimer == nil else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let spacing = lastReadAt.map { $0 + Self.minimumEventSpacing - now } ?? 0
        let session = generation
        let timer = Timer(timeInterval: max(Self.coalescing, spacing), repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.generation == session else { return }
                self.changeTimer = nil
                self.read()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        changeTimer = timer
    }

    /// The user turned "Show all Bluetooth devices" on or off. Turning it on is the only thing
    /// that can make macOS ask for Bluetooth access.
    func setShowsAllBluetooth(_ shows: Bool) {
        settings.setShowsAllBluetooth(shows)
        guard shows else {
            store.update { $0.bluetooth = .off }
            onPublish?()
            return
        }
        guard sources.bluetoothAccess() == .notDetermined else {
            refreshBluetooth()
            return
        }
        // Already asking: the answer will come once.
        guard !requestingBluetooth else { return }
        requestingBluetooth = true
        store.update { $0.bluetooth = .requesting }
        sources.requestBluetooth { [weak self] _ in
            guard let self else { return }
            self.requestingBluetooth = false
            self.refreshBluetooth()
        }
    }

    /// The Bluetooth part alone, after the switch or the answer changed. While inactive it only
    /// clears the waiting state; the next read fills the list.
    private func refreshBluetooth() {
        guard isWatching else {
            if store.readings.bluetooth == .requesting { store.update { $0.bluetooth = .notAsked } }
            return
        }
        let state = bluetoothState()
        store.update { $0.bluetooth = state }
        onPublish?()
    }

    private func bluetoothState() -> BluetoothListState {
        guard settings.showsAllBluetooth else { return .off }
        if requestingBluetooth { return .requesting }
        switch sources.bluetoothAccess() {
        case .allowed: return sources.bluetooth().map { .listed($0) } ?? .unavailable
        case .denied, .restricted: return .denied
        case .notDetermined: return .notAsked
        case .unsupported: return .unavailable
        }
    }
}
