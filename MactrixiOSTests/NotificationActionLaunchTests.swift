@testable import Core
@testable import MactrixiOS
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

    func remind(roomIds: [String], at _: Date) async {
        calls.append(.remind(roomIds))
    }

    func removeDeliveredNotifications(roomIds: [String]) async {
        calls.append(.removeDelivered(roomIds))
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
            .removeDelivered(["!c:example.org"]),
            .markAsRead(["!c:example.org"]),
        ])
    }

    // MARK: Background launch

    /// The action arrives before the restore ends, while the scene is in
    /// the background. It waits for the session, and the actions are
    /// connected with no sync.
    func testAnActionBeforeTheSessionIsReadyWaitsForIt() async throws {
        let client = try await HookedClient.makeClient(WaitLog())
        let hooked = try XCTUnwrap(client.client as? HookedClient)
        let merged = MergedChatDocument(merges: [MergedChat(id: "merge", name: "Merged", rooms: rooms)])
        hooked.accountData = try [MergedChatDocument.eventType: MergedChatStoredDocument(merged).jsonString()]
        let restoreGate = AsyncStream<Void>.makeStream()
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            savedSession: { .saved },
            restore: {
                for await _ in restoreGate.stream {}
                return client
            },
            startSync: { _ in XCTFail("a notification action starts no sync") },
            registerForPush: { _ in }
        )
        lifecycle.scene("scene", did: .entered(.background))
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
