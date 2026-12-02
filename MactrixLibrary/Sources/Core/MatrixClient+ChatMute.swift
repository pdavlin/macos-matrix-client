import MatrixRustSDK
import OSLog

public extension MatrixClient {
    /// MATRIX-272: whether a room has the Matrix low priority tag now. The
    /// notification gate reads it for each message notification, so a tag
    /// change applies at once.
    ///
    /// The Dock badge's tracker already watches the room info of every room
    /// (`UnreadChatsTracker.latestState(of:)`), so this adds no subscription.
    /// A room the tracker has not read yet (the first seconds after a
    /// launch, or a room outside its list) gets one read of its room info.
    ///
    /// - Parameter roomId: the room.
    /// - Returns: false when the client does not know the room.
    func isLowPriority(roomId: String) async -> Bool {
        if let state = dockBadge.unreadChats.latestState(of: roomId) {
            return state.isLowPriority
        }
        do {
            guard let room = try client?.getRoom(roomId: roomId) else { return false }
            return try await room.roomInfo().isLowPriority
        } catch {
            let reason = String(describing: error)
            Logger.notification.error("low priority read failed for \(roomId, privacy: .public): \(reason, privacy: .public)")
            return false
        }
    }

    /// MATRIX-272: whether a chat is muted, for the title of File > Mute
    /// Chat. A merged chat is muted when every member is (orchestrator
    /// decision 2026-11-10), the rule of its row.
    ///
    /// A room in the window's list gives its observable room info, so the
    /// title follows a change. Any other room gives the Dock badge tracker's
    /// newest state.
    ///
    /// - Parameter roomIds: the chat's rooms.
    /// - Returns: false for no rooms, or when a room's state is not known.
    func isMuted(roomIds: [String]) -> Bool {
        guard !roomIds.isEmpty else { return false }
        return roomIds.allSatisfy { roomId in
            if let roomInfo = rooms.first(where: { $0.id == roomId })?.roomInfo {
                return roomInfo.isMuted
            }
            return dockBadge.unreadChats.latestState(of: roomId)?.isMuted ?? false
        }
    }

    /// MATRIX-273: whether a chat is in Low Priority, so Unmute is off for
    /// it. A merged chat is in Low Priority when every member is. Read the
    /// same way as `isMuted(roomIds:)`.
    ///
    /// - Parameter roomIds: the chat's rooms.
    /// - Returns: false for no rooms, or when a room's state is not known.
    func isLowPriority(roomIds: [String]) -> Bool {
        guard !roomIds.isEmpty else { return false }
        return roomIds.allSatisfy { roomId in
            if let roomInfo = rooms.first(where: { $0.id == roomId })?.roomInfo {
                return roomInfo.isLowPriority
            }
            return dockBadge.unreadChats.latestState(of: roomId)?.isLowPriority ?? false
        }
    }
}
