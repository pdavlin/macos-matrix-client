import Foundation

/// MATRIX-287: what a tap on a notification opens in the iOS app.
///
/// The Mac opens the chat of a notification click through
/// `MergedChatSelection.notificationFocus`. The phone opens the same chat,
/// and for a message in a thread, also the thread, through the shell's
/// Matrix link path (`MatrixLinkEventFocus`, MATRIX-257).
public enum NotificationOpenRoute: Equatable, Sendable {
    /// Keep the tap: the app does not know the room yet, and the room list
    /// has not loaded. The app decides again when one of them changes.
    case wait
    /// Open this chat: the room, or the merged chat that holds the room.
    /// With a focus, the chat opens the thread of the message.
    case open(ChatSelection, focus: MatrixLinkEventFocus?)
    /// The account does not know the room, also after the room list
    /// loaded: the app stays on the room list.
    case roomList

    /// Decides what a tap on a notification for `target` opens.
    ///
    /// - A room that the account knows opens, when the merged chats are
    ///   read or the room list has loaded. A member room opens its merged
    ///   chat, as on the Mac.
    /// - A message in a thread opens the thread on its root, scrolled to the
    ///   message. The room timeline scrolls to the root. A message that is
    ///   the root itself opens only the chat.
    /// - A room that the account does not know waits for the room list, and
    ///   then gives `.roomList`.
    ///
    /// - Parameters:
    ///   - target: the notification's room, event, and thread root.
    ///   - knowsRoom: the SDK has the room (joined or invited).
    ///   - hasReadMergedChats: the merged chats are read from the store.
    ///   - isRoomListLoaded: the room list service has left its loading
    ///     states.
    ///   - document: the account's merged chats.
    public static func make(
        target: NotificationTarget,
        knowsRoom: Bool,
        hasReadMergedChats: Bool,
        isRoomListLoaded: Bool,
        document: MergedChatDocument
    ) -> NotificationOpenRoute {
        guard knowsRoom else {
            return isRoomListLoaded ? .roomList : .wait
        }
        // The merged chats are read before sync starts, so a loaded room
        // list also means that they are read, or that they cannot be read.
        guard hasReadMergedChats || isRoomListLoaded else { return .wait }
        let selection = MergedChatSelection.selection(showing: target.roomId, document: document)
        return .open(selection, focus: threadFocus(target))
    }

    /// The thread of the notified message, or nil for a message of the main
    /// timeline. A merged chat opens a member's thread too (MATRIX-280), so
    /// the focus does not depend on the merge.
    private static func threadFocus(_ target: NotificationTarget) -> MatrixLinkEventFocus? {
        guard let root = target.threadRoot, root != target.eventId else { return nil }
        return MatrixLinkEventFocus(roomId: target.roomId, eventId: target.eventId ?? root, threadRootId: root)
    }
}

/// MATRIX-287: the notification tap that waits for a scene of the iOS app
/// to open it. A tap that launched the app arrives before the session and
/// the room list exist, so the app model keeps it, as it keeps a `matrix:`
/// URI. A newer tap replaces an older one.
public struct NotificationOpenInbox: Equatable, Sendable {
    /// The tap that no scene opened yet.
    public private(set) var pending: NotificationTarget?

    public init() {}

    /// Keeps a tap on a notification for `target`.
    public mutating func receive(_ target: NotificationTarget) {
        pending = target
    }

    /// Decides the pending tap with `decide`. The tap stays while the
    /// decision is `.wait`, and goes for any other decision.
    ///
    /// - Returns: the decision, or nil when no tap is pending.
    public mutating func take(_ decide: (NotificationTarget) -> NotificationOpenRoute) -> NotificationOpenRoute? {
        guard let pending else { return nil }
        let route = decide(pending)
        if route != .wait {
            self.pending = nil
        }
        return route
    }
}
