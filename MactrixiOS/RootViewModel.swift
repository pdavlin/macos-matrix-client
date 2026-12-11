import Core
import Foundation
import Models
import Observation

/// The session state the placeholder root view shows. MATRIX-83 replaces the
/// placeholder with the login and session-restore flow.
enum SessionStatus: Equatable {
    case signedOut
    case signedIn(userID: String)

    init(userID: String?) {
        if let userID {
            self = .signedIn(userID: userID)
        } else {
            self = .signedOut
        }
    }

    var title: String {
        switch self {
        case .signedOut:
            "Signed out"
        case let .signedIn(userID):
            "Signed in as \(userID)"
        }
    }
}

/// Reads login state from Core's `AppState`: signed in when a `MatrixClient`
/// is attached and its session resolves, signed out otherwise.
@MainActor @Observable
final class RootViewModel {
    /// The app's one model (MATRIX-286). The app delegate reads it for a
    /// notification action, which can arrive before any scene exists.
    static let shared = RootViewModel(appState: AppState())

    let appState: AppState
    /// Restore, sign-in, and sync start (MATRIX-83).
    let session: SessionLifecycle
    /// MATRIX-242: the scene phases that stop and start sync.
    private let sceneObserver: SceneSyncObserver
    /// MATRIX-257: a `matrix:` URI that the system sent the app, until the
    /// signed-in shell opens it.
    var sentURL: URL?
    /// MATRIX-287: a tap on a notification, until a signed-in scene opens
    /// its chat. `PushNotificationResponder` sets it.
    var notificationOpen = NotificationOpenInbox()

    init(appState: AppState) {
        self.appState = appState
        session = SessionLifecycle(appState: appState)
        sceneObserver = SceneSyncObserver(session: session)
    }

    var status: SessionStatus {
        SessionStatus(userID: try? appState.matrixClient?.userSession().userID)
    }
}
