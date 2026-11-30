import Foundation

/// The Dock badge with merged chats (MATRIX-144).
///
/// The badge counts chats, not messages (MATRIX-119). A merged chat is one
/// chat, so it adds at most one, however many of its member rooms are unread.
public extension DockBadge {
    /// The number of chats with unread activity, where every merged chat
    /// counts as one chat.
    ///
    /// Each room is judged by `counts(_:isMutedByLabel:)` with its own mute.
    /// A merged chat adds one when at least one member room counts. A muted
    /// member therefore adds nothing, and its unmuted siblings still can: the
    /// same "follow the member's own mute" rule as the notifications (see
    /// `MergedNotificationRemap`). A merged chat whose members are all muted
    /// never counts. A low priority member is treated the same as a muted
    /// member (MATRIX-184): it adds nothing, and its siblings still can.
    ///
    /// With an empty document the result equals
    /// `unreadChatCount(_:labelMutedRoomIds:)`.
    ///
    /// - Parameters:
    ///   - chats: the unread inputs of every non-space room.
    ///   - labelMutedRoomIds: `ChatLabelDocument.labelMutedRoomIds`.
    ///   - mergedChats: the account's merged chats.
    ///   - hiddenRoomIds: the archived and snoozed rooms
    ///     (`InboxStateDocument.hiddenRoomIds(merges:)`, MATRIX-206). They
    ///     never count.
    /// - Returns: the count, zero or more.
    static func unreadChatCount(
        _ chats: some Sequence<UnreadChatState>,
        labelMutedRoomIds: Set<String>,
        mergedChats: MergedChatDocument,
        hiddenRoomIds: Set<String> = []
    ) -> Int {
        unreadChatIDs(
            chats,
            labelMutedRoomIds: labelMutedRoomIds,
            mergedChats: mergedChats,
            hiddenRoomIds: hiddenRoomIds
        ).count
    }

    /// The chats that `unreadChatCount(_:labelMutedRoomIds:mergedChats:hiddenRoomIds:)`
    /// counts, one ID for each chat (MATRIX-244).
    ///
    /// The ID of a merged chat is the merge's ID (`mergedChatIDByRoom(_:)`). The
    /// ID of any other chat is its room ID.
    ///
    /// - Parameters: the same as
    ///   `unreadChatCount(_:labelMutedRoomIds:mergedChats:hiddenRoomIds:)`.
    /// - Returns: the IDs. Their number is the count.
    static func unreadChatIDs(
        _ chats: some Sequence<UnreadChatState>,
        labelMutedRoomIds: Set<String>,
        mergedChats: MergedChatDocument,
        hiddenRoomIds: Set<String> = []
    ) -> Set<String> {
        let mergedChatIdByRoom = mergedChatIDByRoom(mergedChats)
        var ids: Set<String> = []
        for chat in chats {
            guard !hiddenRoomIds.contains(chat.roomId),
                  counts(chat, isMutedByLabel: labelMutedRoomIds.contains(chat.roomId))
            else { continue }
            ids.insert(mergedChatIdByRoom[chat.roomId] ?? chat.roomId)
        }
        return ids
    }

    /// The merge ID of each room that is in a merged chat. A room in more
    /// than one merge belongs to the first.
    static func mergedChatIDByRoom(_ mergedChats: MergedChatDocument) -> [String: String] {
        var mergedChatIdByRoom: [String: String] = [:]
        for merge in mergedChats.merges {
            for room in merge.rooms where mergedChatIdByRoom[room] == nil {
                mergedChatIdByRoom[room] = merge.id
            }
        }
        return mergedChatIdByRoom
    }
}
