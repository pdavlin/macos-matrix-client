import Foundation

/// What the app remembers of the messages that sync gave, for the next launch.
public struct SyncNotificationMemory: Codable, Equatable, Sendable {
    /// When the memory began: the first start of sync with no memory.
    public var start: Date
    /// The event ID of the last message of each room.
    public var last: [String: String]
    /// MATRIX-309: the account of the memory. Nil in a memory from before
    /// MATRIX-309, which the next account takes (`belongs(to:)`).
    public var userId: String?

    public init(start: Date, last: [String: String] = [:], userId: String? = nil) {
        self.start = start
        self.last = last
        self.userId = userId
    }

    /// MATRIX-309: whether this is the memory of `userId`. The memory of
    /// another account is not: its messages are not the messages of this
    /// account, so each unread chat of this account would show a
    /// notification. A memory with no user ID is from the build before, and
    /// only the one account that was signed in then wrote it.
    public func belongs(to userId: String) -> Bool {
        self.userId == nil || self.userId == userId
    }
}

/// The messages of a sync that can give a Mac notification, by chat and
/// answer (MATRIX-316, MATRIX-317).
///
/// An answer of the server has the last events of a chat, up to a limit. When
/// the server starts again from zero (a lost position, a new limit), it also
/// has the old ones. The SDK reports each one that the push rules notify, in
/// the order of the timeline, with no mark for the old ones. The filter
/// removes the messages up to the last one of the answer before.
///
/// It compares event IDs. Times do not work for this: a bridge gives two
/// messages the same second or an old time.
///
/// The app remembers no message of a chat at the first start (an update, a
/// sign-in, a lost memory) and when the chat is new. Only then the time
/// decides: a message from before the memory began is old. So the first start
/// gives no notification for each unread chat, also if it is interrupted and
/// runs again.
public struct SyncNotificationFilter<Item> {
    public struct Message {
        public let item: Item
        public let eventId: String
        /// The first message of the thread that the message is in.
        public let threadRoot: String?
        public let sentAt: Date

        public init(item: Item, eventId: String, threadRoot: String?, sentAt: Date) {
            self.item = item
            self.eventId = eventId
            self.threadRoot = threadRoot
            self.sentAt = sentAt
        }
    }

    /// The new messages of a chat in one answer, the oldest first.
    public struct Batch {
        public let roomId: String
        public let messages: [Message]
    }

    public var memory: SyncNotificationMemory
    private var waiting: [String: [Message]] = [:]
    /// The rooms of `waiting`, in the order of their first message.
    private var order: [String] = []

    public init(memory: SyncNotificationMemory) {
        self.memory = memory
    }

    public var hasWaitingMessages: Bool {
        !order.isEmpty
    }

    /// The message waits for the end of its answer.
    public mutating func add(_ message: Message, in roomId: String) {
        if waiting[roomId] == nil {
            order.append(roomId)
        }
        waiting[roomId, default: []].append(message)
    }

    /// An answer of the server ended, or the messages waited long enough.
    public mutating func endAnswer() -> [Batch] {
        let batches = order.compactMap { roomId -> Batch? in
            let messages = waiting[roomId] ?? []
            var new = messages
            if let last = memory.last[roomId] {
                if let index = messages.lastIndex(where: { $0.eventId == last }) {
                    new.removeFirst(index + 1)
                }
            } else {
                new.removeAll { $0.sentAt < memory.start }
            }
            memory.last[roomId] = messages.last?.eventId
            return new.isEmpty ? nil : Batch(roomId: roomId, messages: new)
        }
        waiting = [:]
        order = []
        return batches
    }
}

public extension SyncNotificationFilter.Batch {
    /// The messages with no read receipt of the account on them or after them,
    /// the oldest first. A receipt on an event that is not in the batch, for
    /// example a reaction, is not found.
    ///
    /// - Parameters:
    ///   - receipts: the events with a receipt for the room.
    ///   - threadReceipts: the events with a receipt for a thread.
    func withoutReceipt(receipts: Set<String>, threadReceipts: Set<String>) -> [SyncNotificationFilter.Message] {
        messages.enumerated().filter { index, message in
            !messages[index...].contains {
                receipts.contains($0.eventId)
                    || (message.threadRoot != nil && $0.threadRoot == message.threadRoot && threadReceipts.contains($0.eventId))
            }
        }.map(\.element)
    }
}
