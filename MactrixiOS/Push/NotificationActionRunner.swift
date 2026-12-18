import Core
import Models
import OSLog
import UserNotifications

/// MATRIX-255: runs a notification action (Reply, Mark as Read, Unfollow
/// Thread) with no scene: also when the action launched the app in the
/// background, or woke it from suspension.
///
/// - A UIKit background task keeps the app running until the action ends:
///   for a Reply, until the send queue sent the message or the send failed
///   (`LiveNotificationActions`). iOS calls the completion handler of the
///   response when the delegate method returns, and can then suspend the
///   app.
/// - With no session yet, it restores the saved session first
///   (`SessionLifecycle.restoreOnLaunch()`, which runs once), as MATRIX-286
///   does for Unfollow Thread.
/// - It connects the notification actions of the session if no sync start
///   connected them (`MatrixClient.prepareNotificationActions()`): sync
///   does not run while every scene is in the background (MATRIX-242), or
///   in a launch with no active scene yet (MATRIX-325). The action needs no
///   sync, and does not start it.
/// - When the background time ends first, it cancels the action: a Reply
///   stays in the send queue, and the delegate method returns.
/// - With no session after the restore (a failed restore, a soft logout,
///   no saved session), a Reply posts "Reply not sent" with its text.
@MainActor
struct NotificationActionRunner {
    /// A typed reply, for "Reply not sent" when no session can send it.
    struct Reply: Equatable {
        let text: String
        let roomId: String

        init(text: String, roomId: String) {
            self.text = text
            self.roomId = roomId
        }

        /// The reply of a response, or nil for another action or a reply
        /// with no text.
        init?(identifier: String, userText: String?, userInfo: [AnyHashable: Any]) {
            guard let target = NotificationTarget(userInfo: userInfo),
                  case let .reply(text) = NotificationAction(
                      identifier: identifier,
                      defaultIdentifier: UNNotificationDefaultActionIdentifier,
                      userText: userText
                  )
            else { return nil }
            self.init(text: text, roomId: target.roomId)
        }
    }

    let session: SessionLifecycle
    /// Posts "Reply not sent". A test replaces it.
    var postReplyNotSent: @MainActor (Reply) async -> Void = { await MatrixNotifications.postReplyNotSent($0.text, roomId: $0.roomId) }

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "io.davlin.matrixclient.ios", category: "push")

    /// Runs `action` with the session's notifications, or logs that there
    /// is no session.
    ///
    /// - Parameters:
    ///   - name: the action identifier, for the log.
    ///   - reply: the typed reply of a Reply action, or nil.
    ///   - action: the action.
    func run(_ name: String, reply: Reply? = nil, _ action: @escaping @MainActor (MatrixNotifications) async -> Void) async {
        let session = session
        let postReplyNotSent = postReplyNotSent
        let work = Task {
            await Self.prepareAndRun(name, session: session, onNoSession: {
                if let reply { await postReplyNotSent(reply) }
            }, action)
        }
        let backgroundTask = AppBackgroundTask(name: "Notification action") {
            Self.logger.error("notification action \(name, privacy: .public): the background time ended first")
            work.cancel()
        }
        await work.value
        backgroundTask.end()
    }

    private static func prepareAndRun(
        _ name: String,
        session: SessionLifecycle,
        onNoSession: @MainActor () async -> Void,
        _ action: @MainActor (MatrixNotifications) async -> Void
    ) async {
        if session.appState.matrixClient == nil {
            await session.restoreOnLaunch()
        }
        guard let client = session.appState.matrixClient else {
            logger.error("notification response \(name, privacy: .public): no session")
            await onNoSession()
            return
        }
        await client.prepareNotificationActions()
        await action(client.notifications)
    }
}
