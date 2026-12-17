import MatrixRustSDK

/// The events that the server sends for each chat (MATRIX-316).
enum RoomListEvents {
    /// The newest events of each chat in one answer. Synapse sends only the
    /// ones after its last answer, so a chat with no news adds nothing. The
    /// SDK counts the unread messages from the events that it has.
    ///
    /// After the app was closed, the unread number of a chat can thus stop at
    /// about this limit. It is then too low.
    ///
    /// Not more than 20: after a lost position the server sends this for each
    /// chat, 100 chats in one answer, and the SDK stops an answer after 60
    /// seconds. With 30 events and a network of 30 KB/s no answer came to its
    /// end, and the app got no messages.
    static let limit: UInt32 = 20
}

extension ClientProtocol {
    /// The sync service of the app.
    func roundSyncService(limit: UInt32 = RoomListEvents.limit) async throws -> SyncService {
        try await syncService()
            .withOfflineMode()
            .withRoomListTimelineLimit(limit: limit)
            .finish()
    }
}
