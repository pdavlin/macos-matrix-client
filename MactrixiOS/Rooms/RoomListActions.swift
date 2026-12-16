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

extension RoomListAction {
    /// The list's message when the action failed for the chat, or for a
    /// member of the merged chat.
    func failureText(chat name: String) -> LocalizedStringResource {
        switch self {
        case .markAsRead: "Could not mark \(name) as read"
        case .markAsUnread: "Could not mark \(name) as unread"
        case .mute: "Could not mute \(name)"
        case .unmute: "Could not unmute \(name)"
        case .favourite: "Could not add \(name) to Favorites"
        case .unfavourite: "Could not remove \(name) from Favorites"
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
    /// or the marked-unread flag), else Mark as Unread. Nil for a read chat
    /// that is open beside the list (iPad): an open chat is read.
    let read: RoomListActionRequest?
    let mute: RoomListActionRequest
    /// The chat is in Low Priority, so it is always muted (MATRIX-273) and
    /// Unmute is off. A merged chat is when every member is.
    let isUnmuteBlocked: Bool
    let favourite: RoomListActionRequest

    /// An invite has no actions: it has no read state, mute, or tag before
    /// the account joins. The list does not make them for it.
    ///
    /// - Parameters:
    ///   - isOpen: the chat is open beside the list.
    ///   - isLowPriority: whether every one of a merged chat's rooms is in
    ///     Low Priority (`MatrixClient.isLowPriority(roomIds:)`, the Mac's
    ///     rule). The list can lack a member.
    @MainActor
    init(
        chat: RoomListChat<some RoomListItem>,
        isOpen: Bool = false,
        isLowPriority: @MainActor ([String]) -> Bool
    ) {
        let roomIDs: [String]
        let newestRoomID: String
        switch chat {
        case let .room(room, _):
            roomIDs = [room.id]
            newestRoomID = room.id
        case let .merged(merged, _):
            roomIDs = merged.merge.rooms
            newestRoomID = merged.newestRoomId
        }
        let unread = chat.model.unread
        if unread.isUnread {
            read = RoomListActionRequest(action: .markAsRead, roomIDs: roomIDs)
        } else {
            read = isOpen ? nil : RoomListActionRequest(action: .markAsUnread, roomIDs: [newestRoomID])
        }
        // Unmute cannot end a mute that comes from a label (MATRIX-77), so
        // such a chat offers its own mute.
        let isMuted = unread.isMuted && !unread.isMutedByLabel
        mute = RoomListActionRequest(action: isMuted ? .unmute : .mute, roomIDs: roomIDs)
        isUnmuteBlocked = isMuted && isLowPriority(roomIDs)
        favourite = RoomListActionRequest(action: chat.isFavourite ? .unfavourite : .favourite, roomIDs: roomIDs)
    }
}

/// What the rows of the chat list ask of the session (MATRIX-305). The app
/// passes the client's calls (`RoomListChatService.live`), tests and
/// fixtures pass their own.
struct RoomListChatService {
    /// Runs the action and returns the rooms that failed.
    var perform: @MainActor (RoomListActionRequest) async -> [String] = { _ in [] }
    /// Whether every one of the rooms is in Low Priority.
    var isLowPriority: @MainActor ([String]) -> Bool = { _ in false }
    /// The people who type in the rooms now.
    var typingNames: @MainActor ([String]) -> [String] = { _ in [] }
    /// Watches who types in the rooms until the task ends.
    var watchTyping: @MainActor ([String]) async -> Void = { _ in }
}

/// Runs the list's actions, and holds what the list tells about them
/// (MATRIX-305): a light haptic when the chat changed, and the error haptic
/// and a message when it did not. With no network an action fails at once. A
/// merged chat with one failed member shows the message too: the chat did
/// not change as the user asked.
@MainActor @Observable
final class RoomListActionRunner {
    /// The end of one action. Each end is a new value, also for the same
    /// action.
    struct Outcome: Equatable {
        let number: Int
        let hasFailed: Bool
    }

    private(set) var outcome: Outcome?
    /// The message. It goes after some seconds, and after the next action
    /// that works.
    private(set) var failure: LocalizedStringResource?

    /// Waits while the message shows.
    private let wait: @MainActor () async -> Void
    @ObservationIgnored private(set) var messageTask: Task<Void, Never>?

    /// The default wait is the in-app banner's: longer with VoiceOver.
    init(wait: @escaping @MainActor () async -> Void = {
        try? await Task.sleep(for: InAppMessageTiming.duration(voiceOver: UIAccessibility.isVoiceOverRunning))
    }) {
        self.wait = wait
    }

    /// - Parameter name: the chat's name, for the message.
    func perform(_ request: RoomListActionRequest, chat name: String, service: RoomListChatService) async {
        let failed = await service.perform(request)
        outcome = Outcome(number: (outcome?.number ?? 0) + 1, hasFailed: !failed.isEmpty)
        messageTask?.cancel()
        if failed.isEmpty {
            failure = nil
        } else {
            show(request.action.failureText(chat: name))
        }
    }

    private func show(_ text: LocalizedStringResource) {
        failure = text
        AccessibilityNotification.Announcement(String(localized: text)).post()
        messageTask = Task {
            await wait()
            guard !Task.isCancelled else { return }
            failure = nil
        }
    }
}

/// The long-press menu of a row and of a tile: the swipe actions first, in
/// the swipe order, then the favourite.
struct RoomListChatMenu: View {
    let actions: RoomListChatActions
    let perform: @MainActor (RoomListActionRequest) -> Void

    var body: some View {
        if let read = actions.read {
            RoomListActionButton(request: read, perform: perform)
        }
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
                if let read = actions?.read {
                    RoomListActionButton(request: read, perform: perform)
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
