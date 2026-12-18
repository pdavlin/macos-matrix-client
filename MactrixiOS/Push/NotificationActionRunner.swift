import Core
import OSLog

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
///   does not run while every scene is in the background (MATRIX-242).
/// - When the background time ends first, it cancels the action: a Reply
///   stays in the send queue, and the delegate method returns.
@MainActor
struct NotificationActionRunner {
    let session: SessionLifecycle

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "io.davlin.matrixclient.ios", category: "push")

    /// Runs `action` with the session's notifications, or logs that there
    /// is no session.
    ///
    /// - Parameters:
    ///   - name: the action identifier, for the log.
    ///   - action: the action.
    func run(_ name: String, _ action: @escaping @MainActor (MatrixNotifications) async -> Void) async {
        let session = session
        let work = Task { await Self.prepareAndRun(name, session: session, action) }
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
        _ action: @MainActor (MatrixNotifications) async -> Void
    ) async {
        if session.appState.matrixClient == nil {
            await session.restoreOnLaunch()
        }
        guard let client = session.appState.matrixClient else {
            logger.error("notification response \(name, privacy: .public): no session")
            return
        }
        await client.prepareNotificationActions()
        await action(client.notifications)
    }
}
