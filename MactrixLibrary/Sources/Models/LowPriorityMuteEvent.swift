import Foundation

// MATRIX-306: the Low Priority mute record of each kind of device
// (`StampedMap`).

/// One room of the Low Priority mute record. The value is the mode that the
/// room had before Low Priority muted it.
public struct LowPriorityMuteKey: StampedKey {
    public var roomId: String

    public init(_ roomId: String) {
        self.roomId = roomId
    }

    public static func ownStamp(of _: LowPriorityMuteRecord.PreviousMode) -> Int64 {
        0
    }

    /// With the same stamp, the removal wins: with no entry the room stays
    /// as it is, and an entry could end a mute that the user set.
    public func tieRank(of value: LowPriorityMuteRecord.PreviousMode?) -> [Int64] {
        switch value {
        case nil: [0]
        case .default: [1]
        case .mentions: [2]
        case .all: [3]
        }
    }
}

private struct StoredMuteRoom: Codable {
    var previousMode: LowPriorityMuteRecord.PreviousMode?
    var changedAt: Int64

    enum CodingKeys: String, CodingKey {
        case previousMode = "previous_mode"
        case changedAt = "changed_at"
    }
}

private struct StoredMuteEvent: Codable {
    var version: Int
    var rooms: [String: StoredMuteRoom]
}

/// The rooms that one kind of device muted for Low Priority, or whose entry
/// it removed, in the global account data event `eventType(of:)`:
///
/// ```json
/// {"version": 1, "rooms": {"!a:davlin.io": {"previous_mode": "mentions", "changed_at": 1765900000000},
///   "!b:davlin.io": {"changed_at": 1765900000000}}}
/// ```
///
/// An entry with no `previous_mode` is a removal. A build that adds a field
/// must raise the version: this build does not keep fields that it does not
/// know.
public struct LowPriorityMuteEvent: Equatable, Sendable {
    struct NewerVersion: Error {}

    static let currentVersion = 1

    var rooms: StampedMap<LowPriorityMuteKey>

    /// The names are permanent: the server cannot delete account data. The
    /// Mac does not use the old event (`LowPriorityMuteRecord.eventType`),
    /// because a build from before MATRIX-306 reads a record with a removal
    /// as empty, and then writes it back with no entries.
    public static func eventType(of device: DeviceKind) -> String {
        "\(LowPriorityMuteRecord.eventType).\(device.rawValue)"
    }

    /// Parses the account data content. `json` is nil when the event is
    /// unset. An unreadable or newer event throws, so it is never overwritten.
    static func read(_ json: String?) throws -> LowPriorityMuteEvent {
        guard let json else { return LowPriorityMuteEvent(rooms: .init()) }
        let stored = try JSONDecoder().decode(StoredMuteEvent.self, from: Data(json.utf8))
        guard stored.version <= currentVersion else { throw NewerVersion() }
        return LowPriorityMuteEvent(rooms: .init(Dictionary(uniqueKeysWithValues: stored.rooms.map { roomId, room in
            (LowPriorityMuteKey(roomId), .init(value: room.previousMode, stamp: room.changedAt))
        })))
    }

    /// The content to write. Keys are sorted so equal events encode to the
    /// same string.
    public func jsonString() throws -> String {
        let stored = StoredMuteEvent(
            version: Self.currentVersion,
            rooms: Dictionary(uniqueKeysWithValues: rooms.entries.map { key, entry in
                (key.roomId, StoredMuteRoom(previousMode: entry.value, changedAt: entry.stamp))
            })
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(stored)
        guard let json = String(bytes: data, encoding: .utf8) else {
            throw EncodingError.invalidValue(self, .init(codingPath: [], debugDescription: "JSONEncoder produced non-UTF-8 output"))
        }
        return json
    }
}

/// The Low Priority mute records of all devices, as one device sees them.
public struct LowPriorityMuteReplicas: Sendable {
    private let device: DeviceKind
    private var replicas = StampedReplicas<LowPriorityMuteKey>()

    public init(device: DeviceKind) {
        self.device = device
    }

    /// The merged record.
    public var record: LowPriorityMuteRecord {
        LowPriorityMuteRecord(rooms: Dictionary(uniqueKeysWithValues: replicas.merged.entries.compactMap { key, entry in
            entry.value.map { (key.roomId, LowPriorityMuteRecord.Entry(previousMode: $0)) }
        }))
    }

    /// Takes the events of the local store, as JSON. Throws when one is
    /// unreadable or newer.
    ///
    /// The old event has no stamps, so its entries are the oldest: an entry
    /// or a removal in a new event wins. A build from before MATRIX-306 can
    /// still write it from an old copy, and bring back an entry that a new
    /// build removed. The removal in the new event stays as long as the old
    /// event has the room, so that entry does not count.
    ///
    /// - Parameters:
    ///   - events: the event of each kind of device.
    ///   - old: the event of the builds from before MATRIX-306. Only a Mac
    ///     wrote it.
    ///   - isOneState: whether the store had all the events at one time
    ///     (`StampedReplicas.read(_:device:old:isOneState:)`).
    public mutating func read(_ events: [DeviceKind: String], old: String?, isOneState: Bool = true) throws(DeviceEventProblem) {
        var maps: [DeviceKind: StampedMap<LowPriorityMuteKey>] = [:]
        for (kind, json) in events {
            do {
                maps[kind] = try LowPriorityMuteEvent.read(json).rooms
            } catch is LowPriorityMuteEvent.NewerVersion {
                throw .newerVersion(kind)
            } catch {
                throw .unreadable(kind)
            }
        }
        guard let oldRooms = try? LowPriorityMuteRecord.read(old).rooms else { throw .unreadable(.mac) }
        let oldMap = StampedMap<LowPriorityMuteKey>(Dictionary(uniqueKeysWithValues: oldRooms.map { roomId, entry in
            (LowPriorityMuteKey(roomId), .init(value: entry.previousMode, stamp: 0))
        }))
        replicas.read(maps, device: device, old: oldMap, isOneState: isOneState)
    }

    /// This device's event after the change of one room, or nil when it
    /// changes nothing.
    ///
    /// - Parameter previousMode: the mode from before Low Priority, or nil to
    ///   remove the entry. A removal ends the entry that this device sees.
    public func event(
        settingPreviousMode previousMode: LowPriorityMuteRecord.PreviousMode?,
        of roomId: String,
        now: Date
    ) -> LowPriorityMuteEvent? {
        replicas.event(
            after: [(LowPriorityMuteKey(roomId), previousMode)],
            kind: previousMode == nil ? .automatic : .action,
            now: now
        ).map(LowPriorityMuteEvent.init(rooms:))
    }

    /// The server has `event`.
    public mutating func didWrite(_ event: LowPriorityMuteEvent) {
        replicas.didWrite(event.rooms)
    }
}
