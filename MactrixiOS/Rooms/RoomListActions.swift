import Models
import SwiftUI

/// What the user can do with a chat from the iOS chat list (MATRIX-305).
enum RoomListAction: Equatable {
    /// Archive, Snooze, and their ends (MATRIX-306).
    case inbox(InboxMenuAction)
    case markAsRead
    case markAsUnread
    case mute
    case unmute
    case favourite
    case unfavourite

    var title: LocalizedStringKey {
        switch self {
        case .inbox(.archive): "Archive"
        case .inbox(.unarchive): "Unarchive"
        case .inbox(.unsnooze): "Wake"
        case .inbox: "Snooze"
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
        case .inbox(.archive): "archivebox"
        case .inbox(.unarchive): "tray.and.arrow.up"
        case .inbox(.unsnooze): "sun.max"
        case .inbox: "moon.zzz"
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
    ///
    /// - Parameter reason: the sentences after it, when the app knows why.
    func failure(chat name: String, because reason: String? = nil) -> InboxNotice {
        let words = switch self {
        case let .inbox(action): action.words(chat: name)
        case .markAsRead: "mark \(name) as read"
        case .markAsUnread: "mark \(name) as unread"
        case .mute: "mute \(name)"
        case .unmute: "unmute \(name)"
        case .favourite: "add \(name) to Favorites"
        case .unfavourite: "remove \(name) from Favorites"
        }
        return .failed(words, because: reason)
    }
}

/// An action and the rooms it changes.
struct RoomListActionRequest: Equatable {
    let action: RoomListAction
    let roomIDs: [String]
    /// How the user asked, for `command.invoke` and `read.mark`
    /// (MATRIX-330). Nil: no event.
    var via: AnalyticsEvent.CommandVia?
}

extension RoomListAction {
    /// The command of `command.invoke` (MATRIX-330). Nil for "Custom…".
    var analyticsCommand: AnalyticsEvent.Command? {
        switch self {
        case let .inbox(action): AnalyticsEvent.Command(action)
        case .markAsRead: .markRead
        case .markAsUnread: .markUnread
        case .mute: .mute
        case .unmute: .unmute
        case .favourite: .favourite
        case .unfavourite: .unfavourite
        }
    }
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
    /// Archive, or Unarchive on the Archived list.
    let archive: RoomListActionRequest
    /// Wake on the Snoozed list. The other lists offer Snooze in its place.
    let wake: RoomListActionRequest?
    let mute: RoomListActionRequest
    /// The chat is in Low Priority, so it is always muted (MATRIX-273) and
    /// Unmute is off. A merged chat is when every member is.
    let isUnmuteBlocked: Bool
    let favourite: RoomListActionRequest

    /// An invite has no actions: it has no read state, mute, or tag before
    /// the account joins. The list does not make them for it.
    ///
    /// - Parameters:
    ///   - placement: the list that shows the chat.
    ///   - isOpen: the chat is open beside the list.
    ///   - isLowPriority: whether every one of a merged chat's rooms is in
    ///     Low Priority (`MatrixClient.isLowPriority(roomIds:)`, the Mac's
    ///     rule). The list can lack a member.
    @MainActor
    init(
        chat: RoomListChat<some RoomListItem>,
        placement: InboxPlacement = .inbox,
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
        archive = RoomListActionRequest(action: .inbox(placement == .archived ? .unarchive : .archive), roomIDs: roomIDs)
        wake = placement == .snoozed ? RoomListActionRequest(action: .inbox(.unsnooze), roomIDs: roomIDs) : nil
        // Unmute cannot end a mute that comes from a label (MATRIX-77), so
        // such a chat offers its own mute.
        let isMuted = unread.isMuted && !unread.isMutedByLabel
        mute = RoomListActionRequest(action: isMuted ? .unmute : .mute, roomIDs: roomIDs)
        isUnmuteBlocked = isMuted && isLowPriority(roomIDs)
        favourite = RoomListActionRequest(action: chat.isFavourite ? .unfavourite : .favourite, roomIDs: roomIDs)
    }

    /// Snooze until `date`.
    func snooze(until date: Date) -> RoomListActionRequest {
        RoomListActionRequest(action: .inbox(.snooze(until: date)), roomIDs: archive.roomIDs)
    }
}

/// What the rows of the chat list ask of the session (MATRIX-305). The app
/// passes the client's calls (`RoomListChatService.live`), tests and
/// fixtures pass their own.
struct RoomListChatService {
    /// Runs the action for the chat with the name. Returns the note with
    /// Undo, the message of a failure, or nil when there is nothing to tell.
    var perform: @MainActor (RoomListActionRequest, String) async -> InboxNotice? = { _, _ in nil }
    /// Puts back the states of a note. Returns the message of a failure.
    var undo: @MainActor (InboxUndo) async -> InboxNotice? = { _ in nil }
    /// Whether every one of the rooms is in Low Priority.
    var isLowPriority: @MainActor ([String]) -> Bool = { _ in false }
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
        if let read = actions.read {
            RoomListActionButton(request: read, perform: perform)
        }
        if let wake = actions.wake {
            RoomListActionButton(request: wake, perform: perform)
        }
        RoomListActionButton(request: actions.archive, perform: perform)
        if actions.wake == nil {
            Menu("Snooze", systemImage: "moon.zzz") {
                RoomListSnoozeChoices(actions: actions, perform: perform)
            }
        }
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

/// The time choices of Snooze, the same as on the Mac (MATRIX-207). The time
/// counts from the tap: the menu can be older.
struct RoomListSnoozeChoices: View {
    let actions: RoomListChatActions
    let perform: @MainActor (RoomListActionRequest) -> Void

    var body: some View {
        ForEach(InboxTimeChoice.allCases.filter { $0.date(now: .now) != nil }) { choice in
            Button(choice.snoozeTitle) {
                guard let date = choice.date(now: .now) else { return }
                perform(actions.snooze(until: date))
            }
        }
    }
}

/// The time choices as a dialog, for the Snooze button of a swipe and for
/// VoiceOver. A swipe action cannot open a menu.
struct RoomListSnoozeDialog: ViewModifier {
    let chatName: String
    /// Nil: the chat has no actions.
    let actions: RoomListChatActions?
    @Binding var isPresented: Bool
    let perform: @MainActor (RoomListActionRequest) -> Void

    func body(content: Content) -> some View {
        content.confirmationDialog("Snooze \(chatName)", isPresented: $isPresented, titleVisibility: .visible) {
            if let actions {
                RoomListSnoozeChoices(actions: actions, perform: perform)
            }
        }
    }
}

/// The actions of the trailing swipe in the order from the screen edge, as
/// buttons. VoiceOver reads them as custom actions.
struct RoomListTrailingActions: View {
    let actions: RoomListChatActions
    let perform: @MainActor (RoomListActionRequest) -> Void
    let snooze: @MainActor () -> Void

    var body: some View {
        if let wake = actions.wake {
            RoomListActionButton(request: wake, perform: perform)
                .tint(.orange)
        }
        RoomListActionButton(request: actions.archive, perform: perform)
            .tint(.indigo)
        if actions.wake == nil {
            Button("Snooze", systemImage: "moon.zzz", action: snooze)
                .tint(.orange)
        }
        if !actions.isUnmuteBlocked {
            RoomListActionButton(request: actions.mute, perform: perform)
                .tint(.gray)
        }
    }
}

/// The swipe actions and the long-press menu of a row. VoiceOver gets the
/// swipe actions as custom actions from the list.
///
/// Swipe right: Mark as Read or Unread, also with a full swipe. Swipe left:
/// Archive, Snooze, and Mute (MATRIX-306). A full swipe archives. On the
/// Archived list it unarchives, and on the Snoozed list it wakes the chat.
struct RoomListRowActions: ViewModifier {
    let chatName: String
    /// Nil: the row has no actions.
    let actions: RoomListChatActions?
    let perform: @MainActor (RoomListActionRequest) -> Void

    @State private var showsSnooze = false

    func body(content: Content) -> some View {
        content
            .swipeActions(edge: .leading, allowsFullSwipe: true) {
                if let read = actions?.read {
                    RoomListActionButton(request: read, perform: swiped)
                        .tint(.blue)
                }
            }
            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                if let actions {
                    RoomListTrailingActions(actions: actions, perform: swiped) { showsSnooze = true }
                }
            }
            .contextMenu {
                if let actions {
                    RoomListChatMenu(actions: actions, perform: chosenInMenu)
                }
            }
            // The Snooze button of a swipe opens the dialog.
            .modifier(RoomListSnoozeDialog(chatName: chatName, actions: actions, isPresented: $showsSnooze, perform: swiped))
    }

    private func swiped(_ request: RoomListActionRequest) {
        run(request, via: .swipe)
    }

    private func chosenInMenu(_ request: RoomListActionRequest) {
        run(request, via: .contextMenu)
    }

    /// MATRIX-330: `command.invoke`, and the way for `read.mark`.
    private func run(_ request: RoomListActionRequest, via: AnalyticsEvent.CommandVia) {
        if let command = request.action.analyticsCommand {
            AnalyticsRecorder.shared.record(.commandInvoke(command: command, via: via))
        }
        var request = request
        request.via = via
        perform(request)
    }
}
