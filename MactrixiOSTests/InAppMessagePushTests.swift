@testable import Core
@testable import MactrixiOS
import Models
import UserNotifications
import Utils
import XCTest

/// MATRIX-298: the content of a push that arrives while the app is open,
/// and the banner's message from it.
@MainActor
final class InAppMessagePushTests: XCTestCase {
    /// What the Notification Service Extension writes
    /// (`PushNotificationContent.apply`) for a message in a group's thread.
    func testThePushOfTheExtensionGivesTheBanner() async throws {
        let notifications = MatrixNotifications()
        notifications.chatRow = { ChatListRowModel(id: $0, title: "Design") }
        let content = Self.content(title: "Design Team", subtitle: "Ada", body: "Lunch?")
        let target = NotificationTarget(roomId: "!a:x", eventId: "$e", threadRoot: "$r")
        PushNotificationContent.apply(target, category: NotificationAction.threadMessageCategoryIdentifier, to: content)

        let push = await notifications.foregroundPush(content)
        XCTAssertEqual(push, ForegroundPush(target: target))

        let message = try XCTUnwrap(notifications.inAppMessage(content, for: push))
        XCTAssertEqual(message.target, target)
        XCTAssertEqual(message.chat.title, "Design", "the app's name for the chat, for a merged chat's name")
        XCTAssertEqual(message.sender, "Ada")
        XCTAssertEqual(message.text, "Lunch?")
    }

    /// The extension did not run or ran out of time: Sygnal's own keys.
    func testAPushThatTheExtensionDidNotRewriteStillHasItsRoom() async throws {
        let notifications = MatrixNotifications()
        let content = Self.content(title: "Round", body: "New message")
        content.userInfo = [PushNotificationPayload.roomIDKey: "!a:x", PushNotificationPayload.eventIDKey: "$e"]

        let push = await notifications.foregroundPush(content)
        XCTAssertEqual(push, ForegroundPush(target: NotificationTarget(roomId: "!a:x", eventId: "$e")))
        let message = try XCTUnwrap(notifications.inAppMessage(content, for: push))
        XCTAssertNil(message.sender)
        XCTAssertEqual(message.chat.title, "Round")
    }

    func testALowPriorityOrLabelMutedChatIsQuiet() async {
        let notifications = MatrixNotifications()
        let content = Self.content(title: "Design", body: "Hi")
        content.userInfo = NotificationTarget(roomId: "!a:x").userInfo
        let plain = await notifications.foregroundPush(content)
        XCTAssertFalse(plain.isQuiet)

        // The extension's mark.
        content.interruptionLevel = .passive
        let passive = await notifications.foregroundPush(content)
        XCTAssertTrue(passive.isQuiet)

        // The app's own state, for a push with no mark.
        content.interruptionLevel = .active
        notifications.labelMutedRoomIds = ["!a:x"]
        let muted = await notifications.foregroundPush(content)
        XCTAssertTrue(muted.isQuiet)
        notifications.labelMutedRoomIds = []
        notifications.isLowPriority = { $0 == "!a:x" }
        let lowPriority = await notifications.foregroundPush(content)
        XCTAssertTrue(lowPriority.isQuiet)
    }

    func testAReminderIsNotAMessage() async {
        let content = Self.content(title: "Design", body: "Reminder")
        content.userInfo = [NotificationTarget.roomIdKey: "!a:x", NotificationTarget.reminderKey: true]
        let push = await MatrixNotifications().foregroundPush(content)
        XCTAssertTrue(push.isReminder)
    }

    private static func content(title: String, subtitle: String = "", body: String) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = title
        content.subtitle = subtitle
        content.body = body
        return content
    }
}
