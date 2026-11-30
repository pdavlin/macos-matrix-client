import Foundation
import Models
import Testing

/// MATRIX-244: the iOS app icon badge counts chats by the Dock badge rule,
/// and a push adds its chat once.
struct AppIconBadgeTests {
    private let seth = MergedChat(id: "m-seth", name: "Seth", rooms: ["!slack1", "!slack2"])

    private func snapshot(
        _ chats: [UnreadChatState],
        labelMuted: Set<String> = [],
        merges: [MergedChat] = [],
        hidden: Set<String> = []
    ) -> AppIconBadgeSnapshot {
        AppIconBadgeSnapshot(
            chats: chats,
            labelMutedRoomIds: labelMuted,
            mergedChats: MergedChatDocument(merges: merges),
            hiddenRoomIds: hidden
        )
    }

    // MARK: The app's count

    /// The badge is the Dock badge count, for the same inputs.
    @Test func countEqualsTheDockBadgeCount() {
        let chats = [
            UnreadChatState(roomId: "!slack1", numUnreadMessages: 3, isDirect: true),
            UnreadChatState(roomId: "!slack2", numUnreadNotifications: 2),
            UnreadChatState(roomId: "!group", numUnreadNotifications: 1),
            UnreadChatState(roomId: "!quiet", numUnreadMessages: 4),
            UnreadChatState(roomId: "!marked", isMarkedUnread: true),
            UnreadChatState(roomId: "!muted", numUnreadNotifications: 1, isMuted: true),
            UnreadChatState(roomId: "!labelMuted", numUnreadNotifications: 1),
            UnreadChatState(roomId: "!low", numUnreadNotifications: 1, isLowPriority: true),
            UnreadChatState(roomId: "!archived", numUnreadNotifications: 1),
        ]
        let document = MergedChatDocument(merges: [seth])
        let badge = AppIconBadgeSnapshot(
            chats: chats,
            labelMutedRoomIds: ["!labelMuted"],
            mergedChats: document,
            hiddenRoomIds: ["!archived"]
        )
        let dock = DockBadge.unreadChatCount(
            chats,
            labelMutedRoomIds: ["!labelMuted"],
            mergedChats: document,
            hiddenRoomIds: ["!archived"]
        )
        #expect(badge.count == dock)
        #expect(badge.unreadChatIDs == ["m-seth", "!group", "!marked"])
    }

    /// Ten unread messages in one chat count one: chats, not messages.
    @Test func manyMessagesInOneChatCountOne() {
        let badge = snapshot([UnreadChatState(roomId: "!a", numUnreadNotifications: 10, numUnreadMessages: 10)])
        #expect(badge.count == 1)
    }

    @Test func exclusionsAreTheRoomsThatNeverCount() {
        let badge = snapshot(
            [
                UnreadChatState(roomId: "!muted", isMuted: true),
                UnreadChatState(roomId: "!low", isLowPriority: true),
                UnreadChatState(roomId: "!plain"),
                UnreadChatState(roomId: "!archived"),
            ],
            labelMuted: ["!labelMuted"],
            hidden: ["!archived"]
        )
        #expect(badge.excludedRoomIDs == ["!muted", "!low", "!labelMuted"])
    }

    @Test func mergedRoomsMapToTheirMerge() {
        let badge = snapshot([], merges: [seth])
        #expect(badge.chatIDByRoomID == ["!slack1": "m-seth", "!slack2": "m-seth"])
    }

    // MARK: A push

    @Test func pushFromAReadChatAddsOne() {
        var badge = snapshot([UnreadChatState(roomId: "!a", numUnreadNotifications: 1), UnreadChatState(roomId: "!b")])
        #expect(badge.badgeAfterPush(roomID: "!b") == 2)
    }

    @Test func pushFromAnUnreadChatAddsNothing() {
        var badge = snapshot([UnreadChatState(roomId: "!a", numUnreadNotifications: 1)])
        #expect(badge.badgeAfterPush(roomID: "!a") == 1)
    }

    /// The second push of one chat finds the chat that the first added.
    @Test func secondPushFromOneChatAddsNothing() {
        var badge = snapshot([])
        #expect(badge.badgeAfterPush(roomID: "!new") == 1)
        #expect(badge.badgeAfterPush(roomID: "!new") == 1)
        #expect(badge.badgeAfterPush(roomID: "!other") == 2)
    }

    /// A merged chat counts once: a push from a member adds nothing when a
    /// sibling is already unread, and two members add one.
    @Test func mergedChatCountsOnce() {
        var unread = snapshot([UnreadChatState(roomId: "!slack1", numUnreadNotifications: 1)], merges: [seth])
        #expect(unread.badgeAfterPush(roomID: "!slack2") == 1)

        var read = snapshot([], merges: [seth])
        #expect(read.badgeAfterPush(roomID: "!slack1") == 1)
        #expect(read.badgeAfterPush(roomID: "!slack2") == 1)
    }

    @Test(arguments: ["!muted", "!low", "!labelMuted"])
    func pushFromAnExcludedRoomAddsNothing(roomID: String) {
        var badge = snapshot(
            [
                UnreadChatState(roomId: "!muted", isMuted: true),
                UnreadChatState(roomId: "!low", isLowPriority: true),
                UnreadChatState(roomId: "!a", numUnreadNotifications: 1),
            ],
            labelMuted: ["!labelMuted"]
        )
        #expect(badge.badgeAfterPush(roomID: roomID) == 1)
        #expect(badge.count == 1)
    }

    /// A message from another person ends an archive or a snooze, so the
    /// chat counts again.
    @Test func pushFromAHiddenChatAddsOne() {
        var badge = snapshot([UnreadChatState(roomId: "!archived", numUnreadNotifications: 1)], hidden: ["!archived"])
        #expect(badge.count == 0)
        #expect(badge.badgeAfterPush(roomID: "!archived") == 1)
    }

    @Test func snapshotSurvivesJSON() throws {
        let badge = snapshot(
            [UnreadChatState(roomId: "!a", numUnreadNotifications: 1), UnreadChatState(roomId: "!m", isMuted: true)],
            merges: [seth]
        )
        let decoded = try JSONDecoder().decode(AppIconBadgeSnapshot.self, from: JSONEncoder().encode(badge))
        #expect(decoded == badge)
    }
}
