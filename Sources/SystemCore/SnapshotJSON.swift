import Foundation

/// The two JSON forms the command-line tool prints. They live here, next to the snapshot
/// types, so that the exact bytes are covered by tests: scripts parse this output.
///
/// Both forms sort keys (the order never depends on the run), write dates as ISO 8601, leave
/// slashes unescaped and omit unknown (nil) values. Explanatory text is English.
public enum SnapshotJSON {
    /// Indented, for people. Ends with a newline.
    public static func pretty<T: Encodable>(_ value: T) throws -> Data {
        try encode(value, formatting: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// One object on one line, ending with a newline (NDJSON / JSON Lines). JSON escapes
    /// line breaks inside strings, so the only newline in the result is the last byte.
    public static func line<T: Encodable>(_ value: T) throws -> Data {
        try encode(value, formatting: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func encode<T: Encodable>(_ value: T, formatting: JSONEncoder.OutputFormatting) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = formatting
        var data = try encoder.encode(value)
        data.append(0x0A)
        return data
    }
}
