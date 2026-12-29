import Foundation

/// The rules of round-ingest for one event (MATRIX-329, MATRIX-330). The
/// server refuses a whole batch with a 400 for one bad event, so the
/// recorder checks each event before it goes in the store.
///
/// A length is a count of Unicode code points (`unicodeScalars.count`),
/// as the server counts.
public enum AnalyticsValidation {
    public static let maxNameLength = 64
    public static let maxKeyLength = 64
    public static let maxKeys = 64
    public static let maxStringLength = AnalyticsValue.maxStringLength
    /// A device field of a batch: `device_id`, `app_version`, `build`,
    /// `os_version`.
    public static let maxDeviceFieldLength = 64
    /// 2020-01-01 to 2100-01-01, in unix ms.
    public static let timestamps: ClosedRange<Int64> = 1_577_836_800_000 ... 4_102_444_800_000

    /// Why the server would refuse an event.
    public enum Problem: String, Sendable {
        case name
        case key
        case tooManyKeys = "too_many_keys"
        case string
        case timestamp
    }

    /// The first rule that `record` breaks, or nil.
    public static func problem(in record: AnalyticsRecord) -> Problem? {
        if !isName(record.name) { return .name }
        if !timestamps.contains(record.ts) { return .timestamp }
        if record.props.count > maxKeys { return .tooManyKeys }
        for (key, value) in record.props {
            if !isKey(key) { return .key }
            if case let .string(text) = value, !isPropString(text) { return .string }
        }
        return nil
    }

    /// `^[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+$`, at most 64 code points.
    public static func isName(_ name: String) -> Bool {
        guard name.unicodeScalars.count <= maxNameLength else { return false }
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && parts.allSatisfy { isKeyPattern($0.unicodeScalars) }
    }

    /// `^[a-z][a-z0-9_]*$`, at most 64 code points.
    public static func isKey(_ key: String) -> Bool {
        key.unicodeScalars.count <= maxKeyLength && isKeyPattern(key.unicodeScalars)
    }

    /// At most 256 code points, and no NUL.
    public static func isPropString(_ text: String) -> Bool {
        text.unicodeScalars.count <= maxStringLength && !text.unicodeScalars.contains("\u{0}")
    }

    /// A device field as the server takes it: 1 to 64 code points, no NUL.
    /// An empty or whitespace-only value is `unknown` (the server trims
    /// it), and a long one is cut.
    public static func deviceField(_ value: String) -> String {
        let trimmed = value.filter { $0 != "\u{0}" }.trimmingCharacters(in: .whitespacesAndNewlines)
        let scalars = trimmed.unicodeScalars.prefix(maxDeviceFieldLength)
        return scalars.isEmpty ? "unknown" : String(String.UnicodeScalarView(scalars))
    }

    private static func isKeyPattern(_ scalars: some Collection<Unicode.Scalar>) -> Bool {
        guard let first = scalars.first, ("a" ... "z").contains(first) else { return false }
        return scalars.dropFirst().allSatisfy { ("a" ... "z").contains($0) || ("0" ... "9").contains($0) || $0 == "_" }
    }
}
