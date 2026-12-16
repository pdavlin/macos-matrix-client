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
    /// loaded: the app goes to the room list. MATRIX-298: the room opens
    /// there if sync brings it soon.
    case roomList

    /// Decides what a tap on a notification for `target` opens.
    ///
    /// - A room that the account knows opens, when the merged chats are
    ///   read or the room list has loaded. A member room opens its merged
    ///   chat, as on the Mac.
    /// - A message in a thread opens the thread on its root, scrolled to the
    ///   message. The room timeline scrolls to the root. A message that is
    ///   the root itself opens only the chat.
    /// - MATRIX-298: while a thread of that chat is on screen, such a
    ///   message opens the chat at the message, which closes the thread. A
    ///   tap would otherwise show no change.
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
    ///   - screen: what the scene shows now.
    public static func make(
        target: NotificationTarget,
        knowsRoom: Bool,
        hasReadMergedChats: Bool,
        isRoomListLoaded: Bool,
        document: MergedChatDocument,
        screen: ForegroundScreen = .chatList
    ) -> NotificationOpenRoute {
        guard knowsRoom else {
            return isRoomListLoaded ? .roomList : .wait
        }
        // The merged chats are read before sync starts, so a loaded room
        // list also means that they are read, or that they cannot be read.
        guard hasReadMergedChats || isRoomListLoaded else { return .wait }
        let selection = MergedChatSelection.selection(showing: target.roomId, document: document)
        let focus = threadFocus(target) ?? focusOutOfThread(target, opening: selection, screen: screen, document: document)
        return .open(selection, focus: focus)
    }

    /// MATRIX-298: the notified message itself, when `screen` is a thread of
    /// the chat that opens. Else nil.
    private static func focusOutOfThread(
        _ target: NotificationTarget,
        opening chat: ChatSelection,
        screen: ForegroundScreen,
        document: MergedChatDocument
    ) -> MatrixLinkEventFocus? {
        guard case let .thread(roomId, _) = screen, let eventId = target.eventId,
              MergedChatSelection.selection(showing: roomId, document: document) == chat
        else { return nil }
        return MatrixLinkEventFocus(roomId: target.roomId, eventId: eventId)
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
///
/// MATRIX-298: a tap that the app can decide at once acts at once. A tap
/// that it decides later acts only while the chat list is on screen, and else
/// goes: the user may write in a chat by then, and iOS keeps no drafts.
public struct NotificationOpenInbox: Equatable, Sendable {
    private enum TapState {
        case new
        /// The decision was `.wait`.
        case undecided
        /// The decision was `.roomList`, and the list is not on screen yet:
        /// Settings closes, for example.
        case goesToList
        /// The tap waits on the list for sync to bring its room.
        case waitsOnList
    }

    /// One tap. Two taps on one notification are two taps.
    private struct Tap: Equatable {
        let id = UUID()
        let target: NotificationTarget
        var state = TapState.new
    }

    private var tap: Tap?

    /// How long the tap waits for its room (MATRIX-298).
    public static let roomWait = Duration.seconds(30)

    public init() {}

    /// The tap that no scene opened yet.
    public var pending: NotificationTarget? {
        tap?.target
    }

    /// The identity of the pending tap.
    public var tapID: UUID? {
        tap?.id
    }

    /// The identity of a tap whose room the account does not know yet, after
    /// the app went to the room list. Else nil.
    public var roomWaitID: UUID? {
        guard let tap, tap.state == .goesToList || tap.state == .waitsOnList else { return nil }
        return tap.id
    }

    /// Keeps a tap on a notification for `target`.
    public mutating func receive(_ target: NotificationTarget) {
        tap = Tap(target: target)
    }

    /// Takes the pending tap away.
    public mutating func drop() {
        tap = nil
    }

    /// The wait of tap `id` for its room was too long. A newer tap stays.
    public mutating func endRoomWait(of id: UUID) {
        if roomWaitID == id { tap = nil }
    }

    /// Whether the app is on its way to the list for the pending tap.
    var goesToList: Bool {
        tap?.state == .goesToList
    }

    /// The list came on screen.
    mutating func reachedList() {
        if goesToList { tap?.state = .waitsOnList }
    }

    /// Decides the pending tap with `decide`. The tap goes when its chat
    /// opens. It stays while the decision is `.wait` or `.roomList`.
    ///
    /// - Parameter isListOnScreen: the user sees the chat list, with no
    ///   search and no drawer.
    /// - Returns: what to do now, or nil for nothing. `.roomList` comes one
    ///   time for a tap, so that the app goes to the list one time.
    public mutating func take(
        isListOnScreen: Bool,
        _ decide: (NotificationTarget) -> NotificationOpenRoute
    ) -> NotificationOpenRoute? {
        guard let tap else { return nil }
        if isListOnScreen { reachedList() }
        let route = decide(tap.target)
        if route == .wait {
            if tap.state == .new { self.tap?.state = .undecided }
            return .wait
        }
        if tap.state != .new, !isListOnScreen {
            if !goesToList { drop() }
            return nil
        }
        if case .open = route {
            drop()
            return route
        }
        guard roomWaitID == nil else { return nil }
        self.tap?.state = isListOnScreen ? .waitsOnList : .goesToList
        return route
    }
}
