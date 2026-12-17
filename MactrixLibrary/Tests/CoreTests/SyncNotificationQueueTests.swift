@testable import Core
import Foundation
import MatrixRustSDK
import Models
import Synchronization
import Testing

/// MATRIX-316, MATRIX-317: how long a message waits, with a clock that
/// the test moves. `SyncNotificationFilterTests` has the rule.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SyncNotificationQueueTests {
    /// What the app and the SDK of the test do.
    private final class World {
        var shown: [String] = []
        var replies: [String] = []
        var memory: SyncNotificationMemory?
        var saved: [String: String] {
            memory?.last ?? [:]
        }

        /// The unread count of each chat.
        var counts: [String: UInt64] = [:]
        var countReads = 0
        /// By thread root, or "" for the room.
        var receipts: [String: Set<String>] = [:]
        var notFollowed: Set<String> = []
    }

    private static let start = Date(timeIntervalSince1970: 1000)
    private let clock = ManualClock()
    private let queue: SyncNotificationQueue
    private let world = World()

    init() {
        queue = SyncNotificationQueue(memory: nil, save: { [world] in world.memory = $0 }, clock: clock)
        queue.start(at: Self.start)
        Task { [queue, world] in
            await queue.run(.init(
                replyArrived: { world.replies.append($0.notification.rawEvent) },
                show: {
                    guard !world.notFollowed.contains($0.notification.rawEvent) else { return false }
                    world.shown.append($0.notification.rawEvent)
                    return true
                },
                unreadCount: {
                    world.countReads += 1
                    return world.counts[$0, default: 0]
                },
                receipts: { world.receipts[$1 ?? "", default: []] }
            ))
        }
    }

    private func report(_ ids: String..., thread: String? = nil, in roomId: String = "!a", at seconds: UInt64 = 2000) {
        for id in ids {
            let event = FakeEvent(id, thread: thread, at: seconds)
            queue.onNotification(notification: .fake(.timeline(event: event), id: id), roomId: roomId)
        }
    }

    /// Waits until `condition` is true.
    private func wait(for condition: () -> Bool) async {
        while !condition(), !Task.isCancelled {
            await Task.yield()
        }
        #expect(condition())
    }

    /// Lets the first pause of `batches` go by: the SDK has counted then.
    private func count(_ batches: Int = 1) async {
        await clock.waitForSleep(of: SyncNotificationQueue.pauses[0], count: batches)
        clock.advance(by: SyncNotificationQueue.pauses[0])
    }

    /// Nothing can show any more: no task waits.
    private func expectNothingMore(shown: [String]) async {
        for pause in SyncNotificationQueue.pauses + [.zero] {
            for _ in 0 ..< 50 {
                await Task.yield()
            }
            clock.advance(by: pause)
        }
        #expect(world.shown == shown)
    }

    // MARK: The end of the answer

    /// Each state of the room list ends the wait, also an error and the end
    /// of sync.
    @Test(arguments: [RoomListServiceState.settingUp, .recovering, .running, .error, .terminated])
    func theNewestMessageOfAnAnswerShows(end: RoomListServiceState) async {
        world.counts = ["!a": 2]
        report("1", "2")
        await clock.waitForSleep(of: SyncNotificationQueue.longestWait)
        #expect(world.countReads == 0)
        queue.onUpdate(state: end)
        await wait { world.saved == ["!a": "2"] }
        await count()
        await wait { world.shown == ["2"] }
        report("3")
        queue.onUpdate(state: end)
        await count()
        await wait { world.shown == ["2", "3"] }
        await expectNothingMore(shown: ["2", "3"])
    }

    @Test
    func anAnswerWithNoEndEndsAfterTheLongestWait() async {
        world.counts = ["!a": 1]
        for id in ["1", "2"] {
            report(id)
            await clock.waitForSleep(of: SyncNotificationQueue.longestWait)
            clock.advance(by: SyncNotificationQueue.longestWait - .milliseconds(1))
            for _ in 0 ..< 50 {
                await Task.yield()
            }
            #expect(world.saved["!a"] != id)
            clock.advance(by: .milliseconds(1))
            await wait { world.saved["!a"] == id }
            await count()
            await wait { world.shown.last == id }
        }
    }

    @Test
    func anInviteDoesNotWait() async {
        report("1")
        queue.onNotification(notification: .fake(.invite(sender: "@a:b"), id: "invite"), roomId: "!a")
        await wait { world.shown == ["invite"] }
    }

    /// One message waits for the end of the answer, and one for the count.
    @Test
    func nothingShowsAfterTheSession() async {
        report("1", in: "!b")
        queue.onUpdate(state: .running)
        await wait { world.saved == ["!b": "1"] }
        await clock.waitForSleep(of: SyncNotificationQueue.pauses[0])
        report("2")
        await Task.yield()
        queue.close()
        #expect(world.memory == nil)
        world.counts = ["!a": 9, "!b": 9]
        report("3")
        queue.onNotification(notification: .fake(.invite(sender: "@a:b"), id: "invite"), roomId: "!a")
        queue.onUpdate(state: .terminated)
        clock.advance(by: SyncNotificationQueue.longestWait * 10)
        await expectNothingMore(shown: [])
        #expect(world.memory == nil)
    }

    // MARK: The first start

    /// Unread messages from before the start, and a mention in a thread: no
    /// notification, and the thread is not followed. A live message shows.
    @Test
    func theFirstStartIsSilentForOldMessages() async {
        world.counts = ["!a": 2]
        #expect(world.memory == .init(start: Self.start))
        report("1", "2", at: 999)
        report("mention", thread: "$root", at: 999)
        queue.onUpdate(state: .running)
        await wait { world.saved == ["!a": "mention"] }
        await expectNothingMore(shown: [])
        #expect(world.replies == [])
        world.counts = ["!a": 3]
        report("live")
        queue.onUpdate(state: .running)
        await count()
        await wait { world.shown == ["live"] }
    }

    @Test
    func theMemoryKeepsItsStart() {
        var saved: SyncNotificationMemory?
        let memory = SyncNotificationMemory(start: Self.start, last: ["!a": "1"])
        func start(_ memory: SyncNotificationMemory?, at now: Date) {
            SyncNotificationQueue(memory: memory) { saved = $0 }.start(at: now)
        }
        start(memory, at: Self.start + 10)
        #expect(saved == memory)
        start(nil, at: Self.start + 10)
        #expect(saved == .init(start: Self.start + 10))
        // The clock of the device was wrong.
        start(memory, at: Self.start - 10)
        #expect(saved == .init(start: Self.start - 10, last: memory.last))
    }

    // MARK: The unread count

    /// The other chats do not wait for a slow one.
    @Test
    func aMessageWaitsForTheCount() async {
        world.counts = ["!b": 1]
        report("slow")
        report("other", in: "!b")
        queue.onUpdate(state: .running)
        await count(2)
        await wait { world.shown == ["other"] }
        world.counts["!a"] = 1
        await clock.waitForSleep(of: SyncNotificationQueue.pauses[1])
        clock.advance(by: SyncNotificationQueue.pauses[1])
        await wait { world.shown == ["other", "slow"] }
    }

    /// The user read it on another device, with the receipt on a reaction, or
    /// answered it there.
    @Test
    func aMessageThatIsNotInTheCountIsRead() async {
        report("1", "2")
        queue.onUpdate(state: .running)
        await clock.waitForSleep(of: SyncNotificationQueue.pauses[0])
        for (number, pause) in SyncNotificationQueue.pauses.enumerated() {
            await clock.waitForSleep(of: pause)
            #expect(world.countReads == number)
            clock.advance(by: pause)
        }
        await wait { world.countReads == SyncNotificationQueue.pauses.count }
        await expectNothingMore(shown: [])
    }

    /// A later message raises the count while the read one waits.
    @Test
    func aReadMessageDoesNotTakeThePlaceOfALaterOne() async {
        report("read")
        queue.onUpdate(state: .running)
        await count()
        await clock.waitForSleep(of: SyncNotificationQueue.pauses[1])
        world.counts = ["!a": 1]
        report("later")
        queue.onUpdate(state: .running)
        // The first pause of the new one, and the second of the read one.
        await count(2)
        await wait { world.shown == ["later"] }
        await expectNothingMore(shown: ["later"])
    }

    /// Two answers come faster than the SDK counts.
    @Test
    func eachLiveMessageShows() async {
        for number in 1 ... 5 {
            report("\(number)")
            queue.onUpdate(state: .running)
        }
        await wait { world.saved == ["!a": "5"] }
        world.counts = ["!a": 3]
        await count(5)
        await wait { Set(world.shown) == ["3", "4", "5"] }
        await clock.waitForSleep(of: SyncNotificationQueue.pauses[1], count: 2)
        world.counts = ["!a": 5]
        clock.advance(by: SyncNotificationQueue.pauses[1])
        await wait { Set(world.shown) == ["1", "2", "3", "4", "5"] }
    }

    /// The count can be old: the receipt decides at once.
    @Test
    func aMessageWithAReceiptIsRead() async {
        world.counts = ["!a": 5]
        world.receipts = ["": ["2"]]
        report("1", "2")
        queue.onUpdate(state: .running)
        await wait { world.saved == ["!a": "2"] }
        await expectNothingMore(shown: [])
        #expect(world.countReads == 0)
    }
}

// MARK: Threads and receipts

extension SyncNotificationQueueTests {
    /// The SDK does not count a reply in a thread.
    @Test
    func aReplyShowsWithNoCount() async {
        report("1")
        report("reply", thread: "$root")
        queue.onUpdate(state: .running)
        await wait { world.shown == ["reply"] }
        #expect(world.replies == ["reply"])
        #expect(world.countReads == 0)
    }

    @Test
    func aReplyThatIsReadInItsThreadShowsNothing() async {
        world.receipts = ["$root": ["read"]]
        report("read", thread: "$root")
        queue.onUpdate(state: .running)
        await wait { world.saved == ["!a": "read"] }
        await expectNothingMore(shown: [])
        #expect(world.replies == [])
    }

    /// A mention in a thread, and then a message: the thread is followed.
    @Test
    func aReplyBeforeTheNewestMessageReachesTheFollowRule() async {
        world.counts = ["!a": 1]
        report("old", thread: "$root")
        queue.onUpdate(state: .running)
        await wait { world.replies == ["old"] }
        report("old", "mention", thread: "$root")
        report("newest")
        queue.onUpdate(state: .running)
        await count()
        await wait { world.shown == ["old", "newest"] }
        #expect(world.replies == ["old", "mention"])
    }

    /// The newest message is in a thread that is not followed.
    @Test
    func anOlderMessageShowsWhenTheNewestOneCannot() async {
        world.counts = ["!a": 1]
        world.notFollowed = ["reply"]
        report("read", "unread")
        report("reply", thread: "$root")
        queue.onUpdate(state: .running)
        await count()
        await wait { world.shown == ["unread"] }
        world.notFollowed = ["reply", "unread"]
        report("unread")
        report("reply", thread: "$root")
        await expectNothingMore(shown: ["unread"])
    }

    // MARK: The SDK

    @Test
    func theReceiptsOfARoomAndOfAThread() async {
        let client = ReceiptClient(noHandle: .init())
        client.receipts = [
            .init(.read, .unthreaded, "$1"), .init(.readPrivate, .main, "$2"), .init(.read, .thread(threadRootEventId: "$root"), "$3"),
            .init(.read, .thread(threadRootEventId: "$other"), "$4")
        ]
        #expect(await client.ownReceipts(in: "!a", threadRoot: nil) == ["$1", "$2"])
        #expect(await client.ownReceipts(in: "!a", threadRoot: "$root") == ["$3"])
    }
}

private final class FakeEvent: TimelineEvent, @unchecked Sendable {
    nonisolated(unsafe) var id = ""
    nonisolated(unsafe) var thread: String?

    nonisolated(unsafe) var seconds: UInt64 = 0

    convenience init(_ id: String, thread: String? = nil, at seconds: UInt64) {
        self.init(noHandle: .init())
        self.id = id
        self.seconds = seconds
        self.thread = thread
    }

    override func eventId() -> String {
        id
    }

    override func threadRootEventId() -> String? {
        thread
    }

    override func timestamp() -> Timestamp {
        seconds * 1000
    }
}

/// A client with the receipts of its account, the same in each room.
private final class ReceiptClient: Client, @unchecked Sendable {
    private final class ReceiptRoom: MatrixRustSDK.Room, @unchecked Sendable {
        nonisolated(unsafe) var client: ReceiptClient!

        override func loadUserReceipt(receiptType: ReceiptType, thread: ReceiptThread, userId _: String) async throws -> UserReceipt? {
            return client.receipts.first { $0.type == receiptType && $0.thread == thread }
                .map { UserReceipt(eventId: $0.eventId, receipt: Receipt(timestamp: nil)) }
        }
    }

    struct OwnReceipt {
        var type: ReceiptType
        var thread: ReceiptThread
        var eventId: String

        init(_ type: ReceiptType, _ thread: ReceiptThread, _ eventId: String) {
            self.type = type
            self.thread = thread
            self.eventId = eventId
        }
    }

    nonisolated(unsafe) var receipts: [OwnReceipt] = []

    override func userId() throws -> String {
        "@me:example.org"
    }

    override func getRoom(roomId _: String) throws -> MatrixRustSDK.Room? {
        let room = ReceiptRoom(noHandle: .init())
        room.client = self
        return room
    }
}

private extension NotificationItem {
    /// - Parameter id: the raw event, which the tests read.
    static func fake(_ event: NotificationEvent, id: String) -> NotificationItem {
        NotificationItem(
            event: event,
            rawEvent: id,
            senderInfo: NotificationSenderInfo(displayName: nil, avatarUrl: nil, isNameAmbiguous: false),
            roomInfo: NotificationRoomInfo(
                displayName: "", avatarUrl: nil, canonicalAlias: nil, topic: nil, joinRule: nil, joinedMembersCount: 2,
                activeServiceMembersCount: 0, serviceMembers: [], isEncrypted: false, isDirect: false, isSpace: false, isDm: false
            ),
            isNoisy: nil, hasMention: nil, threadId: nil, actions: nil
        )
    }
}

/// A clock that stands still until the test moves it.
private final class ManualClock: Clock, Sendable {
    struct Instant: InstantProtocol {
        var offset: Duration = .zero

        func advanced(by duration: Duration) -> Instant {
            Instant(offset: offset + duration)
        }

        func duration(to other: Instant) -> Duration {
            other.offset - offset
        }

        static func < (lhs: Instant, rhs: Instant) -> Bool {
            lhs.offset < rhs.offset
        }
    }

    private struct State {
        var now = Instant()
        var sleepers: [UUID: (deadline: Instant, continuation: CheckedContinuation<Void, any Error>)] = [:]
    }

    private let state = Mutex(State())

    var now: Instant {
        state.withLock(\.now)
    }

    var minimumResolution: Duration {
        .zero
    }

    func sleep(until deadline: Instant, tolerance _: Duration?) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let resumes = state.withLock { state in
                    guard deadline > state.now, !Task.isCancelled else { return true }
                    state.sleepers[id] = (deadline, continuation)
                    return false
                }
                if resumes { continuation.resume() }
            }
        } onCancel: {
            state.withLock { $0.sleepers.removeValue(forKey: id) }?.continuation.resume(throwing: CancellationError())
        }
    }

    func advance(by duration: Duration) {
        let due = state.withLock { state in
            state.now = state.now.advanced(by: duration)
            let due = state.sleepers.filter { $0.value.deadline <= state.now }
            due.keys.forEach { state.sleepers[$0] = nil }
            return due.values.map(\.continuation)
        }
        due.forEach { $0.resume() }
    }

    /// Waits until `count` tasks sleep for exactly `duration` from now.
    func waitForSleep(of duration: Duration, count: Int = 1) async {
        while !Task.isCancelled, state.withLock({ state in
            state.sleepers.values.count { $0.deadline == state.now.advanced(by: duration) }
        }) < count {
            await Task.yield()
        }
    }
}
