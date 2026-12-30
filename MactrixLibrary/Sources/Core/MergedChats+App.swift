import Foundation
import MatrixRustSDK
import Models
import OSLog

// MATRIX-141 Phase B: the app's merged-chat actions.
//
// Presentation only (contract §11, 2026-11-10): the merged chats live in the
// account-data document, and every room action below is the normal per-room
// SDK call, made once for each member room.

/// How a write of the merged chats ended, for the Merge Chats sheet.
public enum MergedChatWriteOutcome: Equatable, Sendable {
    /// The document now holds the change.
    case saved
    /// The stored document is unreadable or from a newer version of the app,
    /// so this build does not write it (`MergedChatsModel.isEditable`).
    case notEditable
    /// The write did not land: the SDK call failed. The model logged why.
    case failed
}

public extension MergedChatsModel {
    /// Writes the Merge Chats sheet's draft as the merged chat `id` and waits
    /// for the write.
    ///
    /// - Parameters:
    ///   - draft: the sheet's draft.
    ///   - id: a new UUID string for a new merged chat, the existing ID when
    ///     editing.
    /// - Returns: `.saved` when the document holds the draft afterwards.
    func save(_ draft: MergedChatDraft, as id: String) async -> MergedChatWriteOutcome {
        guard isEditable else { return .notEditable }
        await mutate { $0.apply(draft, to: id) }.value
        if document.holds(draft, as: id) {
            return .saved
        }
        return isEditable ? .failed : .notEditable
    }

    /// Removes the merged chat `id` and waits for the write. Its rooms show
    /// as normal chats again.
    ///
    /// - Returns: `.saved` when the document no longer holds the merged chat.
    func unmerge(_ id: String) async -> MergedChatWriteOutcome {
        guard isEditable else { return .notEditable }
        await mutate { $0.unmerge(id) }.value
        if document.merge(id: id) == nil {
            return .saved
        }
        return isEditable ? .failed : .notEditable
    }

    /// Takes a room the user left through the app out of its merged chat
    /// (orchestrator decision 2026-11-11: no automatic prune of left rooms).
    /// A merged chat left with one room is removed. Does nothing for a room
    /// in no merged chat.
    ///
    /// - Parameter roomId: the room the user left.
    func removeLeftRoom(_ roomId: String) {
        guard merge(containing: roomId) != nil else { return }
        mutate { document in
            guard let merge = document.merge(containing: roomId) else { return }
            document.removeRoom(roomId, from: merge.id)
        }
    }
}

public extension SidebarRoom {
    /// The room as the merged-chat pass of the chat list reads it
    /// (`ChatListMerging`).
    ///
    /// - Parameters:
    ///   - now: decides the timestamp bucket of the row.
    ///   - mutedByLabel: every label that holds the room is muted (MATRIX-77).
    func chatListEntry(now: Date = .now, mutedByLabel: Bool = false) -> ChatListEntry {
        ChatListEntry(
            row: chatListRow(now: now, mutedByLabel: mutedByLabel),
            lastActivity: latestEvent?.timestamp,
            isFavourite: roomInfo?.isFavourite == true,
            isMarkedUnread: roomInfo?.isMarkedUnread == true
        )
    }
}

public extension MatrixClient {
    /// The chat-list row of a room, for the Merge Chats sheet and the merged
    /// chat's detail area.
    ///
    /// The sidebar's rooms hold only what the window's filter allows, so a
    /// room outside the filter gets a row from the SDK's room store: its
    /// name and avatar, without the network badge or unread state.
    ///
    /// - Parameter roomId: the room.
    /// - Returns: nil when the client does not know the room.
    func chatListRow(forRoomId roomId: String) -> ChatListRowModel? {
        if let sidebarRoom = rooms.first(where: { $0.id == roomId }) {
            var row = sidebarRoom.chatListRow()
            row.account = roomAccounts.account(of: roomId, network: row.network)
            return row
        }
        guard let room = try? client?.getRoom(roomId: roomId) else { return nil }
        return ChatListRowModel(
            id: roomId,
            title: room.displayName() ?? roomId,
            avatarUrl: room.avatarUrl(),
            isDirect: true
        )
    }

    /// The chat-list row of the chat that shows `roomId` (MATRIX-298): the
    /// merged chat's row when the room is a member, else the room's own.
    func chatRow(showing roomId: String) -> ChatListRowModel? {
        guard let merge = mergedChats?.document.merge(containing: roomId) else { return chatListRow(forRoomId: roomId) }
        let members = merge.rooms.compactMap { chatListRow(forRoomId: $0) }.map { ChatListEntry(row: $0) }
        return ChatListMerging.entry(for: merge, members: members)?.row ?? chatListRow(forRoomId: roomId)
    }

    /// What tells each member chat of a merged chat apart, by room ID
    /// (`MergedMemberIdentity.detail`, "Slack • DevObsessed"), for the Merge
    /// Chats sheet and the merged chat's inspector.
    ///
    /// The sidebar's room knows its heroes; a room outside the window's
    /// filter has only its row. A chat with nothing known gets no entry.
    ///
    /// - Parameter rows: the member chats' rows (`chatListRow(forRoomId:)`).
    func mergedMemberDetails(for rows: [ChatListRowModel]) -> [String: String] {
        var details: [String: String] = [:]
        for row in rows {
            let identity = rooms.first { $0.id == row.id }?.mergedMemberIdentity(accounts: roomAccounts)
                ?? MergedMemberIdentity(row: row, parentNames: roomAccounts.names[row.id] ?? [])
            details[row.id] = identity.detail
        }
        return details
    }

    /// Mutes or unmutes rooms through the SDK's per-room notification mode
    /// (MATRIX-141). A merged chat is muted when every member is
    /// (orchestrator decision 2026-11-10), so the merged row's Mute and
    /// Unmute apply this to every member.
    ///
    /// Mute sets the mode to `.mute`. Unmute uses the SDK's `unmuteRoom`,
    /// which goes back to the default mode, and to all messages only when
    /// that default is mute. Rooms the client does not know are skipped. A
    /// failure is logged and the other rooms still change.
    ///
    /// MATRIX-273: Unmute skips a Low Priority room, which is always muted
    /// (`LowPriorityMuteController`). MATRIX-306: Mute makes the mute the
    /// user's own (`LowPriorityMuteController.forgetEntry(roomId:)`).
    ///
    /// - Parameters:
    ///   - muted: true to mute.
    ///   - roomIds: the rooms.
    /// - Returns: The rooms that did not change because of a failure
    ///   (MATRIX-305). A skipped room is not one.
    @discardableResult
    func setMuted(_ muted: Bool, roomIds: [String]) async -> [String] {
        // One client for all the waits: a sign-out sets `client` to nil.
        guard let client else { return roomIds }
        let settings = await client.getNotificationSettings()
        var failed: [String] = []
        for roomId in roomIds {
            do {
                guard let room = try client.getRoom(roomId: roomId) else { continue }
                let isLowPriority = await isLowPriority(roomId: roomId)
                if !muted, isLowPriority {
                    Logger.mergedChats.info("unmute skips low priority room \(roomId, privacy: .public)")
                    continue
                }
                if muted, !isLowPriority, let lowPriorityMute, await !lowPriorityMute.forgetEntry(roomId: roomId).value {
                    failed.append(roomId)
                    continue
                }
                if muted {
                    try await settings.setRoomNotificationMode(roomId: roomId, mode: .mute)
                } else {
                    let info = try await room.roomInfo()
                    try await settings.unmuteRoom(
                        roomId: roomId,
                        isEncrypted: room.isEncrypted(),
                        isOneToOne: info.activeMembersCount == 2
                    )
                }
            } catch {
                let reason = String(describing: error)
                Logger.mergedChats.error(
                    "failed to set muted=\(muted, privacy: .public) on \(roomId, privacy: .public): \(reason, privacy: .public)"
                )
                failed.append(roomId)
            }
        }
        return failed
    }

    /// Sets or clears the favourite tag on rooms (MATRIX-189, a merged row's
    /// Favorite and Unfavorite, `MergedChatFavouriteToggle`). Rooms the
    /// client does not know are skipped. A failure is logged and the other
    /// rooms still change.
    ///
    /// - Parameters:
    ///   - favourite: true to set the tag.
    ///   - roomIds: the rooms.
    /// - Returns: The rooms that did not change because of a failure
    ///   (MATRIX-305). A skipped room is not one.
    @discardableResult
    func setFavourite(_ favourite: Bool, roomIds: [String]) async -> [String] {
        // One client for all the waits: a sign-out sets `client` to nil.
        guard let client else { return roomIds }
        var failed: [String] = []
        for roomId in roomIds {
            do {
                guard let room = try client.getRoom(roomId: roomId) else { continue }
                try await room.setIsFavourite(isFavourite: favourite, tagOrder: nil)
            } catch {
                let reason = String(describing: error)
                Logger.mergedChats.error(
                    "failed to set favourite=\(favourite, privacy: .public) on \(roomId, privacy: .public): \(reason, privacy: .public)"
                )
                failed.append(roomId)
            }
        }
        return failed
    }

    /// Marks rooms as read (MATRIX-141, MATRIX-326): every Mark as Read of
    /// the app (the room menu, a merged row's menu, the chat list, the rail,
    /// a notification). For each room, a main-thread read receipt on the
    /// newest main-timeline event, then the marked-unread flag cleared where
    /// it is set. Rooms the client does not know are skipped. A failure is
    /// logged and the other rooms still change.
    ///
    /// The receipt goes through a room timeline
    /// (`.live(hideThreadedEvents: true)`) with
    /// `Timeline.markAsRead(receiptType: .read)`: the SDK picks the event,
    /// skips the account's own events, and sends no receipt that is already
    /// on the server. The room's open timeline is used when there is one
    /// (`OpenRoomTimelines`), else a send-only one. Round never sends an
    /// unthreaded receipt (`TimelineReadReceiptRule`). `Room.markAsRead`
    /// builds a timeline that shows the events of threads, so its receipt
    /// is unthreaded and can be on a thread reply: Round does not call it.
    ///
    /// Trade-off of that rule: Mark as Read reads only the main timeline.
    /// Unread thread replies stay unread on the server, so other clients
    /// and the server's counts for each thread keep them. Round's badge does
    /// not change for them, because the SDK's room count ignores the events
    /// of threads. A threaded receipt for each unread thread is out of scope.
    ///
    /// Known limit (MATRIX-328): in a room where the server already has an
    /// unthreaded receipt on a thread reply, the SDK's count can stay above
    /// 0 after a cold start. The server already has the main receipt on the
    /// newest main event, so the SDK does not send it again, and this call
    /// cannot clear that count. The SDK fix clears it. Round does not work
    /// around it.
    ///
    /// - Parameters:
    ///   - roomIds: the rooms.
    ///   - source: where the user asked, for `read.mark` (MATRIX-330). Nil
    ///     records no event.
    /// - Returns: The rooms that did not change because of a failure
    ///   (MATRIX-305). A skipped room is not one.
    @discardableResult
    func markAsRead(roomIds: [String], source: AnalyticsEvent.ReadSource? = nil) async -> [String] {
        noteReadMark(.read, roomIds: roomIds, source: source)
        // One client for all the waits: a sign-out sets `client` to nil.
        guard let client else { return roomIds }
        var failed: [String] = []
        for roomId in roomIds {
            do {
                guard let room = try client.getRoom(roomId: roomId) else { continue }
                try await Self.markAsRead(room)
            } catch {
                Logger.mergedChats.error(
                    "failed to mark \(roomId, privacy: .public) as read: \(String(describing: error), privacy: .public)"
                )
                AnalyticsRecorder.note(.error(area: .room, code: AnalyticsErrorCode(error: error)))
                failed.append(roomId)
            }
        }
        return failed
    }

    /// The step of `markAsRead(roomIds:)` for one room: the main receipt
    /// through `mainReceiptTimeline(of:)`, then the marked-unread flag
    /// cleared where it is set. The local-server tests use it too
    /// (MATRIX-336).
    ///
    /// - Parameter room: the room.
    internal static func markAsRead(_ room: MatrixRustSDK.Room) async throws {
        let timeline = try await mainReceiptTimeline(of: room)
        try await timeline.markAsRead(receiptType: .read)
        if try await room.roomInfo().isMarkedUnread {
            try await room.setUnreadFlag(newValue: false)
        }
    }

    /// MATRIX-326: a timeline of `room` whose read receipts are for the
    /// main thread: the room's open room timeline, else a new send-only
    /// one with `.live(hideThreadedEvents: true)`.
    ///
    /// - Parameter room: the room.
    /// - Returns: The timeline.
    private static func mainReceiptTimeline(of room: MatrixRustSDK.Room) async throws -> Timeline {
        if let open = OpenRoomTimelines.mainTimeline(ofRoom: room.id()) {
            return open
        }
        return try await room.timelineWithConfiguration(configuration: forwardTimelineConfiguration)
    }

    /// MATRIX-255, MATRIX-326: the second step of Mark as Read on a
    /// notification, after `markAsRead(roomIds:)` read the chat with a
    /// main-thread receipt. iOS calls it for every notified message, the
    /// Mac only for a message in a thread (`NotificationActionRouter`).
    ///
    /// A notification action can run with no sync, so the local store can
    /// lack the pushed event. `markAsRead(roomIds:)` then put the receipt on
    /// an older event, and the server keeps the chat unread. A main receipt
    /// also does not read a thread reply. The receipt thread comes from
    /// `TimelineReadReceiptRule.notifiedEventReceipt`:
    ///
    /// - The thread root is known: from the notification, else from the
    ///   event in a new live timeline of the room that shows the events of
    ///   threads (`Timeline.getEventTimelineItemByEventId`, which reads
    ///   only the items that the timeline loaded from the store). A threaded
    ///   receipt on the event (`Room.sendSingleReceipt(receiptType: .read,
    ///   thread: .thread(threadRootEventId:), eventId:)`).
    /// - No thread root, and the timeline has the event: nothing more. The
    ///   first step's receipt is on that event or on a newer one.
    /// - No thread root, and the timeline does not have the event: a main
    ///   receipt on it (`thread: .main`). The app cannot tell the thread of
    ///   an event that it does not have. If the event is a thread reply,
    ///   the server refuses the main receipt, the failure is logged, and the
    ///   reply stays unread. Round sends no unthreaded receipt.
    ///
    /// After a receipt, the marked-unread flag is cleared where it is set,
    /// as the first step does. The lookup timeline is built only when the
    /// notification has no thread root, and it sends no receipt. A failure
    /// is logged.
    ///
    /// - Parameters:
    ///   - eventId: the notified event.
    ///   - roomId: its room.
    ///   - threadRoot: the thread root that the notification has, or nil.
    func markNotifiedEventAsRead(_ eventId: String, inRoom roomId: String, threadRoot: String?) async {
        guard let client else { return }
        do {
            guard let room = try client.getRoom(roomId: roomId) else { return }
            var stored: MatrixRustSDK.EventTimelineItem?
            var storedThreadRoot: String?
            // A known thread root needs no lookup (the Mac always has one).
            if threadRoot == nil {
                let lookup: Timeline = try await room.timelineWithConfiguration(configuration: Self.notifiedEventLookupConfiguration)
                stored = try? await lookup.getEventTimelineItemByEventId(eventId: eventId)
                if case let .msgLike(content: content) = stored?.content {
                    storedThreadRoot = content.threadRoot
                }
            }
            let receipt = TimelineReadReceiptRule.notifiedEventReceipt(
                threadRoot: threadRoot,
                isInStore: stored != nil,
                storedThreadRoot: storedThreadRoot
            )
            let thread: ReceiptThread
            switch receipt {
            case nil:
                Logger.mergedChats.info("notification Mark as Read: the timeline has the event of \(roomId, privacy: .public)")
                return
            case let .thread(root: root)?:
                thread = .thread(threadRootEventId: root)
            case .main?:
                thread = .main
            }
            try await room.sendSingleReceipt(receiptType: .read, thread: thread, eventId: eventId)
            if try await room.roomInfo().isMarkedUnread {
                try await room.setUnreadFlag(newValue: false)
            }
            Logger.mergedChats.info("notification Mark as Read: a receipt on the pushed event of \(roomId, privacy: .public)")
        } catch {
            Logger.mergedChats.error(
                "failed to mark the notified event of \(roomId, privacy: .public) as read: \(String(describing: error), privacy: .public)"
            )
        }
    }

    /// The configuration of the lookup timeline of
    /// `markNotifiedEventAsRead(_:inRoom:threadRoot:)`: the send-only one,
    /// with a focus that shows the events of threads, so that the lookup
    /// finds a thread reply too. It sends no receipt (MATRIX-336: the SDK's
    /// receipt through it is unthreaded).
    internal static var notifiedEventLookupConfiguration: TimelineConfiguration {
        var configuration = forwardTimelineConfiguration
        configuration.focus = .live(hideThreadedEvents: false)
        return configuration
    }

    /// Marks rooms as unread (MATRIX-305, the iOS chat list's "Mark as
    /// Unread"): sets the SDK's marked-unread flag, as the Mac's room menu
    /// does. Rooms the client does not know are skipped. A failure is logged
    /// and the other rooms still change.
    ///
    /// - Parameters:
    ///   - roomIds: the rooms. For a merged chat, its newest member only:
    ///     one flag makes the merged row unread.
    ///   - source: where the user asked, for `read.mark` (MATRIX-330). Nil
    ///     records no event.
    /// - Returns: The rooms that did not change because of a failure
    ///   (MATRIX-305). A skipped room is not one.
    @discardableResult
    func markAsUnread(roomIds: [String], source: AnalyticsEvent.ReadSource? = nil) async -> [String] {
        noteReadMark(.unread, roomIds: roomIds, source: source)
        // One client for all the waits: a sign-out sets `client` to nil.
        guard let client else { return roomIds }
        var failed: [String] = []
        for roomId in roomIds {
            do {
                guard let room = try client.getRoom(roomId: roomId) else { continue }
                markedUnread[roomId] = .now
                try await room.setUnreadFlag(newValue: true)
            } catch {
                Logger.mergedChats.error(
                    "failed to mark \(roomId, privacy: .public) as unread: \(String(describing: error), privacy: .public)"
                )
                AnalyticsRecorder.note(.error(area: .room, code: AnalyticsErrorCode(error: error)))
                failed.append(roomId)
            }
        }
        return failed
    }

    /// Clears the marked-unread flag of the rooms that have it, with no read
    /// receipt and no change of the fully-read marker (MATRIX-305). The iOS
    /// chat screens call this when a chat opens: the read receipt of an open
    /// timeline leaves the flag set, and the "new messages" line needs the
    /// fully-read marker to stay. Rooms the client does not know are skipped.
    /// A failure is logged and the other rooms still change.
    ///
    /// - Parameters:
    ///   - roomIds: the rooms.
    ///   - openedAt: when the chat opened. A flag that `markAsUnread` set on
    ///     this device after that stays (a second window on the iPad).
    func clearUnreadFlag(roomIds: [String], openedAt: ContinuousClock.Instant = .now) async {
        // One client for all the waits: a sign-out sets `client` to nil.
        guard let client else { return }
        for roomId in roomIds {
            if let marked = markedUnread[roomId], marked > openedAt { continue }
            do {
                guard let room = try client.getRoom(roomId: roomId), try await room.roomInfo().isMarkedUnread else { continue }
                try await room.setUnreadFlag(newValue: false)
            } catch {
                Logger.mergedChats.error(
                    "failed to clear the unread flag of \(roomId, privacy: .public): \(String(describing: error), privacy: .public)"
                )
            }
        }
    }
}
