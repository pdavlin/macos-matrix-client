@testable import Core
@testable import MactrixiOS
import MatrixRustSDK
import Models
import UserNotifications
import Utils
import XCTest

/// Records the notification actions that reach the SDK layer.
@MainActor
private final class RecordingPerformer: NotificationActionPerformer {
    enum Call: Equatable {
        case send(text: String, roomId: String, threadRoot: String?)
        case markAsRead([String])
        case markEvent(String, roomId: String)
        case removeDelivered([String])
        case remind([String])
    }

    private(set) var calls: [Call] = []

    func sendReply(_ text: String, toRoom roomId: String, threadRoot: String?) async {
        calls.append(.send(text: text, roomId: roomId, threadRoot: threadRoot))
    }

    func markAsRead(roomIds: [String]) async {
        calls.append(.markAsRead(roomIds))
    }

    func markNotifiedEventAsRead(_ eventId: String, inRoom roomId: String) async {
        calls.append(.markEvent(eventId, roomId: roomId))
    }

    func remind(roomIds: [String], at _: Date) async {
        calls.append(.remind(roomIds))
    }

    func removeDeliveredNotifications(roomIds: [String]) async {
        calls.append(.removeDelivered(roomIds))
    }
}

/// The timeline of `MatrixClient.markNotifiedEventAsRead`: it finds the
/// events that it loaded from the store.
private final class FakeReceiptTimeline: MatrixRustSDK.Timeline, @unchecked Sendable {
    private struct NotInTheStore: Error {}

    nonisolated(unsafe) var storedEvents: Set<String> = []

    convenience init(storedEvents: Set<String>) {
        self.init(noHandle: .init())
        self.storedEvents = storedEvents
    }

    override func getEventTimelineItemByEventId(eventId: String) async throws -> MatrixRustSDK.EventTimelineItem {
        guard storedEvents.contains(eventId) else { throw NotInTheStore() }
        return MatrixRustSDK.EventTimelineItem(
            isRemote: true,
            eventOrTransactionId: .eventId(eventId: eventId),
            sender: "@alice:example.org",
            senderProfile: .unavailable,
            forwarder: nil,
            forwarderProfile: nil,
            isOwn: false,
            isEditable: false,
            content: .callInvite,
            reactions: [],
            eventTypeRaw: nil,
            timestamp: 1_700_000_000_000,
            localSendState: nil,
            editSendState: nil,
            redactionSendState: nil,
            redactionReason: nil,
            localCreatedAt: nil,
            readReceipts: [:],
            origin: nil,
            canBeRepliedTo: true,
            lazyProvider: LazyTimelineItemProvider(noHandle: .init())
        )
    }
}

/// MATRIX-255: Reply and Mark as Read on an iOS notification, also when
/// the action launches the app in the background.
@MainActor
final class NotificationActionLaunchTests: XCTestCase {
    private let rooms = ["!a:example.org", "!b:example.org"]

    // MARK: Categories

    func testTheCategoriesHaveReplyAndMarkAsRead() throws {
        let categories = Dictionary(uniqueKeysWithValues: MatrixNotifications.categories.map { ($0.identifier, $0) })
        let message = [NotificationAction.replyIdentifier, NotificationAction.markAsReadIdentifier]

        XCTAssertEqual(categories[NotificationAction.messageCategoryIdentifier]?.actions.map(\.identifier), message)
        XCTAssertEqual(
            categories[NotificationAction.threadMessageCategoryIdentifier]?.actions.map(\.identifier),
            message + [NotificationAction.unfollowThreadIdentifier]
        )
        XCTAssertEqual(categories.count, 2)
        for category in categories.values {
            let reply = try XCTUnwrap(category.actions.first as? UNTextInputNotificationAction)
            XCTAssertEqual(reply.title, "Reply")
            XCTAssertEqual(reply.textInputButtonTitle, "Send")
            XCTAssertEqual(reply.textInputPlaceholder, "Message")
            XCTAssertEqual(category.actions[1].title, "Mark as Read")
            XCTAssertFalse(category.actions.contains { $0.options.contains(.foreground) }, "no action opens the app")
            XCTAssertTrue(reply.options.contains(.authenticationRequired), "a locked iPhone asks before a reply")
            XCTAssertFalse(category.actions.dropFirst().contains { $0.options.contains(.authenticationRequired) })
        }
    }

    /// A push that the extension resolved, and one that it did not.
    func testEachMessagePushGetsItsCategory() {
        let content = UNMutableNotificationContent()
        PushNotificationContent.applyFallback(PushNotificationPayload(roomID: "!a:example.org", eventID: "$e"), to: content)
        XCTAssertEqual(content.categoryIdentifier, NotificationAction.messageCategoryIdentifier)
        XCTAssertEqual(NotificationTarget(userInfo: content.userInfo), NotificationTarget(roomId: "!a:example.org", eventId: "$e"))

        let target = NotificationTarget(roomId: "!a:example.org", eventId: "$e", threadRoot: "$r")
        PushNotificationContent.apply(target, category: NotificationAction.categoryIdentifier(threadRoot: "$r"), to: content)
        XCTAssertEqual(content.categoryIdentifier, NotificationAction.threadMessageCategoryIdentifier)
        XCTAssertEqual(NotificationTarget(userInfo: content.userInfo), target)
    }

    /// The extension writes the fallback first. A resolved invite has no
    /// category: it must not keep the fallback's Reply and Mark as Read.
    func testAResolvedInviteHasNoActions() {
        let content = UNMutableNotificationContent()
        PushNotificationContent.applyFallback(PushNotificationPayload(roomID: "!a:example.org", eventID: "$invite"), to: content)

        PushNotificationContent.apply(NotificationTarget(roomId: "!a:example.org", eventId: "$invite"), category: nil, to: content)

        XCTAssertEqual(content.categoryIdentifier, "")
    }

    // MARK: Routing

    func testAReplyGoesToTheRoomAndItsThread() async {
        let notifications = MatrixNotifications()
        let performer = RecordingPerformer()
        notifications.actionPerformer = performer

        await notifications.perform(.reply("in the thread"), on: NotificationTarget(roomId: rooms[0], eventId: "$e", threadRoot: "$r"))
        await notifications.perform(.reply("in the room"), on: NotificationTarget(roomId: rooms[1], eventId: "$f"))

        XCTAssertEqual(performer.calls, [
            .send(text: "in the thread", roomId: rooms[0], threadRoot: "$r"),
            .send(text: "in the room", roomId: rooms[1], threadRoot: nil),
        ])
    }

    /// The delivered notifications of the chat go, then the receipt: each
    /// room of a merged chat.
    func testMarkAsReadRemovesTheChatsNotificationsAndReadsIt() async {
        let notifications = MatrixNotifications()
        let performer = RecordingPerformer()
        notifications.actionPerformer = performer
        let merges = MergedChatDocument(merges: [MergedChat(id: "merge", name: "Merged", rooms: rooms)])
        notifications.mergedChats = { merges }

        await notifications.perform(.markAsRead, on: NotificationTarget(roomId: rooms[1], eventId: "$e"))
        await notifications.perform(.markAsRead, on: NotificationTarget(roomId: "!c:example.org", eventId: "$f"))

        XCTAssertEqual(performer.calls, [
            .removeDelivered(rooms),
            .markAsRead(rooms),
            .markEvent("$e", roomId: rooms[1]),
            .removeDelivered(["!c:example.org"]),
            .markAsRead(["!c:example.org"]),
            .markEvent("$f", roomId: "!c:example.org"),
        ])
    }

    // MARK: Mark as Read with no sync

    /// The store does not have the pushed event: the receipt of the chat is
    /// on an older event, so the pushed event gets its own unthreaded
    /// receipt (the app does not know its thread), and the marked-unread
    /// flag goes.
    func testAnEventThatIsNotInTheStoreGetsItsReceipt() async throws {
        let log = FakeSDKLog()
        let room = FakeSDKRoom(rooms[0], log, isMarkedUnread: true)
        room.timeline = FakeReceiptTimeline(storedEvents: ["$old"])
        let client = try await FakeSDKClient.makeClient([room], log: log)

        await client.markAsRead(roomIds: [rooms[0]])
        await client.markNotifiedEventAsRead("$pushed", inRoom: rooms[0])

        XCTAssertEqual(log.calls, ["read \(rooms[0])", "flag \(rooms[0]) false", "receipt \(rooms[0]) unthreaded $pushed"])
    }

    /// The store has the event: the chat's receipt is on it or on a newer
    /// one, and it does not move back.
    func testAnEventInTheStoreGetsNoSecondReceipt() async throws {
        let log = FakeSDKLog()
        let room = FakeSDKRoom(rooms[0], log)
        room.timeline = FakeReceiptTimeline(storedEvents: ["$pushed", "$newer"])
        let client = try await FakeSDKClient.makeClient([room], log: log)

        await client.markAsRead(roomIds: [rooms[0]])
        await client.markNotifiedEventAsRead("$pushed", inRoom: rooms[0])

        XCTAssertEqual(log.calls, ["read \(rooms[0])"])
    }

    /// The whole live path of a merged chat: each member room is read, and
    /// the pushed event gets its receipt in its own room.
    func testAMergedChatReadsEachRoomAndThePushedEventInItsRoom() async throws {
        let log = FakeSDKLog()
        let first = FakeSDKRoom(rooms[0], log)
        let second = FakeSDKRoom(rooms[1], log)
        first.timeline = FakeReceiptTimeline(storedEvents: [])
        second.timeline = FakeReceiptTimeline(storedEvents: [])
        let client = try await FakeSDKClient.makeClient([first, second], log: log)
        let merges = MergedChatDocument(merges: [MergedChat(id: "merge", name: "Merged", rooms: rooms)])

        await NotificationActionRouter.perform(
            .markAsRead,
            on: NotificationTarget(roomId: rooms[1], eventId: "$pushed"),
            merges: merges,
            now: .now,
            performer: LiveNotificationActions(client: client),
            platform: .iOS
        )

        XCTAssertEqual(log.calls, ["read \(rooms[0])", "read \(rooms[1])", "receipt \(rooms[1]) unthreaded $pushed"])
    }

    // MARK: A reply that cannot start

    /// No layer runs the actions: the typed text shows in "Reply not sent".
    func testAReplyWithNoActionLayerPostsReplyNotSent() async {
        let notifications = MatrixNotifications()
        var posted: [String] = []
        notifications.postReplyNotSent = { text, roomId in posted.append("\(roomId) \(text)") }

        await notifications.perform(.reply("on my way"), on: NotificationTarget(roomId: rooms[0], eventId: "$e"))
        await notifications.perform(.markAsRead, on: NotificationTarget(roomId: rooms[0], eventId: "$e"))

        XCTAssertEqual(posted, ["\(rooms[0]) on my way"])
    }

    /// No session after the restore (no saved session, a failed restore,
    /// a soft logout): a Reply posts "Reply not sent", Mark as Read nothing.
    func testAReplyWithNoSessionPostsReplyNotSent() async {
        let lifecycle = SessionLifecycle(appState: AppState(), restore: { nil }, startSync: { _ in }, registerForPush: { _ in })
        var runner = NotificationActionRunner(session: lifecycle)
        var posted: [NotificationActionRunner.Reply] = []
        runner.postReplyNotSent = { posted.append($0) }
        let reply = NotificationActionRunner.Reply(
            identifier: NotificationAction.replyIdentifier,
            userText: "on my way",
            userInfo: NotificationTarget(roomId: rooms[0], eventId: "$e").userInfo
        )

        await runner.run(NotificationAction.replyIdentifier, reply: reply) { _ in XCTFail("no session") }
        await runner.run(NotificationAction.markAsReadIdentifier) { _ in XCTFail("no session") }

        XCTAssertEqual(posted, [NotificationActionRunner.Reply(text: "on my way", roomId: rooms[0])])
    }

    func testOnlyAReplyWithTextIsAReply() {
        let userInfo = NotificationTarget(roomId: rooms[0], eventId: "$e").userInfo
        XCTAssertNil(NotificationActionRunner.Reply(identifier: NotificationAction.replyIdentifier, userText: " ", userInfo: userInfo))
        XCTAssertNil(NotificationActionRunner.Reply(identifier: NotificationAction.markAsReadIdentifier, userText: nil, userInfo: userInfo))
        XCTAssertNil(NotificationActionRunner.Reply(identifier: NotificationAction.replyIdentifier, userText: "hi", userInfo: [:]))
    }

    // MARK: Background launch

    /// The action launches the app in the background, with no scene, and
    /// arrives before the restore ends. It waits for the session, and the
    /// actions are connected with no sync (MATRIX-325). Sync starts when a
    /// scene becomes active.
    func testAnActionBeforeTheSessionIsReadyWaitsForIt() async throws {
        let client = try await HookedClient.makeClient(WaitLog())
        let hooked = try XCTUnwrap(client.client as? HookedClient)
        let merged = MergedChatDocument(merges: [MergedChat(id: "merge", name: "Merged", rooms: rooms)])
        hooked.accountData = try [MergedChatDocument.eventType: MergedChatStoredDocument(merged).jsonString()]
        let restoreGate = AsyncStream<Void>.makeStream()
        var syncStarts: [MatrixClient] = []
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            savedSession: { .saved },
            restore: {
                for await _ in restoreGate.stream {}
                return client
            },
            startSync: { syncStarts.append($0) },
            registerForPush: { _ in }
        )
        var ranWith: MatrixNotifications?
        var hadPerformer = false
        var merges: [String] = []

        let action = Task {
            await NotificationActionRunner(session: lifecycle).run(NotificationAction.replyIdentifier) { notifications in
                ranWith = notifications
                hadPerformer = notifications.actionPerformer != nil
                merges = notifications.mergedChats().merges.map(\.id)
            }
        }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(ranWith, "the action waits for the restore")

        restoreGate.continuation.finish()
        await action.value

        XCTAssertTrue(ranWith === client.notifications)
        XCTAssertTrue(hadPerformer)
        XCTAssertEqual(merges, ["merge"])
        XCTAssertFalse(client.syncServiceStarted)
        XCTAssertTrue(syncStarts.isEmpty, "a background launch starts no sync")

        // The user opens the app: the scene becomes active.
        lifecycle.scene("scene", did: .entered(.inactive))
        lifecycle.scene("scene", did: .entered(.active))
        let deadline = ContinuousClock.now + .seconds(10)
        while syncStarts.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(syncStarts.count, 1)
        XCTAssertTrue(syncStarts.first === client)
        try await client.reset()
    }

    /// MATRIX-242: the app was open with sync, and every scene went to the
    /// background, so sync stopped. An action that arrives then runs, and
    /// does not start sync again.
    func testAnActionAfterTheStopForTheBackgroundStartsNoSync() async throws {
        let client = try await HookedClient.makeClient(WaitLog())
        var steps: [String] = []
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            savedSession: { .saved },
            restore: { client },
            startSync: { _ in steps.append("start") },
            stopSync: { _ in steps.append("stop") },
            registerForPush: { _ in }
        )
        lifecycle.scene("scene", did: .entered(.active))
        await lifecycle.restoreOnLaunch()
        XCTAssertEqual(steps, ["start"])

        lifecycle.scene("scene", did: .entered(.inactive))
        lifecycle.scene("scene", did: .entered(.background))
        let deadline = ContinuousClock.now + .seconds(10)
        while steps.count < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(steps, ["start", "stop"])

        var ranWith: MatrixNotifications?
        await NotificationActionRunner(session: lifecycle).run(NotificationAction.markAsReadIdentifier) { notifications in
            ranWith = notifications
        }
        try await Task.sleep(for: .milliseconds(100))

        XCTAssertTrue(ranWith === client.notifications)
        XCTAssertEqual(steps, ["start", "stop"], "the action starts no sync")
        try await client.reset()
    }

    func testAnActionWithNoSessionDoesNothing() async {
        let lifecycle = SessionLifecycle(appState: AppState(), restore: { nil }, startSync: { _ in }, registerForPush: { _ in })
        var ran = false

        await NotificationActionRunner(session: lifecycle).run(NotificationAction.markAsReadIdentifier) { _ in ran = true }

        XCTAssertFalse(ran)
        XCTAssertEqual(lifecycle.phase, .signedOut)
    }

    /// After a sync start, the actions that it connected stay.
    func testThePreparationKeepsTheActionsOfASyncStart() async throws {
        let client = try await HookedClient.makeClient(WaitLog())
        let performer = RecordingPerformer()
        client.notifications.actionPerformer = performer

        await client.prepareNotificationActions()

        XCTAssertTrue(client.notifications.actionPerformer === performer)
        XCTAssertNil(client.mergedChats)
        try await client.reset()
    }
}
