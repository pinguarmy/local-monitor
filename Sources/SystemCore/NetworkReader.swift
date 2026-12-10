import Foundation
import Darwin

/// Interface byte counters from one routing-table sysctl per sample.
///
/// NET_RT_IFLIST2 returns one RTM_IFINFO2 record per interface with 64-bit counters. Asking
/// for the link-level family only (AF_LINK) makes the kernel leave out every IPv4/IPv6 address
/// record, so the buffer never contains an IP address; of each record only the fixed header
/// and the interface name are read, never the link-layer (MAC) address stored after the name.
/// Not thread-safe: the buffer and the kind cache belong to the owner's queue.
final class NetworkReader {
    private var buffer = [UInt8](repeating: 0, count: 16 * 1024)
    private var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_LINK, NET_RT_IFLIST2, 0]
    /// Wi-Fi or Ethernet per interface index; the name detects an index that was reused.
    private var kinds: [UInt32: (name: String, kind: NetworkInterfaceKind)] = [:]

    /// The eligible interfaces (see `SystemMetrics.isEligibleInterface`), one per index, sorted
    /// by index. Empty when none is up; nil when the kernel read or the parse failed.
    func read() -> [InterfaceCounters]? {
        var size = buffer.count
        var status = sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0)
        if status != 0, errno == ENOMEM {
            // More interfaces than the buffer holds: ask for the size, grow with headroom, retry once.
            var needed = 0
            guard sysctl(&mib, u_int(mib.count), nil, &needed, nil, 0) == 0, needed > 0, needed <= 1_048_576 else { return nil }
            buffer = [UInt8](repeating: 0, count: needed + needed / 2)
            size = buffer.count
            status = sysctl(&mib, u_int(mib.count), &buffer, &size, nil, 0)
        }
        guard status == 0, size > 0, size <= buffer.count else { return nil }
        guard let records = buffer.withUnsafeBytes({ Self.parse(buffer: $0, size: size) }) else { return nil }
        var seen = Set<UInt32>()
        let eligible = records.filter { $0.index > 0 && SystemMetrics.isEligibleInterface(name: $0.name, flags: $0.flags) && seen.insert($0.index).inserted }
        let named = classify(eligible)
        // Forget interfaces that are gone, so a reused index is looked at again.
        if kinds.count > named.count { kinds = kinds.filter { seen.contains($0.key) } }
        return named.sorted { $0.index < $1.index }
    }

    struct Record {
        let index: UInt32
        let name: String
        let flags: UInt32
        let received: UInt64
        let sent: UInt64
    }

    /// Walks the routing messages; nil when the buffer is malformed.
    static func parse(buffer: UnsafeRawBufferPointer, size: Int) -> [Record]? {
        var records: [Record] = []
        let headerSize = MemoryLayout<if_msghdr2>.size
        var offset = 0
        while offset + 4 <= size {
            // Every routing message starts with its length (2 bytes), a version and a type byte.
            let length = Int(buffer.loadUnaligned(fromByteOffset: offset, as: UInt16.self))
            guard length >= 4, offset + length <= size else { return nil }
            if buffer[offset + 3] == UInt8(RTM_IFINFO2), length >= headerSize {
                let message = buffer.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                var name = ""
                // The header is followed by a sockaddr_dl: len, family, index (2 bytes), type,
                // name length, address length, selector length, then the name bytes.
                let address = offset + headerSize
                if message.ifm_addrs & RTA_IFP != 0, address + 8 <= offset + length, buffer[address + 1] == UInt8(AF_LINK) {
                    let nameLength = Int(buffer[address + 5])
                    if nameLength > 0, nameLength <= Int(IFNAMSIZ), address + 8 + nameLength <= offset + length {
                        name = String(decoding: UnsafeRawBufferPointer(rebasing: buffer[(address + 8)..<(address + 8 + nameLength)]), as: UTF8.self)
                    }
                }
                records.append(Record(index: UInt32(message.ifm_index), name: name, flags: UInt32(bitPattern: message.ifm_flags),
                                      received: message.ifm_data.ifi_ibytes, sent: message.ifm_data.ifi_obytes))
            }
            offset += length
        }
        return offset == size ? records : nil
    }

    /// Adds Wi-Fi / Ethernet. An interface is asked once, when it first appears.
    private func classify(_ records: [Record]) -> [InterfaceCounters] {
        var socketDescriptor: Int32 = -1
        defer { if socketDescriptor >= 0 { close(socketDescriptor) } }
        return records.map { record in
            let kind: NetworkInterfaceKind
            if let known = kinds[record.index], known.name == record.name {
                kind = known.kind
            } else {
                // A local-domain datagram socket that is never bound or connected: it only
                // gives the ioctl a file descriptor to travel on. Nothing is sent anywhere.
                if socketDescriptor < 0 { socketDescriptor = socket(AF_UNIX, SOCK_DGRAM, 0) }
                kind = Self.mediaKind(name: record.name, socket: socketDescriptor) ?? .other
                kinds[record.index] = (record.name, kind)
            }
            return InterfaceCounters(index: record.index, received: record.received, sent: record.sent, name: record.name, kind: kind)
        }
    }

    /// _IOWR('i', 56, struct ifmediareq); the header that defines it is not visible to Swift.
    /// The struct is packed to 4 bytes: char name[16], five ints, one pointer = 44 bytes.
    private static let SIOCGIFMEDIA: UInt = 0xC02C_6938

    /// Nil when the interface has no media information or the query fails.
    private static func mediaKind(name: String, socket descriptor: Int32) -> NetworkInterfaceKind? {
        let utf8 = Array(name.utf8)
        guard descriptor >= 0, !utf8.isEmpty, utf8.count < Int(IFNAMSIZ) else { return nil }
        var request = [UInt8](repeating: 0, count: 44)
        request.replaceSubrange(0..<utf8.count, with: utf8)
        guard request.withUnsafeMutableBytes({ ioctl(descriptor, SIOCGIFMEDIA, $0.baseAddress!) }) == 0 else { return nil }
        // ifm_current is the first int after the 16-byte name.
        return SystemMetrics.interfaceKind(mediaWord: request.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: Int32.self) })
    }
}
