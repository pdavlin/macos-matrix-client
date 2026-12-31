import Foundation

/// One usage event (MATRIX-330). Each case answers one question about how
/// the app is used; the comment on the case says which.
///
/// Content rule (Patrick, 2026-12-29: metadata only): no message bodies,
/// search text, display names, tokens or keys. A case takes IDs
/// (`AnalyticsID`), enumerated values, counts, lengths and timings, never a
/// `String`, so no call site can pass free text. `AnalyticsEventTests`
/// checks the rule.
///
/// Times are milliseconds unless the name says seconds. Nil encodes as
/// null: the value is not known.
public enum AnalyticsEvent: Equatable, Sendable {
    /// How slow is start? `cold`: the process started for this launch.
    case appLaunch(cold: Bool, msToChatList: Int?)
    /// When do sessions start? `backgroundMs`: the time in the background
    /// before, or nil at the first foreground of the process.
    case appForeground(backgroundMs: Int?)
    /// How long are sessions?
    case appBackground(activeMs: Int)
    /// How often is sync down or slow?
    case syncState(state: SyncState, previous: SyncState?, msInPrevious: Int?)
    /// How do rooms get opened, and how slow is it? `unread` and `mentions`
    /// are the counts when the room opened. `msToFirstRows` is nil when the
    /// room closed before its first rows, and for `resume`. `visitID` joins
    /// the segments of one visit that the iOS background split.
    case roomOpen(
        roomID: AnalyticsID,
        visitID: UUID,
        source: RoomOpenSource,
        network: ChatListNetwork?,
        unread: Int,
        mentions: Int,
        msToFirstRows: Int?
    )
    /// Which rooms get read and left with no reply? `dwellMs` is the time
    /// on screen while the app was active.
    case roomClose(roomID: AnalyticsID, visitID: UUID, dwellMs: Int, sent: Int, backPages: Int)
    /// What gets sent, and how slow is the server? `length` is the text's
    /// character count, nil for media and reactions. `msToAck` is nil when
    /// the app cannot see the acknowledgement.
    case messageSend(roomID: AnalyticsID, kind: MessageKind, length: Int?, msToAck: Int?)
    /// What fails, and how often?
    case messageSendFailed(roomID: AnalyticsID, kind: MessageKind, reason: AnalyticsErrorCode)
    /// How often is a send a mistake? Nil when the message's time is not
    /// known.
    case messageEditOwn(roomID: AnalyticsID, secondsSinceSend: Int?)
    /// How often is a send a mistake?
    case messageRedactOwn(roomID: AnalyticsID, secondsSinceSend: Int?)
    /// Is history slow?
    case timelineBackPaginate(roomID: AnalyticsID, ms: Int, result: PaginateResult)
    /// Does Mark as Read work as expected (MATRIX-326)?
    case readMark(roomID: AnalyticsID, action: ReadAction, source: ReadSource)
    /// Is search useful? The query's length only, never its text. `ms` is
    /// the search call for `room_search`, and the time from the open to the
    /// first pick or the close for `quick_switcher`.
    case searchRun(surface: SearchSurface, queryLength: Int, results: Int, ms: Int)
    /// Is search useful? The position of the opened result, from 0.
    case searchOpenResult(index: Int)
    /// Which commands get used, and how?
    case commandInvoke(command: Command, via: CommandVia)
    /// Which notifications get opened?
    case notificationOpen(roomID: AnalyticsID, kind: NotificationKind)
    /// Which notification actions get used?
    case notificationAction(action: NotificationAction)
    /// What fails? The story names this `error`; the ingest API needs a dot
    /// in each name, so it is `app.error`.
    case error(area: ErrorArea, code: AnalyticsErrorCode)
    /// How often does the user send feedback, and with what (MATRIX-331)?
    /// `length` is the text's count of Unicode code points, never the
    /// text. The server took the feedback (201 or 202).
    case feedbackSent(hasScreenshot: Bool, length: Int)
    /// Do fetched link previews work, and how often does the cache save a
    /// fetch (MATRIX-341)? One event for each fetch that ends, and one for
    /// each link that a session shows from the disk cache. Never a URL or
    /// a host.
    case linkPreviewFetch(result: LinkPreviewResult)
}

// MARK: - Enumerated props

public extension AnalyticsEvent {
    /// The end of a link preview fetch (MATRIX-341): a card (`ok`), a page
    /// with nothing for a card, a failed read, or an answer from the disk
    /// cache with no fetch.
    enum LinkPreviewResult: String, CaseIterable, Sendable {
        case ok
        case noMetadata = "no_metadata"
        case error
        case cacheHit = "cache_hit"
    }

    /// The sync service state (`SyncServiceState`).
    enum SyncState: String, CaseIterable, Sendable {
        case idle, running, terminated, error, offline
    }

    /// How a room got opened.
    enum RoomOpenSource: String, CaseIterable, Sendable {
        /// A click, an arrow key or Return in the chat list, or a tap in the
        /// iOS list.
        case sidebar
        case quickSwitcher = "quick_switcher"
        case notification
        case search
        /// A member room of a merged chat that opened.
        case merged
        /// A Matrix link.
        case deepLink = "deep_link"
        /// A Go-menu shortcut (⌘], ⌘[, ⌘U).
        case shortcut
        /// The next chat after Archive, Snooze or Mark as Read on the open
        /// chat (MATRIX-222).
        case inboxFlow = "inbox_flow"
        /// The chat of a new chat or a new room.
        case newChat = "new_chat"
        /// The window or the app restored the chat at launch.
        case restore
        /// iOS: the app came back from the background with the room open,
        /// after the background closed the visit's segment.
        case resume
        /// A single-room window.
        case window
        case other
    }

    enum MessageKind: String, CaseIterable, Sendable {
        case text, reply, edit, reaction, media
        case threadReply = "thread_reply"
        case sendLater = "send_later"
    }

    enum PaginateResult: String, CaseIterable, Sendable {
        case ok, error, end
    }

    enum ReadAction: String, CaseIterable, Sendable {
        case read, unread
    }

    /// The search of a `search.run`.
    enum SearchSurface: String, CaseIterable, Sendable {
        /// The Mac's room directory search in the inspector.
        case roomSearch = "room_search"
        /// The Mac's ⌘K switcher.
        case quickSwitcher = "quick_switcher"
    }

    /// Where a `read.mark` came from. The Mac has no Mark as Read
    /// shortcut, so no `shortcut` source exists.
    enum ReadSource: String, CaseIterable, Sendable {
        case menu, open, notification, swipe
        /// A rail entry's "Mark as Read" (MATRIX-321).
        case rail
    }

    enum CommandVia: String, CaseIterable, Sendable {
        case menu, shortcut, toolbar, swipe
        case contextMenu = "context_menu"
    }

    enum NotificationKind: String, CaseIterable, Sendable {
        case message
        case threadReply = "thread_reply"
        case invite
        case other
    }

    enum NotificationAction: String, CaseIterable, Sendable {
        case reply
        case markRead = "mark_read"
        case remind
        case unfollowThread = "unfollow_thread"
    }

    /// The part of the app where a failure occurred.
    enum ErrorArea: String, CaseIterable, Sendable {
        /// An event that did not decrypt. The code is the SDK's cause.
        case decryption
        case media
        case sync
        case timeline
        case room
        case send
        case session
    }
}
