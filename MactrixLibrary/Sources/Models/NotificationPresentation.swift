import Foundation

/// Whether a notification shows while Mactrix is running (MATRIX-215).
///
/// macOS asks the notification center's delegate
/// (`userNotificationCenter(_:willPresent:)`) what to show when a
/// notification arrives while the app is active. Without an answer macOS
/// shows nothing. This is the pure rule behind that answer, kept out of
/// `MatrixNotifications` so it is unit tested without
/// `UNUserNotificationCenter`.
public enum NotificationPresentation {
    /// Decides whether a notification shows as a banner, in Notification
    /// Center, and with its sound, or does not show at all.
    ///
    /// A message notification does not show when the app is active and the
    /// key window shows its chat: the message is already on screen. The key
    /// window shows the chat when it selects the room, or the merged chat
    /// that holds the room (MATRIX-141). Every other notification shows.
    ///
    /// A snooze end or a reminder (MATRIX-207) always shows: the user asked
    /// for it, and a notification that does not show is not kept.
    ///
    /// - Parameters:
    ///   - roomId: the notification's room, or nil when it has none.
    ///   - isReminder: the notification is a snooze end or a reminder, not a
    ///     message.
    ///   - appIsActive: Mactrix is the active app.
    ///   - keyWindowSelection: what the key window selects, or nil when no
    ///     Mactrix window is key or it selects no chat.
    ///   - document: the account's merged chats.
    /// - Returns: true to show the notification, false to drop it.
    public static func shows(
        roomId: String?,
        isReminder: Bool,
        appIsActive: Bool,
        keyWindowSelection: ChatSelection?,
        document: MergedChatDocument
    ) -> Bool {
        guard appIsActive, let keyWindowSelection else { return true }
        return shows(roomId: roomId, isReminder: isReminder, openChats: [keyWindowSelection], document: document)
    }

    /// A message notification does not show when an open chat shows its
    /// room, or the merged chat that holds the room.
    private static func shows(
        roomId: String?,
        isReminder: Bool,
        openChats: Set<ChatSelection>,
        document: MergedChatDocument
    ) -> Bool {
        guard !isReminder, let roomId else { return true }
        if openChats.contains(.room(roomId)) {
            return false
        }
        if let merge = document.merge(containing: roomId), openChats.contains(.merged(merge.id)) {
            return false
        }
        return true
    }
}

/// A push that arrives while the iOS app is in the foreground (MATRIX-298).
public struct ForegroundPush: Equatable, Sendable {
    /// The pushed message, or nil when the push names no room.
    public var target: NotificationTarget?
    /// A snooze end or a reminder (MATRIX-207), not a message.
    public var isReminder: Bool
    /// A message of a Low Priority or label-muted chat (MATRIX-284).
    public var isQuiet: Bool

    public init(target: NotificationTarget?, isReminder: Bool = false, isQuiet: Bool = false) {
        self.target = target
        self.isReminder = isReminder
        self.isQuiet = isQuiet
    }
}

/// What a scene of the iOS app shows (MATRIX-298).
public enum ForegroundScreen: Equatable, Sendable {
    /// The chat list, with no chat open.
    case chatList
    /// A room or a merged chat.
    case chat(ChatSelection)
    /// A thread of a room, over its chat.
    case thread(roomId: String, rootEventId: String)
    case settings
}

/// What the system does with a push while the iOS app is in the foreground
/// (MATRIX-298).
public enum ForegroundPushPresentation: Equatable, Sendable {
    /// The system's banner, with Notification Center and the sound.
    case system
    /// Notification Center only.
    case systemListOnly
    /// Nothing: each active scene decides (`InAppMessageCenter.show`).
    case app
}

/// MATRIX-298: the iOS rules. They amend MATRIX-284, where the system showed
/// each push that was not for an open chat.
public extension NotificationPresentation {
    /// Decides what the system does with `push`.
    ///
    /// The app takes a message push over when a scene is active. A snooze
    /// end, a reminder, and a push that names no room stay with the system.
    ///
    /// With no active scene (the app is behind Notification Center, a
    /// system alert, or the app switcher) no in-app banner would be seen, so
    /// the system shows the push, except for a chat on screen.
    ///
    /// - Parameters:
    ///   - activeScreens: the screen of each active scene.
    ///   - inactiveScreens: the screen of each scene that is in the
    ///     foreground and not active.
    ///   - document: the account's merged chats.
    static func foreground(
        _ push: ForegroundPush,
        activeScreens: [ForegroundScreen],
        inactiveScreens: [ForegroundScreen],
        document: MergedChatDocument
    ) -> ForegroundPushPresentation {
        guard let target = push.target, !push.isReminder else { return .system }
        guard activeScreens.isEmpty else { return .app }
        if inactiveScreens.contains(where: { isOnScreen(target, $0, document: document) }) {
            return .app
        }
        return push.isQuiet ? .systemListOnly : .system
    }

    /// Whether the chat list shows a message of `roomId` without a banner:
    /// its row, or the row of its merged chat, is in the list. Another
    /// filter, space, or label, an archived or snoozed chat, and a list that
    /// has not loaded do not have the row.
    ///
    /// - Parameters:
    ///   - rowIds: the IDs of the list's chats (`VisibleChatList`): rooms
    ///     and merged chats.
    ///   - showsSearchResults: search results are in place of the rows. A
    ///     result shows a name and no unread mark, so it is no sign of a new
    ///     message.
    ///   - document: the account's merged chats.
    static func listShows(roomId: String, rowIds: Set<String>, showsSearchResults: Bool, document: MergedChatDocument) -> Bool {
        guard !showsSearchResults else { return false }
        return rowIds.contains(roomId)
            || rowIds.contains(MergedChatSelection.selection(showing: roomId, document: document).itemId)
    }

    /// Whether `screen` is where the message arrives: its chat, also for a
    /// message in a thread of that chat, or its own thread. A thread hides
    /// the rest of its chat, so another message of the chat is not on
    /// screen there. The chat list has its own rule (`listShows`).
    static func isOnScreen(_ target: NotificationTarget, _ screen: ForegroundScreen, document: MergedChatDocument) -> Bool {
        switch screen {
        case .chatList, .settings:
            false
        case let .chat(chat):
            !shows(roomId: target.roomId, isReminder: false, openChats: [chat], document: document)
        case let .thread(roomId, rootEventId):
            target.roomId == roomId && target.threadRoot == rootEventId
        }
    }
}

/// Whether macOS lets Mactrix post notifications (MATRIX-215), as Settings >
/// Notifications shows it.
public enum NotificationPermission: Equatable, Sendable {
    /// Not known yet: the permission was not read, or Mactrix has not asked.
    case unknown
    /// macOS shows Mactrix's notifications.
    case allowed
    /// macOS refuses Mactrix's notifications: the user turned them off in
    /// System Settings, or the authorization request failed.
    case blocked

    /// System Settings > Notifications. Settings > Notifications opens it
    /// when macOS blocks notifications.
    public static let systemSettingsURL = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
}
