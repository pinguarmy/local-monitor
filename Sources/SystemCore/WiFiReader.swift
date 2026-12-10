import Foundation
import CoreWLAN

// Wi-Fi link quality through the public CoreWLAN framework. It needs no Location permission
// because it never asks which network this is: the network name (SSID), the access point's
// address (BSSID), the country code, the interface's hardware address and its BSD name are
// never requested. Those accessors are not called anywhere in this file, so nothing here can
// return them. No scan is started and nothing about the connection is changed.

/// What the Wi-Fi interface is doing, as far as link quality is concerned.
public enum WiFiState: String, Codable, Sendable {
    /// The Mac has no Wi-Fi interface (or the system does not offer one to this process).
    case noInterface
    /// Wi-Fi is switched off.
    case off
    /// Wi-Fi is on but the interface reports no signal: not joined to a network.
    case notConnected
    /// Joined to a network; `WiFiSnapshot.link` is present.
    case connected
}

/// The radio band of the current channel.
public enum WiFiBand: String, Codable, Sendable {
    case band2GHz = "2.4GHz"
    case band5GHz = "5GHz"
    case band6GHz = "6GHz"
}

/// The 802.11 generation in use on the current link.
public enum WiFiPHYMode: String, Codable, Sendable {
    case a = "802.11a"
    case b = "802.11b"
    case g = "802.11g"
    /// Wi-Fi 4.
    case n = "802.11n"
    /// Wi-Fi 5.
    case ac = "802.11ac"
    /// Wi-Fi 6 and 6E.
    case ax = "802.11ax"
    /// Wi-Fi 7.
    case be = "802.11be"
}

/// The quality of the current Wi-Fi link. Exists only while the interface reports a signal.
public struct WiFiLink: Codable, Sendable, Equatable {
    /// Received signal strength in dBm, -120...-1. Closer to zero is stronger: about -50 is
    /// excellent, below -75 is weak.
    public let rssiDBm: Int
    /// Noise floor in dBm, -120...-1. Nil when the driver reports none.
    public let noiseDBm: Int?
    /// Signal-to-noise ratio in dB: `rssiDBm - noiseDBm`. Nil without a noise measurement.
    public let snrDB: Int?
    /// The rate the interface currently transmits at, in Mbit/s. This is the negotiated link
    /// rate, not measured throughput. Nil when the driver reports none.
    public let transmitRateMbps: Double?
    /// The channel number (1...14 on 2.4 GHz, 36...177 on 5 GHz, 1...233 on 6 GHz).
    public let channelNumber: Int?
    public let band: WiFiBand?
    /// Channel width in MHz: 20, 40, 80 or 160.
    public let channelWidthMHz: Int?
    public let phyMode: WiFiPHYMode?

    public init(rssiDBm: Int, noiseDBm: Int? = nil, snrDB: Int? = nil, transmitRateMbps: Double? = nil,
                channelNumber: Int? = nil, band: WiFiBand? = nil, channelWidthMHz: Int? = nil, phyMode: WiFiPHYMode? = nil) {
        self.rssiDBm = rssiDBm
        self.noiseDBm = noiseDBm
        self.snrDB = snrDB
        self.transmitRateMbps = transmitRateMbps
        self.channelNumber = channelNumber
        self.band = band
        self.channelWidthMHz = channelWidthMHz
        self.phyMode = phyMode
    }
}

/// One Wi-Fi reading. `link` is nil unless `state` is `.connected`.
public struct WiFiSnapshot: Codable, Sendable, Equatable {
    public let timestamp: Date
    public let state: WiFiState
    public let link: WiFiLink?

    public init(timestamp: Date = Date(), state: WiFiState, link: WiFiLink? = nil) {
        self.timestamp = timestamp
        self.state = state
        self.link = link
    }
}

/// Reads the default Wi-Fi interface. Every value is a synchronous round trip to the system's
/// Wi-Fi service. Measured on an M2: 4 ms per reading back to back and about 9 ms at a slow
/// cadence, of which about 1 ms is CPU and the rest waiting. So own one instance on a
/// background queue, never call it on the main thread, and read at a slow cadence: every 5 to
/// 10 seconds while the value is on screen.
/// Not thread-safe and not Sendable: one queue per instance.
public final class WiFiReader {
    /// The shared client is created by the first read (8 to 17 ms in all), not by `init`.
    private lazy var client = CWWiFiClient.shared()

    public init() {}

    public func read() -> WiFiSnapshot {
        let timestamp = Date()
        // Asked for again on every read (it is cached by the framework): the default
        // interface can change, and a reader created before Wi-Fi hardware appeared recovers.
        guard let interface = client.interface() else { return WiFiSnapshot(timestamp: timestamp, state: .noInterface) }
        guard interface.powerOn() else { return WiFiSnapshot(timestamp: timestamp, state: .off) }
        let channel = interface.wlanChannel().map {
            WiFiChannelValues(number: $0.channelNumber, bandRaw: $0.channelBand.rawValue, widthRaw: $0.channelWidth.rawValue)
        }
        let link = WiFiMetrics.link(rssi: interface.rssiValue(), noise: interface.noiseMeasurement(),
                                    transmitRate: interface.transmitRate(), channel: channel,
                                    phyModeRaw: interface.activePHYMode().rawValue)
        return WiFiSnapshot(timestamp: timestamp, state: link == nil ? .notConnected : .connected, link: link)
    }
}

/// A channel as CoreWLAN describes it, reduced to three integers.
struct WiFiChannelValues: Equatable {
    let number: Int
    /// CWChannelBand: 1 = 2.4 GHz, 2 = 5 GHz, 3 = 6 GHz, 0 = unknown.
    let bandRaw: Int
    /// CWChannelWidth: 1 = 20 MHz, 2 = 40 MHz, 3 = 80 MHz, 4 = 160 MHz, 0 = unknown.
    let widthRaw: Int
}

/// The checks between CoreWLAN's numbers and a published link. Pure, so they are tested
/// without a radio. The raw values are the ones CoreWLANTypes.h documents; a value outside
/// them (a newer band, width or mode) is left out rather than guessed.
enum WiFiMetrics {
    /// Nil when the interface reports no signal. CoreWLAN answers 0 dBm for an interface that
    /// is not joined to a network, and a real received level is always negative.
    static func link(rssi: Int, noise: Int, transmitRate: Double, channel: WiFiChannelValues?, phyModeRaw: Int) -> WiFiLink? {
        guard (-120 ... -1).contains(rssi) else { return nil }
        let noiseDBm = (-120 ... -1).contains(noise) ? noise : nil
        let rate = transmitRate.isFinite && transmitRate > 0 && transmitRate <= 100_000 ? transmitRate : nil
        let number = channel.flatMap { (1...233).contains($0.number) ? $0.number : nil }
        return WiFiLink(rssiDBm: rssi, noiseDBm: noiseDBm, snrDB: noiseDBm.map { rssi - $0 }, transmitRateMbps: rate,
                        channelNumber: number, band: channel.flatMap { band(raw: $0.bandRaw) },
                        channelWidthMHz: channel.flatMap { widthMHz(raw: $0.widthRaw) }, phyMode: phyMode(raw: phyModeRaw))
    }

    static func band(raw: Int) -> WiFiBand? {
        switch raw {
        case 1: return .band2GHz
        case 2: return .band5GHz
        case 3: return .band6GHz
        default: return nil
        }
    }

    static func widthMHz(raw: Int) -> Int? {
        switch raw {
        case 1: return 20
        case 2: return 40
        case 3: return 80
        case 4: return 160
        default: return nil
        }
    }

    static func phyMode(raw: Int) -> WiFiPHYMode? {
        switch raw {
        case 1: return .a
        case 2: return .b
        case 3: return .g
        case 4: return .n
        case 5: return .ac
        case 6: return .ax
        case 7: return .be
        default: return nil
        }
    }
}
