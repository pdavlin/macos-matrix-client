import Foundation
import Models

// MATRIX-167, MATRIX-277: the client glue of the rail (the Inbox, the
// spaces, the labels) that the Mac sidebar rail and the iOS rail drawer
// share. The rules are in Models (`ChatListRailFilter`, `ChatListRailSpace`,
// `RoomSpaceMap`); these functions feed them from the client, so both apps
// call one rule.

public extension MatrixClient {
    /// The account's chat rooms: every non-space room the badge's
    /// unfiltered room list holds, plus the list's rooms. The list's own
    /// rooms are not enough: the selected filter narrows them.
    ///
    /// MATRIX-170: plus the chats of the launch cache until the SDK's space
    /// graph is ready, because the live lists are empty in the first frames.
    var railChatIds: Set<String> {
        var ids = Set(dockBadge.unreadChats.chats.keys)
        ids.formUnion(roomAccounts.launchChatIds)
        for room in rooms where !room.room.isSpace() {
            ids.insert(room.id)
        }
        return ids
    }

    /// The rail's space items: the top-level joined spaces that hold a chat,
    /// each with its unread mark.
    ///
    /// The unread mark follows the label items: a count of the unread chats
    /// that are not muted (by the room's own mode or by its labels), else a
    /// dot for other unread activity. A low priority chat adds nothing
    /// (MATRIX-180). MATRIX-206: an archived or snoozed chat adds nothing
    /// either.
    var railSpaces: [ChatListRailSpace] {
        let hidden = inbox?.hiddenRoomIds ?? []
        let chats = dockBadge.unreadChats.chats
        return ChatListRailSpace.items(
            joined: railJoinedSpaces,
            spaces: roomAccounts.spaceMap,
            chatIds: railChatIds,
            chats: hidden.isEmpty ? chats : chats.filter { !hidden.contains($0.key) },
            labelMutedRoomIds: labels?.document.labelMutedRoomIds ?? []
        )
    }

    /// The rail's space items with no unread marks: the same items, in the
    /// same order, as `railSpaces`. The Mac's Go menu reads them
    /// (MATRIX-217).
    var railSpaceItems: [ChatListRailSpace] {
        ChatListRailSpace.items(
            joined: railJoinedSpaces,
            spaces: roomAccounts.spaceMap,
            chatIds: railChatIds,
            unread: [:]
        )
    }

    /// The label items' unread marks by label ID. MATRIX-206: an archived
    /// or snoozed chat adds nothing.
    var railLabelBadges: [String: ChatLabelBadge] {
        labels?.badges(hiding: inbox?.hiddenRoomIds ?? []) ?? [:]
    }

    /// The filter a rail selection shows: the selection, or the Inbox when
    /// the selected label or space is not on the rail.
    func resolvedRailFilter(_ selection: ChatListRailFilter) -> ChatListRailFilter {
        let labels = labels?.document ?? ChatLabelDocument()
        guard case .space = selection else {
            return selection.resolved(labels: labels, spaceIds: [])
        }
        let withChats = roomAccounts.spaceMap.roomsBySpace(among: railChatIds)
        let railSpaceIds = Set(railJoinedSpaces.map(\.id).filter { withChats[$0] != nil })
        return selection.resolved(labels: labels, spaceIds: railSpaceIds)
    }

    /// The room IDs the SDK room list is narrowed to for a rail selection,
    /// or nil for the Inbox.
    func railNarrowingRoomIds(_ selection: ChatListRailFilter) -> [String]? {
        resolvedRailFilter(selection).narrowingRoomIds(
            labels: labels?.document ?? ChatLabelDocument(),
            spaces: roomAccounts.spaceMap,
            chatIds: railChatIds
        )
    }

    /// The name of the rail item a selection shows: the space's or the
    /// label's name, or nil for the Inbox.
    func railFilterName(_ selection: ChatListRailFilter) -> String? {
        switch resolvedRailFilter(selection) {
        case .inbox:
            nil
        case let .space(id):
            roomAccounts.topLevelSpaces.first { $0.id == id }?.name
        case let .label(id):
            labels?.document.label(id: id)?.name
        }
    }

    /// The top-level joined spaces, in the SDK's order. MATRIX-170: from
    /// `RoomAccountNames.topLevelSpaces`, which holds the cached list until
    /// the SDK gives its list.
    private var railJoinedSpaces: [ChatListRailSpace] {
        roomAccounts.topLevelSpaces.map { space in
            ChatListRailSpace(id: space.id, name: space.name, avatarUrl: space.avatarUrl)
        }
    }
}
