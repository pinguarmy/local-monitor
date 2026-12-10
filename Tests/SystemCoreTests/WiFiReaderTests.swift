import Foundation
@testable import SystemCore
#if !SYSTEM_STANDALONE
import XCTest
#endif

final class WiFiReaderTests: XCTestCase {
    private let channel = WiFiChannelValues(number: 116, bandRaw: 2, widthRaw: 3)

    func testLinkNeedsANegativeSignalLevel() {
        // The values an M2 MacBook Air reported on an 802.11ac network.
        let link = WiFiMetrics.link(rssi: -56, noise: -90, transmitRate: 130, channel: channel, phyModeRaw: 5)
        XCTAssertEqual(link, WiFiLink(rssiDBm: -56, noiseDBm: -90, snrDB: 34, transmitRateMbps: 130, channelNumber: 116,
                                      band: .band5GHz, channelWidthMHz: 80, phyMode: .ac))
        // CoreWLAN answers 0 dBm when the interface is not joined to a network: no link at
        // all, whatever the other values say.
        XCTAssertNil(WiFiMetrics.link(rssi: 0, noise: -90, transmitRate: 130, channel: channel, phyModeRaw: 5))
        XCTAssertNil(WiFiMetrics.link(rssi: 12, noise: -90, transmitRate: 130, channel: channel, phyModeRaw: 5))
        XCTAssertNil(WiFiMetrics.link(rssi: -121, noise: -90, transmitRate: 130, channel: channel, phyModeRaw: 5))
        XCTAssertEqual(WiFiMetrics.link(rssi: -1, noise: 0, transmitRate: 0, channel: nil, phyModeRaw: 0)?.rssiDBm, -1)
        XCTAssertEqual(WiFiMetrics.link(rssi: -120, noise: 0, transmitRate: 0, channel: nil, phyModeRaw: 0)?.rssiDBm, -120)
    }

    func testNoiseRateAndChannelAreCheckedIndependently() {
        // A signal alone is a link; everything else is simply unknown, never zero.
        let bare = WiFiMetrics.link(rssi: -70, noise: 0, transmitRate: 0, channel: nil, phyModeRaw: 0)
        XCTAssertEqual(bare, WiFiLink(rssiDBm: -70))
        XCTAssertNil(bare?.noiseDBm)
        XCTAssertNil(bare?.snrDB)
        XCTAssertNil(bare?.transmitRateMbps)
        XCTAssertNil(bare?.channelNumber)
        for noise in [0, 5, -121] {
            let link = WiFiMetrics.link(rssi: -70, noise: noise, transmitRate: 54, channel: channel, phyModeRaw: 3)
            XCTAssertNil(link?.noiseDBm)
            XCTAssertNil(link?.snrDB)
            XCTAssertEqual(link?.transmitRateMbps, 54)
        }
        // Noise louder than the signal is a negative ratio, reported as measured.
        XCTAssertEqual(WiFiMetrics.link(rssi: -90, noise: -85, transmitRate: 6, channel: channel, phyModeRaw: 3)?.snrDB, -5)
        for rate in [0, -1, Double.nan, Double.infinity, 100_001] {
            XCTAssertNil(WiFiMetrics.link(rssi: -70, noise: -90, transmitRate: rate, channel: channel, phyModeRaw: 3)?.transmitRateMbps)
        }
        XCTAssertEqual(WiFiMetrics.link(rssi: -70, noise: -90, transmitRate: 5764.5, channel: channel, phyModeRaw: 7)?.transmitRateMbps, 5764.5)
        for number in [0, -3, 234] {
            let odd = WiFiChannelValues(number: number, bandRaw: 2, widthRaw: 1)
            let link = WiFiMetrics.link(rssi: -70, noise: -90, transmitRate: 54, channel: odd, phyModeRaw: 3)
            XCTAssertNil(link?.channelNumber)
            // The band and width of that channel object are still what the system said.
            XCTAssertEqual(link?.band, .band5GHz)
            XCTAssertEqual(link?.channelWidthMHz, 20)
        }
        XCTAssertEqual(WiFiMetrics.link(rssi: -70, noise: -90, transmitRate: 54, channel: WiFiChannelValues(number: 233, bandRaw: 3, widthRaw: 4),
                                        phyModeRaw: 6)?.channelNumber, 233)
    }

    func testBandWidthAndModeUseOnlyDocumentedRawValues() {
        XCTAssertEqual(WiFiMetrics.band(raw: 1), .band2GHz)
        XCTAssertEqual(WiFiMetrics.band(raw: 2), .band5GHz)
        XCTAssertEqual(WiFiMetrics.band(raw: 3), .band6GHz)
        XCTAssertEqual([20, 40, 80, 160], (1...4).map { WiFiMetrics.widthMHz(raw: $0) ?? -1 })
        XCTAssertEqual([WiFiPHYMode.a, .b, .g, .n, .ac, .ax, .be], (1...7).compactMap { WiFiMetrics.phyMode(raw: $0) })
        // 0 is "unknown" in all three; a value newer than this code is not guessed.
        for raw in [0, -1, 4, 99] { XCTAssertNil(WiFiMetrics.band(raw: raw)) }
        for raw in [0, -1, 5, 99] { XCTAssertNil(WiFiMetrics.widthMHz(raw: raw)) }
        for raw in [0, -1, 8, 99] { XCTAssertNil(WiFiMetrics.phyMode(raw: raw)) }
        XCTAssertEqual(WiFiBand.band2GHz.rawValue, "2.4GHz")
        XCTAssertEqual(WiFiPHYMode.ax.rawValue, "802.11ax")
    }

    func testWiFiSnapshotJSONHasNoNetworkIdentity() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let link = WiFiMetrics.link(rssi: -56, noise: -90, transmitRate: 130, channel: channel, phyModeRaw: 5)
        let snapshot = WiFiSnapshot(timestamp: date, state: .connected, link: link)
        let data = try SnapshotJSON.line(snapshot)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        XCTAssertEqual(try decoder.decode(WiFiSnapshot.self, from: data), snapshot)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertEqual(text, "{\"link\":{\"band\":\"5GHz\",\"channelNumber\":116,\"channelWidthMHz\":80,\"noiseDBm\":-90,\"phyMode\":\"802.11ac\",\"rssiDBm\":-56,\"snrDB\":34,\"transmitRateMbps\":130},\"state\":\"connected\",\"timestamp\":\"2023-11-14T22:13:20Z\"}\n")
        // The exact text above is the whole object: no key for a network name, an address or
        // a country exists, and none can appear.
        for forbidden in ["\"ssid\"", "\"bssid\"", "address", "country", "name\""] {
            XCTAssertFalse(text.lowercased().contains(forbidden))
        }
        let off = String(decoding: try SnapshotJSON.line(WiFiSnapshot(timestamp: date, state: .off)), as: UTF8.self)
        XCTAssertEqual(off, "{\"state\":\"off\",\"timestamp\":\"2023-11-14T22:13:20Z\"}\n")
        XCTAssertEqual(WiFiState.noInterface.rawValue, "noInterface")
        XCTAssertEqual(WiFiState.notConnected.rawValue, "notConnected")
    }

    /// Reads the real interface. Called by the standalone runner's --live mode only.
    static func verifyLive() throws {
        let reader = WiFiReader()
        let firstStart = ProcessInfo.processInfo.systemUptime
        let first = reader.read()
        let firstCost = ProcessInfo.processInfo.systemUptime - firstStart
        let secondStart = ProcessInfo.processInfo.systemUptime
        let second = reader.read()
        let secondCost = ProcessInfo.processInfo.systemUptime - secondStart
        XCTAssertEqual(first.link != nil, first.state == .connected)
        XCTAssertEqual(second.link != nil, second.state == .connected)
        if let link = second.link {
            XCTAssertTrue((-120 ... -1).contains(link.rssiDBm))
            if let noise = link.noiseDBm, let snr = link.snrDB { XCTAssertEqual(snr, link.rssiDBm - noise) }
            if let rate = link.transmitRateMbps { XCTAssertTrue(rate > 0) }
        }
        print("LIVE wifi_first_read_ms=\(firstCost * 1000) wifi_second_read_ms=\(secondCost * 1000)")
        print(String(decoding: try SnapshotJSON.pretty(second), as: UTF8.self))
    }
}
