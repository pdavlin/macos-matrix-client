import Core
import Models
import OSLog
import UserNotifications

/// MATRIX-286: the notification center's delegate of the iOS app, from the
/// launch on. It forwards each call to the session's `MatrixNotifications`.
///
/// A notification action, such as Unfollow Thread on a thread push, or
/// Reply and Mark as Read on a message push (MATRIX-255), can launch the app
/// in the background: no scene connects, so the launch screen does not
/// restore the session. `NotificationActionRunner` restores the session if
/// none exists (`SessionLifecycle.restoreOnLaunch()`, which runs once),
/// connects the actions if no sync start did, and keeps the app running in
/// a background task until the action ends. iOS keeps the app running until
/// the response method returns. MATRIX-325: the restore starts no sync,
/// because no scene is active (`SceneSyncLifecycle`). Sync starts when a
/// scene becomes active.
///
/// MATRIX-287: a tap on the notification itself opens its chat. The
/// responder keeps the tap in the app model (`RootViewModel.notificationOpen`)
/// and a signed-in scene opens it (`SignedInRoomNavigation`), also when the
/// tap launched the app. The tap brings a scene forward, and that scene's
/// launch screen restores the session.
///
/// MATRIX-298: while the app is open, a message push shows as a banner in
/// the app (`MatrixNotifications.inAppMessages`) and not as a notification.
@MainActor
final class PushNotificationResponder: NSObject {
    static let shared = PushNotificationResponder()

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "io.davlin.matrixclient.ios", category: "push")

    private var model: RootViewModel {
        RootViewModel.shared
    }
}

extension PushNotificationResponder: @MainActor UNUserNotificationCenterDelegate {
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            guard let target = NotificationTarget(userInfo: response.notification.request.content.userInfo) else {
                Self.logger.error("notification tap: no room id")
                return
            }
            Self.logger.info("notification tap: \(target.roomId, privacy: .private)")
            // MATRIX-330.
            AnalyticsRecorder.note(.notificationResponse(.open, on: target))
            model.notificationOpen.receive(target)
            return
        }
        let reply = NotificationActionRunner.Reply(
            identifier: response.actionIdentifier,
            userText: (response as? UNTextInputNotificationResponse)?.userText,
            userInfo: response.notification.request.content.userInfo
        )
        let runner = NotificationActionRunner(session: model.session)
        await runner.run(response.actionIdentifier, reply: reply) { notifications in
            await notifications.userNotificationCenter(center, didReceive: response)
        }
    }

    /// A push that arrives before the session exists shows as a notification.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        guard let notifications = model.appState.matrixClient?.notifications else { return [.banner, .list, .sound] }
        return await notifications.userNotificationCenter(center, willPresent: notification)
    }
}
