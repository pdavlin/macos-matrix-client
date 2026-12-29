import Foundation
import Models

/// MATRIX-331: the facts of the feedback form from the session and the
/// window state.
public extension MatrixClient {
    /// The signed-in account that a feedback report goes with, or nil when
    /// the session is not live.
    var feedbackAccount: FeedbackAccount? {
        (try? userSession()).map { FeedbackAccount(userID: $0.userID, deviceID: $0.deviceID) }
    }

    /// The sync state for a feedback context.
    var feedbackSyncState: AnalyticsEvent.SyncState {
        AnalyticsEvent.SyncState(syncState)
    }
}

public extension WindowState {
    /// What this Mac window shows, for a feedback report: IDs and
    /// enumerated values, never a name.
    func feedbackContext(syncState: AnalyticsEvent.SyncState?) -> FeedbackContext {
        let screen: FeedbackContext.Screen
        var roomID: String?
        switch selectedScreen {
        case let .joinedRoom(timeline):
            screen = .room
            roomID = timeline.room.id
        case .previewRoom:
            screen = .roomPreview
        case .user:
            screen = .userProfile
        case .newRoom:
            screen = .newRoom
        case .newChat:
            screen = .newChat
        case .mergedChat:
            screen = .mergedChat
        case .none:
            screen = .chatList
        }
        let thread = openThreadPanel
        return FeedbackContext(
            screen: screen,
            roomID: (roomID ?? thread?.roomId).map(AnalyticsID.init),
            threadRootID: thread.map { AnalyticsID($0.rootEventId) },
            filter: chatListFilter,
            rail: railFilter,
            window: isSingleRoomWindow ? .room : .main,
            syncState: syncState
        )
    }
}
