import Foundation

/// One value of an event's `props` (MATRIX-330): a string, a number, a
/// bool, or null. The ingest API refuses nested objects and arrays, so the
/// type has none.
public enum AnalyticsValue: Equatable, Sendable {
    case string(String)
    case integer(Int64)
    case double(Double)
    case bool(Bool)
    case null

    /// The longest string value that the ingest API takes.
    public static let maxStringLength = 256

    /// An integer, or null for nil.
    public static func int(_ value: Int?) -> AnalyticsValue {
        value.map { .integer(Int64($0)) } ?? .null
    }

    /// A raw value of an enumerated prop.
    public static func raw(_ value: some RawRepresentable<String>) -> AnalyticsValue {
        .string(value.rawValue)
    }

    /// A raw value of an enumerated prop, or null for nil.
    public static func raw(_ value: (some RawRepresentable<String>)?) -> AnalyticsValue {
        value.map { .string($0.rawValue) } ?? .null
    }
}

extension AnalyticsValue: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        // `Bool` before the numbers, so `true` does not decode as 1, and
        // `Int64` before `Double`, so an integer keeps its exact value.
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .integer(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else {
            self = try .string(container.decode(String.self))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case let .string(value): try container.encode(value)
        case let .integer(value): try container.encode(value)
        case let .double(value): try container.encode(value)
        case let .bool(value): try container.encode(value)
        case .null: try container.encodeNil()
        }
    }
}

/// A Matrix ID in an event: a room, event, or user ID (MATRIX-330).
///
/// A distinct type, so an event case never takes a `String`: the content
/// rule (metadata only) allows IDs, and a test checks that no case has a
/// `String` associated value.
///
/// A value that does not start with a Matrix sigil (`!`, `$`, `@`, `#`) is
/// `invalid`, so free text cannot pass as an ID. No `:` is asked for: a room
/// ID of room version 12 has no server part.
public struct AnalyticsID: Equatable, Hashable, Sendable {
    public let rawValue: String

    public init(_ rawValue: String) {
        let isID = rawValue.unicodeScalars.first.map { "!$@#".unicodeScalars.contains($0) } ?? false
        self.rawValue = isID ? rawValue : "invalid"
    }
}

/// The code of a failure in an event (MATRIX-330): the error's type and
/// enum case, never its message.
///
/// An SDK error such as `ClientError.Generic(msg:details:)` carries a
/// message that can quote a server reply. Only the case label goes here.
public struct AnalyticsErrorCode: Equatable, Hashable, Sendable {
    public let rawValue: String

    /// The longest code.
    static let maxLength = 64

    /// A fixed code of the app, such as a raw value of an enum.
    public init(_ code: some RawRepresentable<String>) {
        self.rawValue = Self.sanitized(code.rawValue)
    }

    /// The cause of an event that did not decrypt, as the `utd` log writes
    /// it.
    public init(_ cause: UnableToDecryptCause) {
        self.rawValue = Self.sanitized(cause.logLabel)
    }

    /// The code of `error`: `Type.case` for a Swift enum, else the
    /// `NSError` domain and code, so that a `URLError` for no connection
    /// and one for a timeout differ.
    public init(error: any Error) {
        let typeName = String(describing: type(of: error))
        let mirror = Mirror(reflecting: error)
        let raw: String
        if mirror.displayStyle == .enum {
            // A case with a payload is a child with the case label. A case
            // without one prints as its name.
            let label = mirror.children.first?.label ?? String(describing: error)
            raw = "\(typeName).\(label)"
        } else {
            let nsError = error as NSError
            raw = "\(nsError.domain).\(nsError.code)"
        }
        self.rawValue = Self.sanitized(raw)
    }

    /// Letters, digits, `_`, `.` and `-` only, at most `maxLength`.
    static func sanitized(_ raw: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_.-")
        let kept = String(raw.filter { allowed.contains($0) }.prefix(maxLength))
        return kept.isEmpty ? "unknown" : kept
    }
}

public extension Duration {
    /// The whole milliseconds of the duration, for an event's timing.
    var milliseconds: Int {
        let (seconds, attoseconds) = components
        return Int(seconds) * 1000 + Int(attoseconds / 1_000_000_000_000_000)
    }
}
