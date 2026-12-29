import Foundation

public extension AnalyticsEvent {
    /// A command of the Mac menus and room context menu, or of the iOS chat
    /// list's swipe actions and long-press menu (MATRIX-330). Never a button
    /// title: a Go-menu item and Broadcast carry chat and label names.
    enum Command: String, CaseIterable, Sendable {
        // File menu.
        case newChat = "new_chat"
        case newGroup = "new_group"
        case newRoom = "new_room"
        case newWindow = "new_window"
        case newTab = "new_tab"
        case broadcast
        case archive
        case unarchive
        case mute
        case unmute
        // View menu.
        case textBigger = "text_bigger"
        case textNormal = "text_normal"
        case textSmaller = "text_smaller"
        // Help menu (MATRIX-331).
        case sendFeedback = "send_feedback"
        // Go menu.
        case quickOpen = "quick_open"
        case bookmarks
        case nextChat = "next_chat"
        case previousChat = "previous_chat"
        case nextUnreadChat = "next_unread_chat"
        case nextRailItem = "next_rail_item"
        case previousRailItem = "previous_rail_item"
        /// ⌘1…⌘9: one space or label of the rail.
        case railItem = "rail_item"
        // Room context menu and iOS chat actions.
        case openInNewWindow = "open_in_new_window"
        case markRead = "mark_read"
        case markUnread = "mark_unread"
        case favourite
        case unfavourite
        case lowPriority = "low_priority"
        case moveToInbox = "move_to_inbox"
        case snooze
        case wake
        case remind
        case cancelReminder = "cancel_reminder"
        case merge
        case editMergedChat = "edit_merged_chat"
        case unmerge
        case copyLink = "copy_link"
        case leave
        // Message actions of the Edit menu (`MessageAction`).
        case messageReply = "message_reply"
        case messageReplyInThread = "message_reply_in_thread"
        case messageReact = "message_react"
        case messageReactionPicker = "message_reaction_picker"
        case messageEdit = "message_edit"
        case messageForward = "message_forward"
        case messageEditHistory = "message_edit_history"
        case messageCopyText = "message_copy_text"
        case messageCopyLink = "message_copy_link"
        case messageOpenLink = "message_open_link"
        case messageCopyOriginalLink = "message_copy_original_link"
        case messagePin = "message_pin"
        case messageUnpin = "message_unpin"
        case messageBookmark = "message_bookmark"
        case messageRemoveBookmark = "message_remove_bookmark"
        case messageQuickLook = "message_quick_look"
        case messagePlayInline = "message_play_inline"
        case messageSaveToDownloads = "message_save_to_downloads"
        case messageDelete = "message_delete"
        case messageCopyMessages = "message_copy_messages"
    }
}

public extension AnalyticsEvent.Command {
    /// The command of a message action.
    init(_ action: MessageAction) {
        switch action {
        case .reply: self = .messageReply
        case .replyInThread: self = .messageReplyInThread
        case .toggleReaction: self = .messageReact
        case .openReactionPicker: self = .messageReactionPicker
        case .edit: self = .messageEdit
        case .forward: self = .messageForward
        case .showEditHistory: self = .messageEditHistory
        case .copyText: self = .messageCopyText
        case .copyLink: self = .messageCopyLink
        case .openOriginalLink: self = .messageOpenLink
        case .copyOriginalLink: self = .messageCopyOriginalLink
        case .pin: self = .messagePin
        case .unpin: self = .messageUnpin
        case .bookmark: self = .messageBookmark
        case .removeBookmark: self = .messageRemoveBookmark
        case .quickLook: self = .messageQuickLook
        case .playInline: self = .messagePlayInline
        case .saveToDownloads: self = .messageSaveToDownloads
        case .redact: self = .messageDelete
        case .copyMessages: self = .messageCopyMessages
        }
    }

    /// The command of an inbox menu action (MATRIX-206, MATRIX-207). Nil
    /// for "Custom…", which only opens the time sheet.
    init?(_ action: InboxMenuAction) {
        switch action {
        case .archive: self = .archive
        case .unarchive: self = .unarchive
        case .snooze: self = .snooze
        case .unsnooze: self = .wake
        case .remind: self = .remind
        case .cancelReminder: self = .cancelReminder
        case .pickDate: return nil
        }
    }
}

public extension AnalyticsEvent {
    /// The event of a notification response: `notification.open` for a
    /// click or a tap, else `notification.action`.
    static func notificationResponse(_ action: Models.NotificationAction, on target: NotificationTarget) -> AnalyticsEvent {
        switch action {
        case .open:
            .notificationOpen(roomID: AnalyticsID(target.roomId), kind: target.threadRoot == nil ? .message : .threadReply)
        case .reply:
            .notificationAction(action: .reply)
        case .markAsRead:
            .notificationAction(action: .markRead)
        case .remindInOneHour:
            .notificationAction(action: .remind)
        case .unfollowThread:
            .notificationAction(action: .unfollowThread)
        }
    }
}
