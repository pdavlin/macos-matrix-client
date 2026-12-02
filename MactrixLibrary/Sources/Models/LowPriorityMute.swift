import Foundation

/// The rooms that Low Priority muted, with the notification mode each room
/// had before (MATRIX-273).
///
/// A push rule cannot read the `m.lowpriority` tag, so a Low Priority room
/// also gets the server mute (`RoomNotificationMode.mute`). The record tells
/// that mute apart from a mute the user set: a room in the record gets its
/// earlier mode back when it leaves Low Priority, and a muted room with no
/// record stays muted.
///
/// Stored in global account data under `eventType`:
///
/// ```json
/// {"rooms": {"!a:davlin.io": {"previous_mode": "mentions"}}}
/// ```
public struct LowPriorityMuteRecord: Equatable, Sendable, Codable {
    /// The global account-data event type (contract §11, 2026-12-02).
    public static let eventType = "io.davlin.round.low_priority_mute"

    /// The user-defined notification mode a room had before Low Priority
    /// muted it.
    public enum PreviousMode: String, Equatable, Sendable, Codable {
        /// `RoomNotificationMode.allMessages`.
        case all
        /// `RoomNotificationMode.mentionsAndKeywordsOnly`.
        case mentions
        /// No user-defined mode: the account's default for the room.
        case `default`
    }

    /// One room that Low Priority muted.
    public typealias Entry = LowPriorityMuteEntry

    /// The muted rooms, keyed by room ID.
    public var rooms: [String: Entry]

    public init(rooms: [String: Entry] = [:]) {
        self.rooms = rooms
    }

    /// Parses the account data content. A missing (`json` is nil) or
    /// unreadable event is an empty record.
    public static func read(_ json: String?) -> LowPriorityMuteRecord {
        guard let json else { return LowPriorityMuteRecord() }
        return (try? JSONDecoder().decode(LowPriorityMuteRecord.self, from: Data(json.utf8))) ?? LowPriorityMuteRecord()
    }

    /// The content to write. Keys are sorted so equal records encode to the
    /// same string.
    public func jsonString() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard let json = String(bytes: data, encoding: .utf8) else {
            throw EncodingError.invalidValue(self, .init(codingPath: [], debugDescription: "JSONEncoder produced non-UTF-8 output"))
        }
        return json
    }
}

/// One room of `LowPriorityMuteRecord`.
public struct LowPriorityMuteEntry: Equatable, Sendable, Codable {
    public var previousMode: LowPriorityMuteRecord.PreviousMode

    public init(previousMode: LowPriorityMuteRecord.PreviousMode) {
        self.previousMode = previousMode
    }

    private enum CodingKeys: String, CodingKey {
        case previousMode = "previous_mode"
    }
}

/// What Low Priority does to the server notification mode of one room
/// (MATRIX-273). Pure decision logic, so the rule is unit tested without the
/// SDK.
public enum LowPriorityMuteRule {
    /// A user-defined room notification mode, as the SDK's
    /// `RoomNotificationMode` has it.
    public enum Mode: Equatable, Sendable {
        case allMessages
        case mentionsAndKeywordsOnly
        case mute
    }

    /// The change to make to one room.
    public enum Action: Equatable, Sendable {
        /// Change nothing.
        case none
        /// Store `previous` in the record, then set the `.mute` mode.
        case mute(previous: LowPriorityMuteRecord.PreviousMode)
        /// Set the room back to `previous`, then remove its record entry.
        case restore(LowPriorityMuteRecord.PreviousMode)
        /// Remove the room's record entry, and do not change its mode.
        case forget
    }

    /// The change for one room.
    ///
    /// - A Low Priority room that is muted stays as it is, with or without
    ///   an entry.
    /// - A Low Priority room that is not muted gets the mute. Its entry
    ///   keeps the mode from before Low Priority; with no entry, the current
    ///   mode goes in the record.
    /// - A room out of Low Priority with an entry gets its earlier mode back
    ///   when it is muted. When something else (another client) already
    ///   changed its mode, only the entry goes.
    /// - A room out of Low Priority with no entry stays as it is: a muted
    ///   room with no entry was muted by the user.
    ///
    /// - Parameters:
    ///   - isLowPriority: the room has the low priority tag.
    ///   - userDefinedMode: the room's user-defined mode, nil for the
    ///     default.
    ///   - entry: the room's record entry, if any.
    public static func action(
        isLowPriority: Bool,
        userDefinedMode: Mode?,
        entry: LowPriorityMuteRecord.Entry?
    ) -> Action {
        if isLowPriority {
            switch userDefinedMode {
            case .mute: return .none
            case .allMessages: return .mute(previous: entry?.previousMode ?? .all)
            case .mentionsAndKeywordsOnly: return .mute(previous: entry?.previousMode ?? .mentions)
            case nil: return .mute(previous: entry?.previousMode ?? .default)
            }
        }
        guard let entry else { return .none }
        return userDefinedMode == .mute ? .restore(entry.previousMode) : .forget
    }

    /// Whether the room can need a change, from the state the Dock badge
    /// tracker already has. The reconcile reads the user-defined mode only
    /// for these rooms.
    ///
    /// - Parameters:
    ///   - isLowPriority: the room has the low priority tag.
    ///   - isMuted: `RoomInfo.isMuted`.
    ///   - hasEntry: the room is in the record.
    public static func needsCheck(isLowPriority: Bool, isMuted: Bool, hasEntry: Bool) -> Bool {
        isLowPriority ? !isMuted : hasEntry
    }
}
