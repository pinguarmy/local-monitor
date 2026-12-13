import Foundation
#if !DEVICE_STANDALONE
import XCTest
#endif
@testable import DeviceCore

/// Whether a microphone or a camera is in use, from made-up device flags. Every name below is
/// invented.
final class CaptureActivityTests: XCTestCase {
    private func device(input: Int, output: Int, running: Bool?) -> AudioDeviceInfo {
        AudioDeviceInfo(id: "audio-1", inputChannels: input, outputChannels: output, isRunning: running)
    }

    func testMicrophoneStateComesFromRunningInputDevices() {
        let microphone = device(input: 1, output: 0, running: true)
        let speakers = device(input: 0, output: 2, running: true)
        let headset = device(input: 1, output: 2, running: true)
        XCTAssertEqual(CaptureDecoder.microphone([microphone, speakers]), .inUse)
        // Playing sound alone is not recording.
        XCTAssertEqual(CaptureDecoder.microphone([speakers]), .notInUse)
        // A headset runs for playback too: it may only be playing.
        XCTAssertEqual(CaptureDecoder.microphone([headset]), .inUseOrPlaying)
        XCTAssertEqual(CaptureDecoder.microphone([headset, microphone]), .inUse)
        let idle: [AudioDeviceInfo] = [device(input: 1, output: 0, running: false), device(input: 1, output: 0, running: nil)]
        XCTAssertEqual(CaptureDecoder.microphone(idle), .notInUse)
        XCTAssertEqual(CaptureDecoder.microphone([]), .notInUse)
        XCTAssertNil(CaptureDecoder.microphone(nil))
        // Through the audio decoder: a hidden device that runs (an aggregate in front of the real
        // microphone) is left out like the device list leaves it out.
        let hidden = RawAudioDevice(name: nil, transport: 0, inputChannels: 1, outputChannels: 0, sampleRate: 0, isHidden: true,
                                    isAlive: true, isDefaultInput: false, isDefaultOutput: false, isRunning: true)
        var visible = hidden
        visible.isHidden = false
        XCTAssertEqual(CaptureDecoder.microphone(AudioDeviceDecoder.decode([hidden])), .notInUse)
        XCTAssertEqual(CaptureDecoder.microphone(AudioDeviceDecoder.decode([hidden, visible])), .inUse)
        XCTAssertEqual(AudioDeviceDecoder.decode([visible]).first?.isRunning, true)
    }

    func testCameraStateComesFromRunningFlags() {
        XCTAssertEqual(CaptureDecoder.camera(running: [false, true]), .inUse)
        XCTAssertEqual(CaptureDecoder.camera(running: [false, false]), .notInUse)
        XCTAssertEqual(CaptureDecoder.camera(running: []), .notInUse)
        XCTAssertNil(CaptureDecoder.camera(running: nil))
    }

    func testCaptureJSONAndTheAudioRunningFlagAreAdditive() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let activity = CaptureActivity(timestamp: Date(timeIntervalSince1970: 0), microphone: .inUseOrPlaying, camera: nil)
        XCTAssertEqual(String(decoding: try encoder.encode(activity), as: UTF8.self),
                       #"{"microphone":"inUseOrPlaying","timestamp":"1970-01-01T00:00:00Z"}"#)
        // The running flag stays when names are hidden and is absent when it was not read.
        let named = AudioDeviceInfo(id: "audio-1", name: "Desk Microphone", inputChannels: 1, isRunning: true)
        XCTAssertEqual(named.hidingNames().isRunning, true)
        XCTAssertNil(named.hidingNames().name)
        XCTAssertFalse(String(decoding: try encoder.encode(AudioDeviceInfo(id: "audio-2")), as: UTF8.self).contains("isRunning"))
        let old = #"{"id":"audio-1","transport":"usb","inputChannels":1,"outputChannels":0,"isDefaultOutput":false,"isDefaultInput":false}"#
        XCTAssertNil(try JSONDecoder().decode(AudioDeviceInfo.self, from: Data(old.utf8)).isRunning)
    }
}
