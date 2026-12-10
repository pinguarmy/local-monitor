import Foundation
import Darwin

/// Interface byte counters: one routing-table sysctl lists the interfaces, then one interface
/// MIB sysctl per eligible interface whose counters moved since the last read gets its 64-bit
/// byte counters.
///
/// NET_RT_IFLIST2 returns one RTM_IFINFO2 record per interface. Asking for the link-level
/// family only (AF_LINK) makes the kernel leave out every IPv4/IPv6 address record, so the
/// buffer never contains an IP address; of each record only the fixed header and the interface
/// name are read, never the link-layer (MAC) address stored after the name. Its byte counters
/// are declared 64-bit, but on macOS 27 they carry only the low 32 bits (measured: exactly
/// 5 x 2^32 bytes short of `netstat -ib` on an interface that had moved 22 GB), so they would
/// wrap every 4 GiB. The interface MIB ({CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA,
/// index, IFDATA_GENERAL}, the source of `netstat -ib`) returns the full counters; of its
/// reply (`ifmibdata`: name, queue figures, `if_data64`, no address of any kind) only the
/// name and the two byte counters are read. An interface whose routing-table counters are
/// exactly what they were at the last read has not moved (both would have to advance by a
/// multiple of 4 GiB), so its full counters from that read are reused: idle ports cost
/// nothing after the first read. Only when the MIB call fails for an interface are the
/// routing-table counters used, marked as possibly 32-bit.
/// Not thread-safe: the buffers and the kind cache belong to the owner's queue.
final class NetworkReader {
    private var buffer = [UInt8](repeating: 0, count: 16 * 1024)
    private var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, AF_LINK, NET_RT_IFLIST2, 0]
    /// The interface index goes into element 4 before each call.
    private var interfaceMIB: [Int32] = [CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, 0, IFDATA_GENERAL]
    private var interfaceData = ifmibdata()
    /// The MIB's last answer per interface index.
    private var full: [UInt32: FullCounters] = [:]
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
        let counted = eligible.map { record -> Record in
            if let cached = Self.reusable(full[record.index], for: record) {
                return Self.withFullCounters(record, (cached.name, cached.received, cached.sent))
            }
            let result = Self.withFullCounters(record, fullCounters(index: record.index))
            full[record.index] = result.wrapsAt32Bits ? nil : FullCounters(name: record.name, listedReceived: record.received, listedSent: record.sent,
                                                                           received: result.received, sent: result.sent)
            return result
        }
        let named = classify(counted)
        // Forget interfaces that are gone, so a reused index is looked at again.
        if kinds.count > named.count { kinds = kinds.filter { seen.contains($0.key) } }
        if full.count > named.count { full = full.filter { seen.contains($0.key) } }
        return named.sorted { $0.index < $1.index }
    }

    struct Record: Equatable {
        let index: UInt32
        let name: String
        let flags: UInt32
        let received: UInt64
        let sent: UInt64
        /// True for the routing-table counters, which may hold only the low 32 bits.
        var wrapsAt32Bits = true
    }

    /// One interface's full counters from the MIB, with the routing-table counters that were
    /// listed for it in the same read.
    struct FullCounters: Equatable {
        let name: String
        let listedReceived: UInt64
        let listedSent: UInt64
        let received: UInt64
        let sent: UInt64
    }

    /// `cached` when it still describes `record`: same interface name and the same
    /// routing-table counters in both directions, so the interface has not moved since.
    static func reusable(_ cached: FullCounters?, for record: Record) -> FullCounters? {
        guard let cached, !record.name.isEmpty, cached.name == record.name,
              cached.listedReceived == record.received, cached.listedSent == record.sent else { return nil }
        return cached
    }

    /// The interface MIB's answer for `index`: its name and full byte counters. Nil when the
    /// call fails or returns something other than one `ifmibdata`.
    private func fullCounters(index: UInt32) -> (name: String, received: UInt64, sent: UInt64)? {
        interfaceMIB[4] = Int32(bitPattern: index)
        var size = MemoryLayout<ifmibdata>.size
        guard sysctl(&interfaceMIB, u_int(interfaceMIB.count), &interfaceData, &size, nil, 0) == 0,
              size == MemoryLayout<ifmibdata>.size else { return nil }
        let name = withUnsafeBytes(of: interfaceData.ifmd_name) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return (name, interfaceData.ifmd_data.ifi_ibytes, interfaceData.ifmd_data.ifi_obytes)
    }

    /// The record with the MIB's 64-bit counters when the MIB answered for the same interface
    /// (an index can be handed to a new interface between the two calls: then the names
    /// differ). Otherwise the record keeps its routing-table counters, marked as possibly 32-bit.
    static func withFullCounters(_ record: Record, _ full: (name: String, received: UInt64, sent: UInt64)?) -> Record {
        guard let full, !record.name.isEmpty, full.name == record.name else { return record }
        return Record(index: record.index, name: record.name, flags: record.flags, received: full.received, sent: full.sent, wrapsAt32Bits: false)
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
            return InterfaceCounters(index: record.index, received: record.received, sent: record.sent, name: record.name, kind: kind,
                                     wrapsAt32Bits: record.wrapsAt32Bits)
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
