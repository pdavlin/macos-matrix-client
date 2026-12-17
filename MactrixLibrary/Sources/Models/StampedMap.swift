import Foundation

// MATRIX-306: the merge of account data that more than one device writes.
//
// The SDK replaces a whole account data event on a write, and the server has
// no conditional write. So two devices that write one event can lose a change
// of each other. Each kind of device therefore writes its own event, and
// every device merges all the events when it reads them.

/// The kind of device that writes an event. The kind and not the device ID:
/// a new sign-in continues the event of the old one, and no list of events is
/// necessary. Two devices of one kind share one event.
public enum DeviceKind: String, CaseIterable, Sendable {
    case mac
    case iphone
    case ipad
}

/// The key of one value that the devices merge.
public protocol StampedKey: Hashable, Sendable {
    associatedtype Value: Equatable, Sendable

    /// The time that the value itself holds, in milliseconds. An entry is
    /// never older than it. A build from before the stamps writes only this.
    static func ownStamp(of value: Value) -> Int64

    /// Decides between two entries with the same stamp: the lower rank wins.
    /// Two different values never have the same rank. Nil is a removal.
    func tieRank(of value: Value?) -> [Int64]
}

/// Values with the stamp of their last change. The entry with the highest
/// stamp wins, so the order of the merge does not matter and a second merge
/// changes nothing. A removal keeps its entry: without it, an older value of
/// another device would come back.
public struct StampedMap<Key: StampedKey>: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        /// Nil: the value was removed.
        public var value: Key.Value?
        /// Milliseconds since the Unix epoch.
        public var stamp: Int64

        public init(value: Key.Value?, stamp: Int64) {
            self.value = value
            self.stamp = max(stamp, value.map(Key.ownStamp(of:)) ?? 0)
        }
    }

    /// The age of the stamp at which a removal can go (`cleanUp`). An entry
    /// that another device writes later has a later stamp than this: a change
    /// is never queued while the device is offline, and no clock is 30 days
    /// behind. So the age counts from the stamp, the value that the merge
    /// compares, and not from the time of the removal.
    static var removalLifetime: Int64 { 30 * 24 * 60 * 60 * 1000 }

    public internal(set) var entries: [Key: Entry]

    public init(_ entries: [Key: Entry] = [:]) {
        self.entries = entries
    }

    mutating func merge(_ other: StampedMap) {
        for (key, entry) in other.entries {
            guard let current = entries[key] else {
                entries[key] = entry
                continue
            }
            if Self.wins(entry, over: current, key: key) {
                entries[key] = entry
            }
        }
    }

    func merging(_ other: StampedMap) -> StampedMap {
        var result = self
        result.merge(other)
        return result
    }

    private static func wins(_ entry: Entry, over current: Entry, key: Key) -> Bool {
        guard entry.stamp == current.stamp else { return entry.stamp > current.stamp }
        return key.tieRank(of: entry.value).lexicographicallyPrecedes(key.tieRank(of: current.value))
    }

    /// Drops what the merge does not need: an entry that a newer one in
    /// `others` replaces, and an old removal of a key that `others` lacks.
    /// Of two entries with the same stamp both stay, so two devices cannot
    /// drop the same change at the same time.
    ///
    /// An old removal goes only when `stored` has it. The end of an old entry
    /// by a rule is old from the start (`StampedChangeKind.automatic`), and
    /// until sync brings it the store still has the entry that it ends. When
    /// the store has the removal, it also has every event from before it, so
    /// `others` then lacks the key on the server too.
    ///
    /// - Parameters:
    ///   - stored: this device's event in the local store.
    ///   - others: the events of the other devices in the local store.
    mutating func cleanUp(stored: StampedMap, others: StampedMap, now: Int64) {
        entries = entries.filter { key, entry in
            if let other = others.entries[key] {
                return other.stamp <= entry.stamp
            }
            return entry.value != nil || entry.stamp > now - Self.removalLifetime || stored.entries[key] != entry
        }
    }
}

/// Who made a change.
public enum StampedChangeKind: Sendable {
    /// The user, now. The stamp is later than every entry that this device
    /// has seen for the key, whatever the clocks of the devices say.
    case action
    /// A rule, because of the entry that it ends: a message came, or a time
    /// is due. The stamp is one millisecond after that entry. So a user
    /// action that this device has not seen yet wins, and two devices that
    /// apply the rule write the same entry. An entry with no time (stamp 0)
    /// gets the stamp of an action, so its removal does not expire at once.
    case automatic
}

/// One device's view of the events of all devices.
struct StampedReplicas<Key: StampedKey>: Sendable {
    /// The merged state.
    private(set) var merged = StampedMap<Key>()
    private var own = StampedMap<Key>()
    private var others = StampedMap<Key>()
    /// This device's last write. The local store returns the old event until
    /// sync brings the new one, so the write stays here until the store has it.
    private var unsaved: StampedMap<Key>?

    /// Takes the events of the local store.
    mutating func read(own: StampedMap<Key>, others: StampedMap<Key>) {
        self.own = own
        self.others = others
        update()
    }

    /// This device's event after `changes`, or nil when they change nothing.
    func event(after changes: [(key: Key, value: Key.Value?)], kind: StampedChangeKind, now: Date) -> StampedMap<Key>? {
        let now = InboxRoomState.milliseconds(of: now)
        var event = ownWithUnsaved
        var hasChanged = false
        for (key, value) in changes where merged.entries[key]?.value != value {
            let seen = merged.entries[key]?.stamp ?? 0
            let isAfterSeen = kind == .automatic && seen > 0
            event.entries[key] = .init(value: value, stamp: isAfterSeen ? seen + 1 : max(now, seen + 1))
            hasChanged = true
        }
        guard hasChanged else { return nil }
        event.cleanUp(stored: own, others: others, now: now)
        return event
    }

    /// The server has `event`.
    mutating func didWrite(_ event: StampedMap<Key>) {
        unsaved = event
        update()
    }

    private var ownWithUnsaved: StampedMap<Key> {
        unsaved.map(own.merging) ?? own
    }

    private mutating func update() {
        if ownWithUnsaved == own { unsaved = nil }
        merged = others.merging(ownWithUnsaved)
    }
}
