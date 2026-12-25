import Foundation
import Models
import Testing

/// A fake SDK layer for the notification actions: it records each call.
@MainActor
private final class FakePerformer: NotificationActionPerformer {
    enum Call: Equatable {
        case send(text: String, roomId: String, threadRoot: String?)
        case markAsRead([String])
        case markEvent(String, roomId: String, threadRoot: String?)
        case remind([String], Date)
        case removeDelivered([String])
    }

    private(set) var calls: [Call] = []

    func sendReply(_ text: String, toRoom roomId: String, threadRoot: String?) async {
        calls.append(.send(text: text, roomId: roomId, threadRoot: threadRoot))
    }

    func markAsRead(roomIds: [String]) async {
        calls.append(.markAsRead(roomIds))
    }

    func markNotifiedEventAsRead(_ eventId: String, inRoom roomId: String, threadRoot: String?) async {
        calls.append(.markEvent(eventId, roomId: roomId, threadRoot: threadRoot))
    }

    func remind(roomIds: [String], at date: Date) async {
        calls.append(.remind(roomIds, date))
    }

    func removeDeliveredNotifications(roomIds: [String]) async {
        calls.append(.removeDelivered(roomIds))
    }
}

/// MATRIX-221: the notification actions, from the response's identifier
/// to the SDK calls.
@MainActor
struct NotificationActionTests {
    private let defaultIdentifier = "com.apple.UNNotificationDefaultActionIdentifier"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let seth = MergedChat(id: "m-seth", name: "Seth", rooms: ["!slack", "!groupme"])

    private func action(_ identifier: String, text: String? = nil) -> NotificationAction? {
        NotificationAction(identifier: identifier, defaultIdentifier: defaultIdentifier, userText: text)
    }

    private func perform(
        _ action: NotificationAction,
        on target: NotificationTarget,
        merges: [MergedChat] = [],
        platform: NotificationPlatform = .macOS
    ) async -> [FakePerformer.Call] {
        let performer = FakePerformer()
        await NotificationActionRouter.perform(
            action,
            on: target,
            merges: MergedChatDocument(merges: merges),
            now: now,
            performer: performer,
            platform: platform
        )
        return performer.calls
    }

    // MARK: Identifier to action

    @Test func clickOpensTheChat() {
        #expect(action(defaultIdentifier) == .open)
    }

    @Test func eachActionIdentifierMapsToItsAction() {
        #expect(action(NotificationAction.replyIdentifier, text: "on my way") == .reply("on my way"))
        #expect(action(NotificationAction.markAsReadIdentifier) == .markAsRead)
        #expect(action(NotificationAction.remindInOneHourIdentifier) == .remindInOneHour)
    }

    @Test func dismissAndUnknownIdentifiersDoNothing() {
        #expect(action("com.apple.UNNotificationDismissActionIdentifier") == nil)
        #expect(action("something.else") == nil)
    }

    /// The text goes as typed: markdown and spaces stay.
    @Test func replyKeepsTheTextAsTyped() {
        #expect(action(NotificationAction.replyIdentifier, text: "  *see* you\n") == .reply("  *see* you\n"))
    }

    @Test func replyWithNoTextDoesNothing() {
        #expect(action(NotificationAction.replyIdentifier, text: nil) == nil)
        #expect(action(NotificationAction.replyIdentifier, text: "") == nil)
        #expect(action(NotificationAction.replyIdentifier, text: " \n\t") == nil)
    }

    // MARK: userInfo

    @Test func targetSurvivesTheUserInfo() {
        let target = NotificationTarget(roomId: "!room", eventId: "$event", threadRoot: "$root")
        #expect(NotificationTarget(userInfo: target.userInfo) == target)
    }

    @Test func targetWithNoThreadHasNoThreadKey() {
        let target = NotificationTarget(roomId: "!room", eventId: "$event")
        #expect(target.userInfo == [NotificationTarget.roomIdKey: "!room", NotificationTarget.eventIdKey: "$event"])
    }

    /// A MATRIX-89 push notification and a reminder carry only the room.
    @Test func userInfoWithOnlyTheRoomIsATarget() {
        let info: [AnyHashable: Any] = ["roomId": "!room", "reminder": true]
        #expect(NotificationTarget(userInfo: info) == NotificationTarget(roomId: "!room"))
    }

    @Test func userInfoWithNoRoomIsNoTarget() {
        #expect(NotificationTarget(userInfo: ["eventId": "$event"]) == nil)
    }

    // MARK: Reply routing

    @Test func replyGoesToTheMainTimelineOfTheRoom() async {
        let calls = await perform(.reply("hi"), on: NotificationTarget(roomId: "!room", eventId: "$event"))
        #expect(calls == [.send(text: "hi", roomId: "!room", threadRoot: nil)])
    }

    /// A message in a thread gets its reply in that thread (MATRIX-216).
    @Test func replyToAMessageInAThreadGoesIntoTheThread() async {
        let target = NotificationTarget(roomId: "!room", eventId: "$reply", threadRoot: "$root")
        let calls = await perform(.reply("hi"), on: target)
        #expect(calls == [.send(text: "hi", roomId: "!room", threadRoot: "$root")])
    }

    /// The reply goes where the message came from, not to the merged
    /// chat's default room.
    @Test func replyInAMergedChatGoesToTheNotifiedRoom() async {
        let calls = await perform(.reply("hi"), on: NotificationTarget(roomId: "!groupme", eventId: "$event"), merges: [seth])
        #expect(calls == [.send(text: "hi", roomId: "!groupme", threadRoot: nil)])
    }

    // MARK: Mark as Read

    @Test func markAsReadRemovesTheNotificationsAndSendsTheReceipt() async {
        let calls = await perform(.markAsRead, on: NotificationTarget(roomId: "!room", eventId: "$event"))
        #expect(calls == [.removeDelivered(["!room"]), .markAsRead(["!room"])])
    }

    /// A merged chat is one chat: each member room is read.
    @Test func markAsReadInAMergedChatReadsEveryMember() async {
        let calls = await perform(.markAsRead, on: NotificationTarget(roomId: "!groupme"), merges: [seth])
        #expect(calls == [.removeDelivered(["!slack", "!groupme"]), .markAsRead(["!slack", "!groupme"])])
    }

    /// MATRIX-255: the iOS Mark as Read also reads the notified event in
    /// its room, after the chat.
    @Test func theIOSMarkAsReadAlsoReadsTheNotifiedEvent() async {
        let calls = await perform(.markAsRead, on: NotificationTarget(roomId: "!room", eventId: "$event"), platform: .iOS)
        #expect(calls == [.removeDelivered(["!room"]), .markAsRead(["!room"]), .markEvent("$event", roomId: "!room", threadRoot: nil)])
    }

    /// MATRIX-326: the thread root goes with the event, so that the event
    /// gets a threaded receipt.
    @Test func theIOSMarkAsReadPassesTheThreadRoot() async {
        let target = NotificationTarget(roomId: "!room", eventId: "$reply", threadRoot: "$root")
        let calls = await perform(.markAsRead, on: target, platform: .iOS)
        #expect(calls == [.removeDelivered(["!room"]), .markAsRead(["!room"]), .markEvent("$reply", roomId: "!room", threadRoot: "$root")])
    }

    /// Each member room is read; the notified event is in its own room.
    @Test func theIOSMarkAsReadInAMergedChatReadsTheEventInItsRoom() async {
        let target = NotificationTarget(roomId: "!groupme", eventId: "$event")
        let calls = await perform(.markAsRead, on: target, merges: [seth], platform: .iOS)
        #expect(calls == [
            .removeDelivered(["!slack", "!groupme"]),
            .markAsRead(["!slack", "!groupme"]),
            .markEvent("$event", roomId: "!groupme", threadRoot: nil),
        ])
    }

    /// A notification with no event (a reminder) reads the chat only.
    @Test func theIOSMarkAsReadWithNoEventReadsTheChatOnly() async {
        let calls = await perform(.markAsRead, on: NotificationTarget(roomId: "!room"), platform: .iOS)
        #expect(calls == [.removeDelivered(["!room"]), .markAsRead(["!room"])])
    }

    /// The Mac syncs: a message in the main timeline gets no second
    /// receipt.
    @Test func theMacMarkAsReadDoesNotReadTheNotifiedEvent() async {
        let target = NotificationTarget(roomId: "!groupme", eventId: "$event")
        let calls = await perform(.markAsRead, on: target, merges: [seth], platform: .macOS)
        #expect(calls == [.removeDelivered(["!slack", "!groupme"]), .markAsRead(["!slack", "!groupme"])])
    }

    /// MATRIX-326: the chat's receipt is for the main thread, so a message
    /// in a thread also gets its threaded receipt on the Mac.
    @Test func theMacMarkAsReadReadsANotifiedThreadEvent() async {
        let target = NotificationTarget(roomId: "!groupme", eventId: "$reply", threadRoot: "$root")
        let calls = await perform(.markAsRead, on: target, merges: [seth], platform: .macOS)
        #expect(calls == [
            .removeDelivered(["!slack", "!groupme"]),
            .markAsRead(["!slack", "!groupme"]),
            .markEvent("$reply", roomId: "!groupme", threadRoot: "$root"),
        ])
    }

    // MARK: Remind in 1 Hour

    @Test func remindSetsAReminderOneHourFromNow() async {
        let calls = await perform(.remindInOneHour, on: NotificationTarget(roomId: "!room"))
        #expect(calls == [.remind(["!room"], now.addingTimeInterval(3600))])
    }

    @Test func remindInAMergedChatRemindsTheMergedChat() async {
        let calls = await perform(.remindInOneHour, on: NotificationTarget(roomId: "!slack"), merges: [seth])
        #expect(calls == [.remind(["!slack", "!groupme"], now.addingTimeInterval(3600))])
    }

    /// The delegate selects the chat; the router calls nothing.
    @Test func openCallsNothing() async {
        let calls = await perform(.open, on: NotificationTarget(roomId: "!room"))
        #expect(calls.isEmpty)
    }

    // MARK: Unfollow Thread (MATRIX-286)

    @Test func unfollowThreadIdentifierParses() {
        #expect(action(NotificationAction.unfollowThreadIdentifier) == .unfollowThread)
    }

    /// The delegate unfollows with `ThreadFollowStore`; the router calls
    /// nothing, so the action needs no sync.
    @Test func unfollowThreadCallsNoPerformer() async {
        let calls = await perform(.unfollowThread, on: NotificationTarget(roomId: "!room", eventId: "$reply", threadRoot: "$root"))
        #expect(calls.isEmpty)
    }

    @Test func aThreadMessageGetsTheThreadCategory() {
        #expect(NotificationAction.categoryIdentifier(threadRoot: "$root") == NotificationAction.threadMessageCategoryIdentifier)
        #expect(NotificationAction.categoryIdentifier(threadRoot: nil) == NotificationAction.messageCategoryIdentifier)
    }

    // MARK: Categories (MATRIX-255)

    /// The Mac's actions do not change.
    @Test func theMacCategoriesHaveReplyMarkAsReadAndRemind() {
        let categories = NotificationAction.categoryActionIdentifiers(on: .macOS)
        let message = [
            NotificationAction.replyIdentifier,
            NotificationAction.markAsReadIdentifier,
            NotificationAction.remindInOneHourIdentifier,
        ]
        #expect(categories == [
            NotificationAction.messageCategoryIdentifier: message,
            NotificationAction.threadMessageCategoryIdentifier: message + [NotificationAction.unfollowThreadIdentifier],
        ])
    }

    /// Remind in 1 Hour is Mac only (MATRIX-256).
    @Test func theIOSCategoriesHaveReplyAndMarkAsRead() {
        let categories = NotificationAction.categoryActionIdentifiers(on: .iOS)
        let message = [NotificationAction.replyIdentifier, NotificationAction.markAsReadIdentifier]
        #expect(categories == [
            NotificationAction.messageCategoryIdentifier: message,
            NotificationAction.threadMessageCategoryIdentifier: message + [NotificationAction.unfollowThreadIdentifier],
        ])
    }

    @Test func theThreadRootTravelsInUserInfo() {
        let target = NotificationTarget(roomId: "!room", eventId: "$reply", threadRoot: "$root")
        #expect(NotificationTarget(userInfo: target.userInfo) == target)
    }

    // MARK: Delivered notifications

    @Test func onlyTheChatsMessageNotificationsAreRemoved() {
        let delivered: [(identifier: String, userInfo: [AnyHashable: Any])] = [
            ("a", ["roomId": "!room", "eventId": "$1"]),
            ("b", ["roomId": "!other", "eventId": "$2"]),
            ("c", ["roomId": "!room", "reminder": true]),
            ("d", ["roomId": "!member", "eventId": "$3"]),
            ("e", [:]),
        ]
        let removed = NotificationTarget.messageNotificationIdentifiers(in: delivered, roomIds: ["!room", "!member"])
        #expect(removed == ["a", "d"])
    }
}
