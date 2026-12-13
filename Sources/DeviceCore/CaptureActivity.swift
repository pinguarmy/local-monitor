import Foundation
import CoreAudio
import CoreMediaIO

// Whether a microphone or a camera is in use, by any app. Each device is only asked whether
// some process runs it (CoreAudio's and CoreMediaIO's "is running somewhere"): nothing is
// opened or recorded, no process is named, and macOS asks for no permission. Which app uses
// a device is not read: CoreAudio's process list would say, but reading it makes the audio
// daemon consult the microphone permission, and it counts system services that are not recording.

/// Whether capture devices of one kind run in some process.
public enum CaptureState: String, Codable, Sendable, CaseIterable {
    case notInUse
    case inUse
    /// Microphones only: the running device also plays sound (a headset), so it may be running
    /// for playback alone.
    case inUseOrPlaying
}

/// One reading of `CaptureActivityReader`.
public struct CaptureActivity: Codable, Sendable, Equatable {
    public let timestamp: Date
    /// Nil when CoreAudio could not list its devices.
    public let microphone: CaptureState?
    /// Nil when CoreMediaIO could not list its devices. Never `inUseOrPlaying`.
    public let camera: CaptureState?

    public init(timestamp: Date = Date(), microphone: CaptureState?, camera: CaptureState?) {
        self.timestamp = timestamp
        self.microphone = microphone
        self.camera = camera
    }
}

enum CaptureDecoder {
    /// From the audio devices as `AudioDeviceDecoder` keeps them (visible, alive, with channels):
    /// in use when a running device only records; in use or playing when every running device
    /// with inputs also has outputs.
    static func microphone(_ devices: [AudioDeviceInfo]?) -> CaptureState? {
        guard let devices else { return nil }
        let running = devices.filter { $0.isInput && $0.isRunning == true }
        if running.contains(where: { !$0.isOutput }) { return .inUse }
        return running.isEmpty ? .notInUse : .inUseOrPlaying
    }

    /// One flag per camera device.
    static func camera(running: [Bool]?) -> CaptureState? {
        running.map { $0.contains(true) ? .inUse : .notInUse }
    }
}

/// Reads `CaptureActivity`. Any thread. The first read in a process sets CoreAudio and
/// CoreMediaIO up: 15 to 27 ms of CPU, 70 to 170 ms in all, and about 100 lines in the system
/// log (M2, M5 Pro). Later reads take 0.1 to 0.2 ms of CPU and about 0.5 ms in all, mostly
/// waiting for the audio daemon.
public enum CaptureActivityReader {
    public static func read() -> CaptureActivity {
        let audio = AudioDeviceReader.collect(details: false).map(AudioDeviceDecoder.decode)
        return CaptureActivity(microphone: CaptureDecoder.microphone(audio), camera: CaptureDecoder.camera(running: cameraFlags()))
    }

    /// Whether each CoreMediaIO device runs in some process. Nil when the list could not be read.
    static func cameraFlags() -> [Bool]? {
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var address = cameraAddress(kCMIOHardwarePropertyDevices)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == 0 else { return nil }
        let count = min(Int(size) / MemoryLayout<CMIOObjectID>.size, 64)
        guard count > 0 else { return [] }
        var ids = [CMIOObjectID](repeating: 0, count: count)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, UInt32(count * MemoryLayout<CMIOObjectID>.size), &used, &ids) == 0 else { return nil }
        return ids.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size).map { id in
            var running = cameraAddress(kCMIODevicePropertyDeviceIsRunningSomewhere)
            var value: UInt32 = 0
            var length: UInt32 = 0
            let status = CMIOObjectGetPropertyData(id, &running, 0, nil, UInt32(MemoryLayout<UInt32>.size), &length, &value)
            return status == 0 && value != 0
        }
    }

    private static func cameraAddress(_ selector: Int) -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: CMIOObjectPropertySelector(selector),
                                  mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }
}
