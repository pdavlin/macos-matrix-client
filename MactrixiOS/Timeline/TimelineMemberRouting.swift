import Core
import MatrixRustSDK
import Models
import OSLog

/// The member rooms of a merged chat's timeline (MATRIX-280): the member
/// timeline that each row acts on.
///
/// The iOS twin of the Mac row source's `timeline(for:)`
/// (`MergedLiveTimeline+RowSource.swift`). Every action on a message goes
/// to the member room that holds the event (`MergedChatRouting.route`):
/// reply, reaction, edit, delete, retry, the reply jump, and the thread
/// screen. A plain room's container has no routing, so its rows keep the
/// room's own timeline.
@MainActor
struct TimelineMemberRouting {
    /// The member timeline of a row, or nil for a row of the whole merged
    /// chat (a date divider, the read marker, the timeline start).
    let timelineOfRow: @MainActor (String) -> LiveTimeline?
    /// The member timeline of a room ID, or nil for a room that is not a
    /// member.
    let timelineOfRoom: @MainActor (String) -> LiveTimeline?
    /// Every member timeline, each once, in member order.
    let timelines: [LiveTimeline]
}

extension TimelineMemberRouting {
    /// The routing of a merged timeline: its own row and room lookups.
    init(merged: MergedLiveTimeline) {
        self.init(
            timelineOfRow: { [weak merged] rowId in merged?.memberTimeline(forRowId: rowId) },
            timelineOfRoom: { [weak merged] roomId in merged?.memberTimeline(for: roomId) },
            timelines: merged.memberTimelines
        )
    }
}

@MainActor
extension TimelineRowContext {
    /// The context one row draws and acts with. In a merged chat, the
    /// row's own member timeline, with that room's own image, bookmarks,
    /// thread rule, and the room on its thread and reaction picker
    /// requests. A plain room's context is returned as it is.
    ///
    /// Cost: one row lookup (`MergedTimelineEntryID.roomId(ofRowId:among:)`).
    func forRow(_ rowId: String) -> TimelineRowContext {
        guard let memberRouting else { return self }
        return forMember(memberRouting.timelineOfRow(rowId))
    }

    /// The context of one member room, for a request that names its room:
    /// the reaction picker sheet. Nil or a plain room: the context as it is.
    func forRoom(_ roomId: String?) -> TimelineRowContext {
        guard let memberRouting, let roomId else { return self }
        return forMember(memberRouting.timelineOfRoom(roomId))
    }

    private func forMember(_ member: LiveTimeline?) -> TimelineRowContext {
        var context = self
        context.timeline = member
        let roomId = member?.room.id
        context.ownServiceAvatarUrl = Self.ownServiceAvatarLookup(client: client, roomId: roomId)
        context.isBookmarked = Self.bookmarkLookup(client: client, roomId: roomId)
        if let member {
            context.repliesInThreads = member.repliesInThreads
        }
        let openThread = openThread
        context.openThread = { request in
            var request = request
            request.roomId = roomId
            openThread(request)
        }
        let openReactionPicker = openReactionPicker
        context.openReactionPicker = { request in
            var request = request
            request.roomId = roomId
            openReactionPicker(request)
        }
        return context
    }

    /// The user's own image on the service of `roomId` (MATRIX-165,
    /// MATRIX-254), read from the client's store as the row draws.
    static func ownServiceAvatarLookup(client: MatrixClient?, roomId: String?) -> @MainActor () -> String? {
        { [client, roomId] in
            guard let client, let roomId else { return nil }
            return client.ownServiceAvatars.avatarUrl(forRoom: roomId)
        }
    }

    /// Whether the account bookmarked an event of `roomId` (MATRIX-208,
    /// MATRIX-254).
    static func bookmarkLookup(
        client: MatrixClient?,
        roomId: String?
    ) -> @MainActor (MatrixRustSDK.EventOrTransactionId) -> Bool {
        { [client, roomId] item in
            guard let roomId, let bookmarks = client?.bookmarks else { return false }
            return bookmarks.isBookmarked(roomId: roomId, item: item)
        }
    }
}

extension Logger {
    static let timelineIOS = Logger(subsystem: "io.davlin.matrixclient.ios", category: "timeline")
}
