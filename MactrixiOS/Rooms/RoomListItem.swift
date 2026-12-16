import Core
import MatrixRustSDK
import Models

/// One row of the iOS room list. `SidebarRoom` is the live conformance; the
/// protocol keeps the section rules and the views testable without SDK rooms.
@MainActor
protocol RoomListItem: Identifiable where ID == String {
    /// The SDK-computed name. mautrix bridges set portal names and avatars as
    /// room state, so a bridged chat shows the remote contact here.
    var title: String { get }
    var avatarUrl: String? { get }
    var info: (any Models.RoomInfo)? { get }
    var isFavourite: Bool { get }
    var isDirect: Bool { get }
    var isSpace: Bool { get }
    var isMuted: Bool { get }
    /// The room has the low priority tag (MATRIX-273, 305).
    var isLowPriority: Bool { get }
    /// The account is invited to the room and did not answer (MATRIX-305).
    var isInvite: Bool { get }

    /// MATRIX-278: a row of this room shows. The first call in the session
    /// loads the members of a group without a room avatar and with too few
    /// heroes, for the avatar's bubble cluster (MATRIX-133), as on the Mac.
    func chatListRowDidAppear()
    /// MATRIX-278: a row of this room left the screen.
    func chatListRowDidDisappear()
}

extension SidebarRoom: RoomListItem {
    var title: String {
        room.displayName() ?? (isDirect ? "Unknown user" : "Unknown room")
    }

    var avatarUrl: String? {
        room.avatarUrl()
    }

    var info: (any Models.RoomInfo)? {
        roomInfo
    }

    var isFavourite: Bool {
        roomInfo?.isFavourite == true
    }

    var isDirect: Bool {
        roomInfo?.isDirect == true
    }

    var isSpace: Bool {
        room.isSpace()
    }

    var isMuted: Bool {
        RoomMuteState.isMuted(roomInfo?.cachedUserDefinedNotificationMode)
    }

    var isLowPriority: Bool {
        roomInfo?.isLowPriority == true
    }

    var isInvite: Bool {
        // Read for Observation only, as `LiveRoomScreen` does: the SDK sends
        // a room info update on a membership change.
        _ = roomInfo
        return room.membership() == .invited
    }
}

/// Maps the room's user-defined notification mode to the muted indicator.
/// Only an explicit `.mute` counts: mentions-only rooms still notify.
enum RoomMuteState {
    static func isMuted(_ mode: RoomNotificationMode?) -> Bool {
        mode == .mute
    }
}

/// One row of the iOS chat list (MATRIX-248): a room, or a merged chat.
///
/// The rows come from the shared chat list rule
/// (`MatrixClient.visibleChatList`, `ChatListMerging.visible`), so the
/// member rooms of a merged chat are one row, as on the Mac. MATRIX-280: a
/// merged row opens the merged chat, with the merged timeline of every
/// member room (`MergedChatScreen`).
///
/// MATRIX-278: a room carries the shared list's row model, so its avatar
/// follows the Mac's rule (`ChatListAvatarChoice`: the room avatar, the
/// DM's hero, the group's cluster, else initials). So do the preview, the
/// time, the unread state, and the inbox note ("Snoozed until …",
/// MATRIX-268) that the row shows (MATRIX-305). A merged chat carries its
/// present member rooms, whose rows load the cluster members.
enum RoomListChat<Item: RoomListItem>: Identifiable {
    case room(Item, row: ChatListRowModel? = nil)
    case merged(MergedChatListEntry, members: [Item] = [])

    /// The room ID, or the merged chat's ID: the chat that a tap opens. The
    /// navigation shell shows a merged chat's ID as the merged chat
    /// (`RoomListMergedChats`, MATRIX-280). The same as `model.id`.
    var id: String {
        switch self {
        case let .room(room, _): room.id
        case let .merged(merged, _): merged.id
        }
    }

    /// What the row or the tile draws (MATRIX-278, 305): the shared list's
    /// row, or for a room without one, a row from the item's name, avatar,
    /// direct flag, and mute.
    @MainActor var model: ChatListRowModel {
        switch self {
        case let .room(room, row):
            row ?? ChatListRowModel(
                id: room.id,
                title: room.title,
                avatarUrl: room.avatarUrl,
                isDirect: room.isDirect,
                unread: ChatListUnread(isMuted: room.isMuted)
            )
        case let .merged(merged, _):
            merged.row
        }
    }

    /// The rooms on screen while this row is (MATRIX-278): the room, or the
    /// merged chat's present members, as the Mac sidebar counts them.
    var rowRooms: [Item] {
        switch self {
        case let .room(room, _): [room]
        case let .merged(_, members): members
        }
    }

    /// A merged chat is a favourite when any present member is one.
    @MainActor var isFavourite: Bool {
        switch self {
        case let .room(room, _): room.isFavourite
        case let .merged(merged, _): merged.isFavourite
        }
    }

    @MainActor var isSpace: Bool {
        switch self {
        case let .room(room, _): room.isSpace
        case .merged: false
        }
    }

    /// An invite that the account did not answer (MATRIX-305). A merged
    /// chat is never one.
    @MainActor var isInvite: Bool {
        switch self {
        case let .room(room, _): room.isInvite
        case .merged: false
        }
    }
}

/// The iOS chat list's rows from the shared chat list (MATRIX-248).
enum RoomListChats {
    /// Each item of the shared list as a row: a plain room as its list
    /// item with its row model (inbox note and avatar), a merged chat with
    /// its present member items, in the items' order. A room that `rooms`
    /// does not hold is left out.
    ///
    /// - Parameters:
    ///   - items: the shared list, favourites first
    ///     (`VisibleChatList.ordered`).
    ///   - rooms: the list items the shared list came from.
    @MainActor
    static func make<Item: RoomListItem>(from items: [ChatListItem], rooms: [Item]) -> [RoomListChat<Item>] {
        let roomsByID = Dictionary(rooms.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return items.compactMap { item -> RoomListChat<Item>? in
            switch item {
            case let .room(entry):
                return roomsByID[entry.id].map { RoomListChat<Item>.room($0, row: entry.row) }
            case let .merged(merged):
                return RoomListChat<Item>.merged(merged, members: merged.memberRoomIds.compactMap { roomsByID[$0] })
            }
        }
    }
}
