import Foundation

/// The read item of the Mac sidebar's room menu (MATRIX-326): Mark as Read
/// for a room that is unread for any reason, else Mark as Unread.
///
/// A room is unread when one of the SDK's counters is above 0 or when it
/// has the marked-unread flag, the rule of the row's badge and bold title
/// (`ChatListUnread`). The iOS chat list uses the same rule
/// (`RoomListChatActions.read`).
public enum RoomReadMenuChoice: Equatable, Sendable {
    /// The receipt and the flag clear (`MatrixClient.markAsRead(roomIds:)`).
    case markAsRead
    /// The marked-unread flag (`Room.setUnreadFlag(newValue: true)`).
    case markAsUnread

    /// The choice for the SDK's counters and flag.
    ///
    /// - Parameters:
    ///   - numUnreadMessages: `RoomInfo.numUnreadMessages`.
    ///   - numUnreadNotifications: `RoomInfo.numUnreadNotifications`.
    ///   - numUnreadMentions: `RoomInfo.numUnreadMentions`.
    ///   - isMarkedUnread: `RoomInfo.isMarkedUnread`.
    public init(numUnreadMessages: UInt64, numUnreadNotifications: UInt64, numUnreadMentions: UInt64, isMarkedUnread: Bool) {
        let unread = ChatListUnread(
            numUnreadMessages: numUnreadMessages,
            numUnreadNotifications: numUnreadNotifications,
            numUnreadMentions: numUnreadMentions,
            isMarkedUnread: isMarkedUnread,
            isMuted: false
        )
        self = unread.isUnread ? .markAsRead : .markAsUnread
    }

    /// The choice for a room's info.
    public init(roomInfo: some RoomInfo) {
        self.init(
            numUnreadMessages: roomInfo.numUnreadMessages,
            numUnreadNotifications: roomInfo.numUnreadNotifications,
            numUnreadMentions: roomInfo.numUnreadMentions,
            isMarkedUnread: roomInfo.isMarkedUnread
        )
    }
}
