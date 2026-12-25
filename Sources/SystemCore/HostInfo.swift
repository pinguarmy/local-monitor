import Foundation
import Darwin

/// Facts about this Mac that stay the same while it is up: read them once and keep the value.
///
/// Nothing here identifies the machine or its owner. The model identifier is the code shared
/// by every Mac of that type. The computer name, host name, user name, serial number and
/// hardware UUID are never read: the reader does not ask the kernel for them at all.
public struct HostInfo: Codable, Sendable, Equatable {
    /// The processor's name as the kernel reports it: "Apple M2", or an Intel brand string.
    public let chipName: String?
    /// The hardware model code, for example "Mac14,2".
    public let modelIdentifier: String?
    /// Logical CPUs (hw.logicalcpu). Nil only when the kernel does not answer.
    public let logicalCoreCount: Int?
    /// Physical cores (hw.physicalcpu). Differs from the logical count on Intel with Hyper-Threading.
    public let physicalCoreCount: Int?
    /// Logical performance cores, counted the same way as `CPUStats.performanceCoreCount`.
    /// Nil where the layout is unknown (Intel).
    public let performanceCoreCount: Int?
    /// Logical efficiency cores. Nil where the layout is unknown (Intel).
    public let efficiencyCoreCount: Int?
    /// Logical super cores (M5 chips). Nil where there are none.
    public let superCoreCount: Int?
    /// Installed RAM in bytes (hw.memsize).
    public let memoryBytes: UInt64?
    /// macOS version, for example "27.0.1".
    public let osVersion: String?
    /// macOS build, for example "26A434".
    public let osBuild: String?
    /// Darwin kernel release, for example "27.0.0".
    public let kernelRelease: String?
    /// GPU cores of the accelerator `SystemSnapshot.gpu` describes. Nil when the driver does
    /// not publish a count (Intel and AMD graphics).
    public let gpuCoreCount: Int?
    /// When the Mac started (kern.boottime). `Date().timeIntervalSince(bootTime)` includes time
    /// asleep, like `SystemSnapshot.secondsSinceBoot`. The kernel moves this value when the
    /// clock is set, so it can differ by a moment between two reads.
    public let bootTime: Date?

    public init(chipName: String? = nil, modelIdentifier: String? = nil, logicalCoreCount: Int? = nil,
                physicalCoreCount: Int? = nil, performanceCoreCount: Int? = nil, efficiencyCoreCount: Int? = nil,
                memoryBytes: UInt64? = nil, osVersion: String? = nil, osBuild: String? = nil,
                kernelRelease: String? = nil, gpuCoreCount: Int? = nil, bootTime: Date? = nil, superCoreCount: Int? = nil) {
        self.chipName = chipName
        self.modelIdentifier = modelIdentifier
        self.logicalCoreCount = logicalCoreCount
        self.physicalCoreCount = physicalCoreCount
        self.performanceCoreCount = performanceCoreCount
        self.efficiencyCoreCount = efficiencyCoreCount
        self.superCoreCount = superCoreCount
        self.memoryBytes = memoryBytes
        self.osVersion = osVersion
        self.osBuild = osBuild
        self.kernelRelease = kernelRelease
        self.gpuCoreCount = gpuCoreCount
        self.bootTime = bootTime
    }
}

/// Reads `HostInfo`. Stateless: call it from any thread, but not from the main one (the GPU
/// lookup walks the registry once, about a millisecond) and not per sample: nothing it returns
/// changes while the Mac is up.
public enum HostInfoReader {
    public static func read() -> HostInfo {
        let logical = Sysctl.int32("hw.logicalcpu").flatMap { $0 > 0 ? Int($0) : nil }
        let kinds = logical.flatMap { CPUReader.coreKinds(logicalCount: $0) }
        let boot = Sysctl.timeValue("kern.boottime")
        return HostInfo(
            chipName: HostFacts.text(Sysctl.bytes("machdep.cpu.brand_string")),
            modelIdentifier: HostFacts.token(Sysctl.bytes("hw.model"), extra: ",-_"),
            logicalCoreCount: logical,
            physicalCoreCount: Sysctl.int32("hw.physicalcpu").flatMap { $0 > 0 ? Int($0) : nil },
            performanceCoreCount: kinds.map { $0.filter { $0 == .performance }.count },
            efficiencyCoreCount: kinds.map { $0.filter { $0 == .efficiency }.count },
            memoryBytes: Sysctl.uint64("hw.memsize").flatMap { $0 > 0 ? $0 : nil },
            osVersion: HostFacts.token(Sysctl.bytes("kern.osproductversion")),
            osBuild: HostFacts.token(Sysctl.bytes("kern.osversion")),
            kernelRelease: HostFacts.token(Sysctl.bytes("kern.osrelease")),
            // The same choice of accelerator as every system sample, made once more here.
            gpuCoreCount: GPUReader().read(uptime: ProcessInfo.processInfo.systemUptime)?.coreCount,
            bootTime: boot.flatMap { HostFacts.bootDate(seconds: Int64($0.tv_sec), microseconds: Int64($0.tv_usec), now: Date()) },
            superCoreCount: SystemMetrics.superCoreCount(kinds))
    }
}

/// The checks between the kernel's bytes and a published fact. Pure, so they are tested
/// without a kernel. A value that fails its check is left out, never repaired.
enum HostFacts {
    /// A display string: the bytes up to the first NUL, valid UTF-8, without control
    /// characters, runs of white space collapsed, 1...128 characters.
    static func text(_ bytes: [UInt8]?) -> String? {
        guard let bytes else { return nil }
        let end = bytes.firstIndex(of: 0) ?? bytes.endIndex
        guard let raw = String(bytes: bytes[..<end], encoding: .utf8) else { return nil }
        guard !raw.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else { return nil }
        let words = raw.split(whereSeparator: { $0 == " " }).joined(separator: " ")
        return (1...128).contains(words.count) ? words : nil
    }

    /// A code such as a version or a model: ASCII letters, digits, dots and the characters
    /// in `extra`, 1...48 characters, nothing else.
    static func token(_ bytes: [UInt8]?, extra: String = "") -> String? {
        guard let text = text(bytes), text.count <= 48 else { return nil }
        let allowed = text.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && (CharacterSet.alphanumerics.contains(scalar) || scalar == "." || extra.unicodeScalars.contains(scalar))
        }
        return allowed ? text : nil
    }

    /// kern.boottime as a date. Nil for a zeroed or malformed value and for one that lies in
    /// the future (a minute of slack for a clock being set).
    static func bootDate(seconds: Int64, microseconds: Int64, now: Date) -> Date? {
        // 978307200 = 2001-01-01, before any Mac this runs on was started.
        guard seconds > 978_307_200, (0..<1_000_000).contains(microseconds) else { return nil }
        let date = Date(timeIntervalSince1970: Double(seconds) + Double(microseconds) / 1_000_000)
        return date <= now.addingTimeInterval(60) ? date : nil
    }
}

extension Sysctl {
    /// The raw bytes of a string-valued name. Nil when the kernel does not know the name or
    /// the value is empty or implausibly large.
    static func bytes(_ name: String) -> [UInt8]? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0, size <= 1024 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname(name, &buffer, &size, nil, 0) == 0, size > 0, size <= buffer.count else { return nil }
        return Array(buffer.prefix(size))
    }

    /// A `timeval` such as kern.boottime. Nil unless the kernel wrote exactly its size.
    static func timeValue(_ name: String) -> timeval? {
        var value = timeval()
        var size = MemoryLayout<timeval>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0, size == MemoryLayout<timeval>.size else { return nil }
        return value
    }
}
