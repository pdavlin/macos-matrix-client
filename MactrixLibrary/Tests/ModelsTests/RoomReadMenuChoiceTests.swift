import Models
import Testing

/// MATRIX-326: the Mac room menu offers Mark as Read for a room that is
/// unread for any reason.
struct RoomReadMenuChoiceTests {
    @Test(arguments: [
        (UInt64(1), UInt64(0), UInt64(0)),
        (UInt64(0), UInt64(2), UInt64(0)),
        (UInt64(0), UInt64(0), UInt64(1)),
    ])
    func aCountOnlyOffersMarkAsRead(messages: UInt64, notifications: UInt64, mentions: UInt64) {
        let choice = RoomReadMenuChoice(
            numUnreadMessages: messages,
            numUnreadNotifications: notifications,
            numUnreadMentions: mentions,
            isMarkedUnread: false
        )
        #expect(choice == .markAsRead)
    }

    @Test func theFlagOnlyOffersMarkAsRead() {
        let choice = RoomReadMenuChoice(numUnreadMessages: 0, numUnreadNotifications: 0, numUnreadMentions: 0, isMarkedUnread: true)
        #expect(choice == .markAsRead)
    }

    @Test func aCountAndTheFlagOfferMarkAsRead() {
        let choice = RoomReadMenuChoice(numUnreadMessages: 1, numUnreadNotifications: 1, numUnreadMentions: 0, isMarkedUnread: true)
        #expect(choice == .markAsRead)
    }

    @Test func aReadRoomOffersMarkAsUnread() {
        let choice = RoomReadMenuChoice(numUnreadMessages: 0, numUnreadNotifications: 0, numUnreadMentions: 0, isMarkedUnread: false)
        #expect(choice == .markAsUnread)
    }
}
