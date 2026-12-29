import Core
import Models

extension RoomListChatService {
    /// The client's calls (MATRIX-305): the ones the Mac's chat-list menus
    /// make. Mark as Read sends a read receipt and clears the marked-unread
    /// flag, for a room as for a merged chat.
    static func live(_ client: MatrixClient) -> RoomListChatService {
        RoomListChatService(
            perform: { await perform($0, chat: $1, on: client) },
            undo: { await client.inbox?.undo($0) },
            isLowPriority: { client.isLowPriority(roomIds: $0) },
            typingNames: { ChatListTypingText.names(inRooms: $0, from: client.chatListTyping.names) },
            watchTyping: { roomIDs in
                await client.chatListTyping.watch(client.rooms.filter { roomIDs.contains($0.id) }.map(\.room))
            }
        )
    }

    /// Runs the action, and returns what the list tells about its end.
    @MainActor
    private static func perform(_ request: RoomListActionRequest, chat name: String, on client: MatrixClient) async -> InboxNotice? {
        if case let .inbox(action) = request.action {
            // One write for every member of a merged chat.
            guard let inbox = client.inbox else { return request.action.failure(chat: name) }
            return await inbox.perform(action, roomIds: request.roomIDs, name: name)
        }
        guard await !run(request, on: client).isEmpty else { return nil }
        // Only Favorite writes the Low Priority mute record.
        let reason = request.action == .favourite ? client.lowPriorityMute?.refusalReason : nil
        return request.action.failure(chat: name, because: reason)
    }

    /// Runs the action on each room and returns the rooms that failed.
    ///
    /// The members of a merged chat change at the same time, so a server that
    /// does not answer costs one timeout of the SDK (30 seconds) and not one
    /// for each member.
    @MainActor
    static func run(_ request: RoomListActionRequest, on client: MatrixClient) async -> [String] {
        let tasks = request.roomIDs.map { roomID in
            Task { await run(request.action, roomID: roomID, readSource: readSource(of: request), on: client) }
        }
        var failed: [String] = []
        for task in tasks {
            failed += await task.value
        }
        return failed
    }

    /// MATRIX-330: the source of `read.mark`.
    private static func readSource(of request: RoomListActionRequest) -> AnalyticsEvent.ReadSource? {
        switch request.via {
        case .swipe: .swipe
        case nil: nil
        default: .menu
        }
    }

    @MainActor
    private static func run(
        _ action: RoomListAction,
        roomID: String,
        readSource: AnalyticsEvent.ReadSource?,
        on client: MatrixClient
    ) async -> [String] {
        switch action {
        case .inbox: [roomID]
        case .markAsRead: await client.markAsRead(roomIds: [roomID], source: readSource)
        case .markAsUnread: await client.markAsUnread(roomIds: [roomID], source: readSource)
        case .mute: await client.setMuted(true, roomIds: [roomID])
        case .unmute: await client.setMuted(false, roomIds: [roomID])
        case .favourite: await setFavourite(roomID: roomID, on: client)
        case .unfavourite: await client.setFavourite(false, roomIds: [roomID])
        }
    }

    /// MATRIX-273: the favourite tag removes the low priority tag on the
    /// server, and the mute of Low Priority would stay. The Mac's reconcile
    /// ends that mute, and it does not run on iOS. So the chat leaves Low
    /// Priority first, as with Move to Inbox. When that fails, the room does
    /// not become a favourite, and the next try completes it: also when only
    /// the tag went, because the record still has the room.
    @MainActor
    private static func setFavourite(roomID: String, on client: MatrixClient) async -> [String] {
        guard let controller = client.lowPriorityMute else { return [roomID] }
        var leavesLowPriority = await client.isLowPriority(roomId: roomID)
        if !leavesLowPriority {
            leavesLowPriority = await (try? controller.hasEntry(roomId: roomID)) ?? true
        }
        if leavesLowPriority {
            let failed = await controller.setLowPriority(false, roomIds: [roomID]).value
            guard failed.isEmpty else { return failed }
        }
        return await client.setFavourite(true, roomIds: [roomID])
    }
}
