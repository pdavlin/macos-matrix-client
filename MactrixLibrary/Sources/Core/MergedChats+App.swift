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

    /// Marks rooms as read (MATRIX-141, a merged row's "Mark as Read"): a
    /// read receipt on each room's latest event, then the marked-unread flag
    /// cleared where it is set. Rooms the client does not know are skipped. A
    /// failure is logged and the other rooms still change.
    ///
    /// - Parameter roomIds: the rooms.
    /// - Returns: The rooms that did not change because of a failure
    ///   (MATRIX-305). A skipped room is not one.
    @discardableResult
    func markAsRead(roomIds: [String]) async -> [String] {
        // One client for all the waits: a sign-out sets `client` to nil.
        guard let client else { return roomIds }
        var failed: [String] = []
        for roomId in roomIds {
            do {
                guard let room = try client.getRoom(roomId: roomId) else { continue }
                try await room.markAsRead(receiptType: .read)
                if try await room.roomInfo().isMarkedUnread {
                    try await room.setUnreadFlag(newValue: false)
                }
            } catch {
                Logger.mergedChats.error(
                    "failed to mark \(roomId, privacy: .public) as read: \(String(describing: error), privacy: .public)"
                )
                failed.append(roomId)
            }
        }
        return failed
    }

    /// MATRIX-255: the second step of Mark as Read on an iOS notification,
    /// after `markAsRead(roomIds:)` read the chat.
    ///
    /// A notification action can run with no sync, so the local store can
    /// lack the pushed event. `markAsRead(roomIds:)` then put the receipt on
    /// an older event, and the server keeps the chat unread. The rule:
    ///
    /// - A new live timeline of the room has the event in its items
    ///   (`Timeline.getEventTimelineItemByEventId`, which reads only the
    ///   items that the timeline loaded from the store): nothing more. The
    ///   first step's receipt is on that event or on a newer one, and it
    ///   does not move back.
    /// - The timeline does not have it: an unthreaded read receipt on that
    ///   event (`Room.sendSingleReceipt(receiptType: .read, thread:
    ///   .unthreaded, eventId:)`), then the marked-unread flag cleared where
    ///   it is set, as the first step does. Unthreaded, because the app does
    ///   not know the thread of an event that it does not have, and the
    ///   server refuses a main-timeline receipt on a reply in a thread. An
    ///   unthreaded receipt reads the room up to that event.
    ///
    /// The timeline shows the events of threads, so that the lookup finds a
    /// message in a thread too. A failure is logged.
    ///
    /// - Parameters:
    ///   - eventId: the notified event.
    ///   - roomId: its room.
    func markNotifiedEventAsRead(_ eventId: String, inRoom roomId: String) async {
        guard let client else { return }
        do {
            guard let room = try client.getRoom(roomId: roomId) else { return }
            var configuration = Self.forwardTimelineConfiguration
            configuration.focus = .live(hideThreadedEvents: false)
            let timeline: Timeline = try await room.timelineWithConfiguration(configuration: configuration)
            let timelineHasEvent = await (try? timeline.getEventTimelineItemByEventId(eventId: eventId)) != nil
            if timelineHasEvent {
                Logger.mergedChats.info("notification Mark as Read: the timeline has the event of \(roomId, privacy: .public)")
                return
            }
            try await room.sendSingleReceipt(receiptType: .read, thread: .unthreaded, eventId: eventId)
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

    /// Marks rooms as unread (MATRIX-305, the iOS chat list's "Mark as
    /// Unread"): sets the SDK's marked-unread flag, as the Mac's room menu
    /// does. Rooms the client does not know are skipped. A failure is logged
    /// and the other rooms still change.
    ///
    /// - Parameter roomIds: the rooms. For a merged chat, its newest member
    ///   only: one flag makes the merged row unread.
    /// - Returns: The rooms that did not change because of a failure
    ///   (MATRIX-305). A skipped room is not one.
    @discardableResult
    func markAsUnread(roomIds: [String]) async -> [String] {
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
