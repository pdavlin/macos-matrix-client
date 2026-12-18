import Foundation
import MatrixRustSDK
import Models
import OSLog

/// The notifications that the SDK finds in the answers of a sync: at most one
/// for each chat and answer, for the newest message that the account did not
/// read (MATRIX-316, MATRIX-317).
///
/// The SDK reports each message of an answer before it changes the state of
/// the room list, and it does both from its own threads. They go through one
/// stream, so a message that the app reads late still has its place before or
/// after the end of its answer. If no state comes, it waits `longestWait`.
///
/// `SyncNotificationFilter` removes the messages that an earlier answer had,
/// and at the first start the ones from before it.
/// The SDK's unread count tells if a message is read: the newest messages of a
/// chat, as many as the count, are unread. A thread reply is not in the count,
/// so its receipts decide.
@MainActor
final class SyncNotificationQueue: SyncNotificationListener, RoomListServiceStateListener {
    typealias Item = (notification: MatrixRustSDK.NotificationItem, roomId: String)
    typealias Batch = SyncNotificationFilter<Item>.Batch

    private enum Step {
        case item(Item)
        case endAnswer
    }

    /// What the app does with the messages, and what the SDK knows.
    struct Actions {
        /// A new message in a thread arrived, also one that does not show.
        var replyArrived: @MainActor (Item) -> Void
        /// Shows a message. False: not this one, because its thread is not
        /// followed. Then the one before it can show.
        var show: @MainActor (Item) async -> Bool
        /// `RoomInfo.numUnreadNotifications`. Nil: the SDK cannot tell.
        var unreadCount: @MainActor (_ roomId: String) async -> UInt64?
        /// The events with a read receipt of the account, for the room or for
        /// a thread.
        var receipts: @MainActor (_ roomId: String, _ threadRoot: String?) async -> Set<String>
    }

    nonisolated static let longestWait: Duration = .seconds(3)
    /// The SDK counts after it reports, in some milliseconds, or in some
    /// seconds when an answer has thousands of events. So the app asks again
    /// while the count has no place for a message. After the last time the
    /// message is read.
    nonisolated static let pauses: [Duration] = [100, 100, 200, 400, 800, 1600, 3200].map { .milliseconds($0) }

    private let clock: any Clock<Duration>
    private let save: (SyncNotificationMemory?) -> Void
    private nonisolated let steps: AsyncStream<Step>
    private nonisolated let continuation: AsyncStream<Step>.Continuation
    private var filter: SyncNotificationFilter<Item>
    private var hasMemory: Bool
    /// The messages of each chat that came, without the replies in threads.
    /// So a message that waits knows how many came after it.
    private var arrived: [String: UInt64] = [:]
    private var isClosed = false
    private var timer: Task<Void, Never>?
    private var checks: [UUID: Task<Void, Never>] = [:]

    /// - Parameters:
    ///   - memory: the one of the launch before. Nil also when the app cannot
    ///     read it.
    ///   - save: keeps it for the next launch. Nil: the session ended.
    init(
        memory: SyncNotificationMemory?,
        save: @escaping (SyncNotificationMemory?) -> Void,
        clock: any Clock<Duration> = ContinuousClock()
    ) {
        filter = SyncNotificationFilter(memory: memory ?? .init(start: .now))
        hasMemory = memory != nil
        self.save = save
        self.clock = clock
        (steps, continuation) = AsyncStream.makeStream()
    }

    /// Call before the first sync of the session. With no memory, the memory
    /// begins now. It is saved at once: if this start is interrupted, the
    /// next one still knows which messages are old.
    ///
    /// - Parameter userId: the account of the session. MATRIX-309: the
    ///   memory of another account is not used, and a new one begins now.
    ///   Nil: the SDK did not tell, and the memory stays.
    func start(userId: String? = nil, at now: Date = .now) {
        if hasMemory, let userId, !filter.memory.belongs(to: userId) {
            Logger.notification.info("the notification memory is of another account: a new memory begins")
            filter.memory = SyncNotificationMemory(start: now)
            hasMemory = false
        }
        // After now: the device had a wrong clock.
        if !hasMemory || filter.memory.start > now {
            filter.memory.start = now
        }
        if let userId {
            filter.memory.userId = userId
        }
        hasMemory = true
        save(filter.memory)
    }

    nonisolated func onNotification(notification: MatrixRustSDK.NotificationItem, roomId: String) {
        continuation.yield(.item((notification, roomId)))
    }

    /// The room list has a new state: an answer ended, or the sync did.
    nonisolated func onUpdate(state _: RoomListServiceState) {
        continuation.yield(.endAnswer)
    }

    /// The session ended: nothing shows after this call.
    func close() {
        isClosed = true
        timer?.cancel()
        checks.values.forEach { $0.cancel() }
        save(nil)
        continuation.finish()
    }

    /// Ends `run(_:)`.
    nonisolated func finish() {
        continuation.finish()
    }

    /// Reads the notifications until `close()` or `finish()`.
    func run(_ actions: Actions) async {
        for await step in steps {
            guard !isClosed else { return }
            switch step {
            case let .item(item):
                // An invite has no event. It waits for nothing.
                guard case let .timeline(event: event) = item.notification.event else {
                    _ = await actions.show(item)
                    continue
                }
                let root = event.threadRootEventId() ?? item.notification.threadId
                let sentAt = Date(timeIntervalSince1970: TimeInterval(event.timestamp()) / 1000)
                filter.add(.init(item: item, eventId: event.eventId(), threadRoot: root, sentAt: sentAt), in: item.roomId)
                startTimer()
            case .endAnswer:
                timer?.cancel()
                timer = nil
                endAnswer(actions)
            }
        }
    }

    private func startTimer() {
        guard timer == nil else { return }
        timer = Task { [continuation, clock] in
            try? await clock.sleep(for: Self.longestWait)
            guard !Task.isCancelled else { return }
            Logger.notification.info("sync: no end of the answer, checks its messages now")
            continuation.yield(.endAnswer)
        }
    }

    /// Each chat has its own task: one that waits for the SDK does not hold
    /// the others.
    private func endAnswer(_ actions: Actions) {
        guard filter.hasWaitingMessages else { return }
        for batch in filter.endAnswer() {
            let before = arrived[batch.roomId, default: 0]
            arrived[batch.roomId] = before + UInt64(batch.messages.count { $0.threadRoot == nil })
            let id = UUID()
            checks[id] = Task {
                await check(batch, after: before, actions)
                checks[id] = nil
            }
        }
        save(filter.memory)
    }

    /// - Parameter before: the messages of the chat that came before `batch`.
    private func check(_ batch: Batch, after before: UInt64, _ actions: Actions) async {
        var threadReceipts: Set<String> = []
        for root in Set(batch.messages.compactMap(\.threadRoot)) {
            await threadReceipts.formUnion(actions.receipts(batch.roomId, root))
        }
        let messages = await batch.withoutReceipt(receipts: actions.receipts(batch.roomId, nil), threadReceipts: threadReceipts)
        guard !Task.isCancelled else { return }
        for message in messages where message.threadRoot != nil {
            actions.replyArrived(message.item)
        }

        var numbers: [String: UInt64] = [:]
        for message in batch.messages where message.threadRoot == nil {
            numbers[message.eventId] = before + UInt64(numbers.count) + 1
        }
        var pauses = Self.pauses[...]
        // Not known yet: the SDK can have the count from before this answer.
        var count: UInt64 = 0
        for message in messages.reversed() {
            if let number = numbers[message.eventId] {
                func isCounted() -> Bool {
                    count > arrived[batch.roomId, default: 0] - number
                }
                while !isCounted(), let pause = pauses.popFirst() {
                    try? await clock.sleep(for: pause)
                    count = await actions.unreadCount(batch.roomId) ?? .max
                    guard !Task.isCancelled else { return }
                }
                guard isCounted() else { continue }
            }
            let isShown = await actions.show(message.item)
            if isShown || Task.isCancelled { return }
        }
    }
}

extension ClientProtocol {
    /// The events with a read receipt of the account, for the room or for a
    /// thread. The store has the receipts of an answer before the SDK reports
    /// its notifications.
    func ownReceipts(in roomId: String, threadRoot: String?) async -> Set<String> {
        guard let userId = try? userId(), let room = try? getRoom(roomId: roomId) else { return [] }
        let threads = threadRoot.map { [ReceiptThread.thread(threadRootEventId: $0)] } ?? [.unthreaded, .main]
        var events: Set<String> = []
        for type in [ReceiptType.read, .readPrivate] {
            for thread in threads {
                if let receipt = try? await room.loadUserReceipt(receiptType: type, thread: thread, userId: userId) {
                    events.insert(receipt.eventId)
                }
            }
        }
        return events
    }
}
