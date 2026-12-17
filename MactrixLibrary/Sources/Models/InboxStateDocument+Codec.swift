import Foundation

// MATRIX-206: the JSON codec of the inbox-state account data. The wire
// format is in `InboxStateDocument`'s comment. Fields this build does not
// know are kept, at the top level, in each room entry, and in each room's
// stamps, so a newer build's fields survive a write from this one.

private enum InboxStateKey {
    static let version = "version"
    static let rooms = "rooms"
    static let stamps = "stamps"
    static let archivedAt = "archived_at"
    static let snoozedUntil = "snoozed_until"
    static let snoozedAt = "snoozed_at"
    static let remindAt = "remind_at"
    static let remindSetAt = "remind_set_at"

    static let documentKeys: Set<String> = [version, rooms, stamps]
    static let roomKeys: Set<String> = [archivedAt, snoozedUntil, snoozedAt, remindAt, remindSetAt]
}

/// One room entry on the wire: the known fields plus the ones this build
/// does not know.
private struct StoredInboxRoom: Codable {
    var state: InboxRoomState
    var unknownFields: [String: JSONValue]

    init(state: InboxRoomState, unknownFields: [String: JSONValue]) {
        self.state = state
        self.unknownFields = unknownFields
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyCodingKey.self)
        func date(_ key: String) throws -> Date? {
            try container.decodeIfPresent(Int64.self, forKey: AnyCodingKey(key)).map(Self.date(milliseconds:))
        }
        state = try InboxRoomState(
            archivedAt: date(InboxStateKey.archivedAt),
            snoozedUntil: date(InboxStateKey.snoozedUntil),
            snoozedAt: date(InboxStateKey.snoozedAt),
            remindAt: date(InboxStateKey.remindAt),
            remindSetAt: date(InboxStateKey.remindSetAt)
        )
        var unknown: [String: JSONValue] = [:]
        for key in container.allKeys where !InboxStateKey.roomKeys.contains(key.stringValue) {
            unknown[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
        }
        unknownFields = unknown
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AnyCodingKey.self)
        for (key, value) in unknownFields {
            try container.encode(value, forKey: AnyCodingKey(key))
        }
        func encode(_ date: Date?, _ key: String) throws {
            try container.encodeIfPresent(date.map(Self.milliseconds(of:)), forKey: AnyCodingKey(key))
        }
        try encode(state.archivedAt, InboxStateKey.archivedAt)
        try encode(state.snoozedUntil, InboxStateKey.snoozedUntil)
        try encode(state.snoozedAt, InboxStateKey.snoozedAt)
        try encode(state.remindAt, InboxStateKey.remindAt)
        try encode(state.remindSetAt, InboxStateKey.remindSetAt)
    }

    static func date(milliseconds: Int64) -> Date {
        InboxRoomState.date(milliseconds: milliseconds)
    }

    static func milliseconds(of date: Date) -> Int64 {
        InboxRoomState.milliseconds(of: date)
    }
}

/// The stamps of one room on the wire: the known parts plus the ones this
/// build does not know.
private struct StoredInboxStamps: Codable {
    var stamps: [InboxRegister: Int64]
    var unknown: [String: JSONValue]

    init(stamps: [InboxRegister: Int64], unknown: [String: JSONValue]) {
        self.stamps = stamps
        self.unknown = unknown
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyCodingKey.self)
        (stamps, unknown) = ([:], [:])
        for key in container.allKeys {
            if let register = InboxRegister(rawValue: key.stringValue) {
                stamps[register] = try container.decode(Int64.self, forKey: key)
            } else {
                unknown[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
            }
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AnyCodingKey.self)
        for (key, value) in unknown {
            try container.encode(value, forKey: AnyCodingKey(key))
        }
        for (register, stamp) in stamps {
            try container.encode(stamp, forKey: AnyCodingKey(register.rawValue))
        }
    }
}

extension InboxStateDocument: Codable {
    /// Decodes the account data content. A missing `version` reads as
    /// version 1, a missing `rooms` as no rooms.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: AnyCodingKey.self)
        let version = try container.decodeIfPresent(Int.self, forKey: AnyCodingKey(InboxStateKey.version))
            ?? Self.currentVersion
        let stored = try container.decodeIfPresent([String: StoredInboxRoom].self, forKey: AnyCodingKey(InboxStateKey.rooms)) ?? [:]
        let stamps = try container.decodeIfPresent([String: StoredInboxStamps].self, forKey: AnyCodingKey(InboxStateKey.stamps)) ?? [:]
        var unknown: [String: JSONValue] = [:]
        for key in container.allKeys where !InboxStateKey.documentKeys.contains(key.stringValue) {
            unknown[key.stringValue] = try container.decode(JSONValue.self, forKey: key)
        }
        self.init(
            version: version,
            rooms: stored.mapValues(\.state),
            stamps: stamps.mapValues(\.stamps),
            unknownStamps: stamps.mapValues(\.unknown),
            unknownFields: unknown,
            roomUnknownFields: stored.mapValues(\.unknownFields)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: AnyCodingKey.self)
        for (key, value) in unknownFields {
            try container.encode(value, forKey: AnyCodingKey(key))
        }
        try container.encode(version, forKey: AnyCodingKey(InboxStateKey.version))
        var stored: [String: StoredInboxRoom] = [:]
        for roomId in Set(rooms.keys).union(roomUnknownFields.keys) {
            stored[roomId] = StoredInboxRoom(state: state(of: roomId), unknownFields: roomUnknownFields[roomId] ?? [:])
        }
        try container.encode(stored, forKey: AnyCodingKey(InboxStateKey.rooms))
        var storedStamps: [String: StoredInboxStamps] = [:]
        for roomId in Set(stamps.keys).union(unknownStamps.keys) {
            storedStamps[roomId] = StoredInboxStamps(stamps: stamps[roomId] ?? [:], unknown: unknownStamps[roomId] ?? [:])
        }
        if !storedStamps.isEmpty {
            try container.encode(storedStamps, forKey: AnyCodingKey(InboxStateKey.stamps))
        }
    }

    /// The content to write. Keys are sorted so equal documents encode to
    /// the same string.
    public func jsonString() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard let json = String(bytes: data, encoding: .utf8) else {
            throw EncodingError.invalidValue(self, .init(codingPath: [], debugDescription: "JSONEncoder produced non-UTF-8 output"))
        }
        return json
    }

    /// Parses the account data content. `json` is nil when the event is
    /// unset.
    public static func read(_ json: String?) -> InboxStateReadResult {
        guard let json else { return .empty }
        do {
            return try .parsed(JSONDecoder().decode(InboxStateDocument.self, from: Data(json.utf8)))
        } catch {
            return .unreadable(raw: json, reason: String(describing: error))
        }
    }
}

/// The result of reading the inbox-state account data (MATRIX-206).
public enum InboxStateReadResult: Equatable, Sendable {
    /// The account has no inbox-state event yet. Writes start from an empty
    /// document.
    case empty
    /// The event parsed.
    case parsed(InboxStateDocument)
    /// The event exists but did not parse. Every chat shows in the Inbox
    /// and every write is refused, so a bug in this build cannot destroy
    /// data it could not read.
    case unreadable(raw: String, reason: String)

    /// The states to show: none when the event is missing or unreadable.
    public var document: InboxStateDocument {
        switch self {
        case .empty, .unreadable: InboxStateDocument()
        case let .parsed(document): document
        }
    }

    /// The document a mutation may start from, or nil when writing is
    /// unsafe: the event is unreadable or has a newer `version`.
    public var writableBase: InboxStateDocument? {
        switch self {
        case .empty: InboxStateDocument()
        case let .parsed(document): document.isWritable ? document : nil
        case .unreadable: nil
        }
    }
}
