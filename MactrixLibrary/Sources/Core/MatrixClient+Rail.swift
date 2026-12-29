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

// MARK: - Mark as Read for a rail entry (MATRIX-321)

public extension MatrixClient {
    /// The unread chats that the chat list shows after a click on a rail
    /// entry, with the list filter that the window or the scene has now.
    func railUnreadGroup(of rail: ChatListRailFilter, filter: ChatListFilter) -> ChatListUnreadGroup {
        ChatListMerging.unreadGroup(
            rail: rail,
            filter: filter,
            states: dockBadge.unreadChats.chats,
            labels: labels?.document ?? ChatLabelDocument(),
            spaces: roomAccounts.spaceMap,
            merges: mergedChats?.document ?? MergedChatDocument(),
            inbox: inbox?.document ?? InboxStateDocument(),
            drafts: composerDrafts.drafts,
            loadedEntries: { chatListEntries(rooms: chatRooms) }
        )
    }

    /// The most rooms that `markAsRead(_:)` marks at one time. Each one gets
    /// a timeline (MATRIX-326: the room's open one or a new one), and a
    /// server can refuse many requests.
    internal static let mostRoomsReadAtOneTime = 4

    /// Marks each chat of the group as read (`markAsRead(roomIds:)`), a few
    /// rooms at a time. The SDK reads up to the newest message of each room,
    /// also one that came after the menu was made.
    ///
    /// - Returns: the note that tells how many chats failed, or nil.
    func markAsRead(_ group: ChatListUnreadGroup) async -> InboxNotice? {
        var waiting = group.roomIds.makeIterator()
        var failed: Set<String> = []
        await withTaskGroup(of: [String].self) { tasks in
            for _ in 0 ..< Self.mostRoomsReadAtOneTime {
                guard let roomId = waiting.next() else { break }
                tasks.addTask { await self.markAsRead(roomIds: [roomId], source: .rail) }
            }
            for await rooms in tasks {
                failed.formUnion(rooms)
                if let roomId = waiting.next() {
                    tasks.addTask { await self.markAsRead(roomIds: [roomId], source: .rail) }
                }
            }
        }
        return group.failure(ofRooms: failed)
    }
}
