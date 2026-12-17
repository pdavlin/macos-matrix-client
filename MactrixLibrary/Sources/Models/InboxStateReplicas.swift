import Foundation

// MATRIX-306: the inbox states of all devices (`StampedMap`).

/// The two parts of a room's inbox state that change apart from each other.
/// With one stamp for both, an archive on the phone could remove a reminder
/// that the Mac set a moment before.
public enum InboxRegister: String, CaseIterable, Sendable {
    /// Archive and snooze.
    case placement
    case reminder
}

/// One part of one room's inbox state.
public struct InboxRegisterKey: StampedKey {
    /// The times are milliseconds since the Unix epoch, the wire format.
    public enum Value: Equatable, Sendable {
        case archived(at: Int64)
        case snoozed(until: Int64, at: Int64?)
        case reminder(at: Int64, setAt: Int64?)
    }

    public var roomId: String
    public var register: InboxRegister

    public init(roomId: String, register: InboxRegister) {
        self.roomId = roomId
        self.register = register
    }

    public static func ownStamp(of value: Value) -> Int64 {
        switch value {
        case let .archived(at): at
        case let .snoozed(_, at): at ?? 0
        case let .reminder(_, setAt): setAt ?? 0
        }
    }

    /// With the same stamp, the state that shows the chat wins: the Inbox,
    /// then the snooze, which ends, then the archive. A reminder wins over
    /// its removal, so it is not lost.
    public func tieRank(of value: Value?) -> [Int64] {
        switch value {
        case nil: register == .placement ? [0] : [4]
        case let .snoozed(until, at): [1, until, at ?? -1]
        case let .archived(at): [2, at]
        case let .reminder(at, setAt): [3, at, setAt ?? -1]
        }
    }
}

extension InboxRoomState {
    func value(of register: InboxRegister) -> InboxRegisterKey.Value? {
        let milliseconds = Self.milliseconds(of:)
        switch register {
        case .placement:
            if let snoozedUntil {
                return .snoozed(until: milliseconds(snoozedUntil), at: snoozedAt.map(milliseconds))
            }
            return archivedAt.map { .archived(at: milliseconds($0)) }
        case .reminder:
            return remindAt.map { .reminder(at: milliseconds($0), setAt: remindSetAt.map(milliseconds)) }
        }
    }

    mutating func set(_ value: InboxRegisterKey.Value?, of register: InboxRegister) {
        switch register {
        case .placement: (archivedAt, snoozedUntil, snoozedAt) = (nil, nil, nil)
        case .reminder: (remindAt, remindSetAt) = (nil, nil)
        }
        switch value {
        case nil: break
        case let .archived(at):
            archivedAt = Self.date(milliseconds: at)
        case let .snoozed(until, at):
            snoozedUntil = Self.date(milliseconds: until)
            snoozedAt = at.map(Self.date(milliseconds:))
        case let .reminder(at, setAt):
            remindAt = Self.date(milliseconds: at)
            remindSetAt = setAt.map(Self.date(milliseconds:))
        }
    }
}

extension InboxStateDocument {
    /// The document's states with their stamps. An entry is never older than
    /// its own archive, snooze, or reminder time: a build from before the
    /// stamps changes `rooms` and leaves an old stamp. A stamp with no state
    /// is a removal, also when such a build removed the state.
    var registers: StampedMap<InboxRegisterKey> {
        var map = StampedMap<InboxRegisterKey>()
        for roomId in Set(rooms.keys).union(stamps.keys) {
            let state = state(of: roomId)
            for register in InboxRegister.allCases {
                let value = state.value(of: register)
                let stamp = stamps[roomId]?[register]
                guard value != nil || stamp != nil else { continue }
                map.entries[InboxRegisterKey(roomId: roomId, register: register)] = .init(value: value, stamp: stamp ?? 0)
            }
        }
        return map
    }

    /// The merged states of all devices.
    init(registers: StampedMap<InboxRegisterKey>) {
        self.init()
        apply(registers)
    }

    /// Changes the states and stamps to `registers`. What is the same stays
    /// as it was read, with the fields that this build does not know.
    mutating func apply(_ registers: StampedMap<InboxRegisterKey>) {
        let current = self.registers.entries
        for key in Set(current.keys).union(registers.entries.keys) {
            let entry = registers.entries[key]
            guard entry != current[key] else { continue }
            var state = state(of: key.roomId)
            state.set(entry?.value, of: key.register)
            set(state, for: key.roomId)
            stamps[key.roomId, default: [:]][key.register] = entry?.stamp
            if stamps[key.roomId]?.isEmpty == true {
                stamps[key.roomId] = nil
            }
        }
    }

    /// What is different in `other`.
    func changes(to other: InboxStateDocument) -> [(key: InboxRegisterKey, value: InboxRegisterKey.Value?)] {
        Set(rooms.keys).union(other.rooms.keys).flatMap { roomId in
            InboxRegister.allCases.compactMap { register in
                let value = other.state(of: roomId).value(of: register)
                guard value != state(of: roomId).value(of: register) else { return nil }
                return (InboxRegisterKey(roomId: roomId, register: register), value)
            }
        }
    }

    /// The account data event that a kind of device writes. The names are
    /// permanent: the server cannot delete account data.
    public static func eventType(of device: DeviceKind) -> String {
        device == .mac ? eventType : "\(eventType).\(device.rawValue)"
    }
}

/// The inbox states of all devices, as one device sees them.
public struct InboxStateReplicas: Sendable {
    /// The merged inbox states.
    public private(set) var document = InboxStateDocument()
    /// False when one of the events is unreadable or has a newer version.
    /// This build then does not know which state is the newest, so it writes
    /// nothing.
    public private(set) var isWritable = true

    private let device: DeviceKind
    private var own = InboxStateDocument()
    private var replicas = StampedReplicas<InboxRegisterKey>()

    public init(device: DeviceKind) {
        self.device = device
    }

    /// Takes the events of the local store.
    public mutating func read(_ events: [DeviceKind: InboxStateReadResult]) {
        own = events[device]?.document ?? InboxStateDocument()
        var others = StampedMap<InboxRegisterKey>()
        for (kind, event) in events where kind != device {
            others.merge(event.document.registers)
        }
        replicas.read(own: own.registers, others: others)
        isWritable = events.values.allSatisfy { $0.writableBase != nil }
        update()
    }

    /// This device's event after `change` to the merged states, or nil when
    /// it changes nothing.
    public func event(
        kind: StampedChangeKind,
        now: Date,
        after change: (inout InboxStateDocument) -> Void
    ) -> InboxStateDocument? {
        var changed = document
        change(&changed)
        guard let registers = replicas.event(after: document.changes(to: changed), kind: kind, now: now) else { return nil }
        var event = own
        event.apply(registers)
        return event
    }

    /// The server has `event`.
    public mutating func didWrite(_ event: InboxStateDocument) {
        replicas.didWrite(event.registers)
        update()
    }

    private mutating func update() {
        document = InboxStateDocument(registers: replicas.merged)
    }
}
