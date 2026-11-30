import Foundation

/// The iOS app icon badge: the unread chat count of the Mac Dock badge
/// (MATRIX-244, MATRIX-119).
///
/// The running app counts with `DockBadge` and writes this snapshot to the
/// App Group. The Notification Service Extension has no sync and no room
/// list, so it cannot count. It reads the snapshot and adds the pushed chat
/// if the snapshot does not hold it yet (`badgeAfterPush(roomID:)`).
///
/// The snapshot is only as new as the last app write. A chat that the user
/// reads on another device stays in it until the app runs again.
public struct AppIconBadgeSnapshot: Codable, Equatable, Sendable {
    /// The chats that count, one ID each: a merge ID for a merged chat, else
    /// the room ID (`DockBadge.unreadChatIDs`). Their number is the badge.
    public var unreadChatIDs: Set<String>
    /// The merge ID of each room that is in a merged chat.
    public var chatIDByRoomID: [String: String]
    /// The rooms that never count, so a push from them does not change the
    /// badge: own mute, label mute (MATRIX-77), and low priority (MATRIX-184).
    ///
    /// Archived and snoozed rooms are not here. A push is a message from
    /// another person, and such a message ends an archive or a snooze
    /// (`InboxStateDocument.applyActivity`), so the chat counts again.
    public var excludedRoomIDs: Set<String>

    public init(
        unreadChatIDs: Set<String> = [],
        chatIDByRoomID: [String: String] = [:],
        excludedRoomIDs: Set<String> = []
    ) {
        self.unreadChatIDs = unreadChatIDs
        self.chatIDByRoomID = chatIDByRoomID
        self.excludedRoomIDs = excludedRoomIDs
    }

    /// The badge number: the count of unread chats.
    public var count: Int {
        unreadChatIDs.count
    }

    /// The snapshot of the app's current unread state, by the Dock badge
    /// rule (`DockBadge.unreadChatIDs`).
    ///
    /// - Parameters: the same as
    ///   `DockBadge.unreadChatIDs(_:labelMutedRoomIds:mergedChats:hiddenRoomIds:)`.
    public init(
        chats: some Collection<UnreadChatState>,
        labelMutedRoomIds: Set<String>,
        mergedChats: MergedChatDocument,
        hiddenRoomIds: Set<String>
    ) {
        var excluded = labelMutedRoomIds
        for chat in chats where chat.isMuted || chat.isLowPriority {
            excluded.insert(chat.roomId)
        }
        self.init(
            unreadChatIDs: DockBadge.unreadChatIDs(
                chats,
                labelMutedRoomIds: labelMutedRoomIds,
                mergedChats: mergedChats,
                hiddenRoomIds: hiddenRoomIds
            ),
            chatIDByRoomID: DockBadge.mergedChatIDByRoom(mergedChats),
            excludedRoomIDs: excluded
        )
    }

    /// Adds the chat of a pushed event, and returns the new badge.
    ///
    /// The server pushes only an event that its push rules say to notify, so
    /// the room has an unread notification and counts by
    /// `DockBadge.counts(_:isMutedByLabel:)`, unless it is in
    /// `excludedRoomIDs`. A chat that the snapshot already holds adds
    /// nothing: ten pushes from one chat give one.
    ///
    /// - Parameter roomID: the room of the pushed event.
    /// - Returns: the badge number after the push.
    public mutating func badgeAfterPush(roomID: String) -> Int {
        if !excludedRoomIDs.contains(roomID) {
            unreadChatIDs.insert(chatIDByRoomID[roomID] ?? roomID)
        }
        return count
    }
}
