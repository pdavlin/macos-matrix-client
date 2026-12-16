import Models
import SwiftUI

/// What the user can do with a chat from the iOS chat list (MATRIX-305).
enum RoomListAction: Equatable {
    case markAsRead
    case markAsUnread
    case mute
    case unmute
    case favourite
    case unfavourite

    var title: LocalizedStringKey {
        switch self {
        case .markAsRead: "Mark as Read"
        case .markAsUnread: "Mark as Unread"
        case .mute: "Mute"
        case .unmute: "Unmute"
        case .favourite: "Favorite"
        case .unfavourite: "Unfavorite"
        }
    }

    var systemImage: String {
        switch self {
        case .markAsRead: "envelope.open"
        case .markAsUnread: "envelope.badge"
        case .mute: "bell.slash"
        case .unmute: "bell"
        case .favourite: "star"
        case .unfavourite: "star.slash"
        }
    }
}

/// An action and the rooms it changes.
struct RoomListActionRequest: Equatable {
    let action: RoomListAction
    let roomIDs: [String]
}

/// The actions of one chat, each for the chat's state now.
///
/// A merged chat acts on every member room of the merged chat, also the
/// ones the list does not hold, as on the Mac. Only Mark as Unread acts on
/// one room, the newest member: one flag makes the merged row unread.
struct RoomListChatActions: Equatable {
    /// Mark as Read for a chat with any unread state (a count, a mention,
    /// or the marked-unread flag), else Mark as Unread.
    let read: RoomListActionRequest
    let mute: RoomListActionRequest
    /// The chat is in Low Priority, so it is always muted (MATRIX-273) and
    /// Unmute is off. A merged chat is when every member is.
    let isUnmuteBlocked: Bool
    let favourite: RoomListActionRequest

    /// Nil for an invite: it has no read state, mute, or tag before the
    /// account joins.
    @MainActor
    init?(chat: RoomListChat<some RoomListItem>) {
        guard !chat.isInvite else { return nil }
        let roomIDs: [String]
        let newestRoomID: String
        let holdsEveryRoom: Bool
        switch chat {
        case let .room(room, _):
            roomIDs = [room.id]
            newestRoomID = room.id
            holdsEveryRoom = true
        case let .merged(merged, _):
            roomIDs = merged.merge.rooms
            newestRoomID = merged.newestRoomId
            // A member that the list does not hold is not in the priority
            // of the list: the two never show together.
            holdsEveryRoom = merged.memberRoomIds.count == merged.merge.rooms.count
        }
        let unread = chat.model.unread
        read = unread.isUnread
            ? RoomListActionRequest(action: .markAsRead, roomIDs: roomIDs)
            : RoomListActionRequest(action: .markAsUnread, roomIDs: [newestRoomID])
        // Unmute cannot end a mute that comes from a label (MATRIX-77), so
        // such a chat offers its own mute.
        let isMuted = unread.isMuted && !unread.isMutedByLabel
        mute = RoomListActionRequest(action: isMuted ? .unmute : .mute, roomIDs: roomIDs)
        isUnmuteBlocked = isMuted && holdsEveryRoom && chat.rowRooms.allSatisfy(\.isLowPriority)
        favourite = RoomListActionRequest(action: chat.isFavourite ? .unfavourite : .favourite, roomIDs: roomIDs)
    }
}

/// What the rows of the chat list ask of the session (MATRIX-305). The app
/// passes the client's calls (`RoomListChatService.live`), tests and
/// fixtures pass their own.
struct RoomListChatService {
    var perform: @MainActor (RoomListActionRequest) -> Void = { _ in }
    /// The people who type in the rooms now.
    var typingNames: @MainActor ([String]) -> [String] = { _ in [] }
    /// Watches who types in the rooms until the task ends.
    var watchTyping: @MainActor ([String]) async -> Void = { _ in }
}

/// The long-press menu of a row and of a tile: the swipe actions first, in
/// the swipe order, then the favourite.
struct RoomListChatMenu: View {
    let actions: RoomListChatActions
    let perform: @MainActor (RoomListActionRequest) -> Void

    var body: some View {
        RoomListActionButton(request: actions.read, perform: perform)
        // MATRIX-306: Archive and Snooze come here.
        RoomListActionButton(request: actions.mute, perform: perform)
            .disabled(actions.isUnmuteBlocked)
        Divider()
        RoomListActionButton(request: actions.favourite, perform: perform)
    }
}

struct RoomListActionButton: View {
    let request: RoomListActionRequest
    let perform: @MainActor (RoomListActionRequest) -> Void

    var body: some View {
        Button(request.action.title, systemImage: request.action.systemImage) {
            perform(request)
        }
    }
}

/// The swipe actions and the long-press menu of a row. VoiceOver gets the
/// swipe actions as custom actions from the list.
///
/// Swipe right: Mark as Read or Unread, also with a full swipe. Swipe left:
/// Mute or Unmute, with no full swipe: MATRIX-306 puts Archive at the edge,
/// and the full swipe is Archive's.
struct RoomListRowActions: ViewModifier {
    /// Nil: the row has no actions.
    let actions: RoomListChatActions?
    let perform: @MainActor (RoomListActionRequest) -> Void

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if let actions {
                    RoomListActionButton(request: actions.read, perform: perform)
                        .tint(.blue)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                // MATRIX-306: Archive, then Snooze, come before Mute.
                if let actions, !actions.isUnmuteBlocked {
                    RoomListActionButton(request: actions.mute, perform: perform)
                        .tint(.gray)
                }
            }
            .contextMenu {
                if let actions {
                    RoomListChatMenu(actions: actions, perform: perform)
                }
            }
    }
}
