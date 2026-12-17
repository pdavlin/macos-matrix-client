import Core
import Foundation
import OSLog
import UIKit
import UserNotifications

/// MATRIX-89: asks for notification permission, registers with APNs, and
/// registers the device token as an HTTP pusher with the homeserver.
///
/// `SessionLifecycle` calls `sessionDidStart` after sign-in or restore. The
/// app delegate forwards the APNs callbacks. The two arrive in either order,
/// so the pusher call runs when both the client and the token are known.
///
/// MATRIX-299: Settings > Notifications shows `status`.
@MainActor @Observable
final class PushRegistration {
    static let shared = PushRegistration()

    /// Weak: after sign-out, `AppState.reset()` drops the client, and no
    /// pusher call must go to it.
    @ObservationIgnored private weak var client: MatrixClient?
    @ObservationIgnored private var deviceToken: Data?
    /// The user id and device token of the last successful pusher call.
    private var registered: (userID: String, deviceToken: Data)?
    /// Whether the last try to register with APNs or the homeserver failed.
    private var hasFailed = false
    /// The permission that the app read last.
    private var permission: UNAuthorizationStatus?
    /// Whether iOS shows the notifications that the permission allows.
    private var isShown = true

    /// What the app knows about its notifications (MATRIX-299).
    var status: NotificationStatus {
        NotificationStatus(permission: permission, isShown: isShown, isRegistered: registered != nil, hasFailed: hasFailed)
    }

    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "io.davlin.matrixclient.ios", category: "push")

    /// Call when a session starts. Asks for permission (iOS shows the prompt
    /// only once), then registers with APNs.
    func sessionDidStart(_ client: MatrixClient) async {
        if self.client !== client {
            // A sign-out removed the pusher of the session before this one.
            registered = nil
            hasFailed = false
        }
        self.client = client
        await registerPusherIfReady()
        await requestPermission()
    }

    /// Reads the permission again, for Settings. With permission and no
    /// registration, it registers: the user allowed notifications in iOS
    /// Settings after the launch, or the last try failed.
    func refresh() async {
        await readPermission()
        guard client != nil, status == .settingUp || status == .failed else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// Asks for permission, then registers with APNs. iOS shows the prompt
    /// only while the user did not answer it.
    func requestPermission() async {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
            await readPermission()
            guard granted else {
                Self.logger.info("notification permission denied: no APNs registration")
                return
            }
        } catch {
            Self.logger.error("notification permission request failed: \(String(describing: error), privacy: .public)")
            return
        }
        UIApplication.shared.registerForRemoteNotifications()
    }

    private func readPermission() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        permission = settings.authorizationStatus
        isShown = NotificationStatus.isShown(
            banners: settings.alertSetting,
            lockScreen: settings.lockScreenSetting,
            notificationCenter: settings.notificationCenterSetting
        )
    }

    func didRegister(deviceToken: Data) {
        Self.logger.info("APNs registration succeeded")
        self.deviceToken = deviceToken
        if registered?.deviceToken != deviceToken { registered = nil }
        Task { await registerPusherIfReady() }
    }

    func didFailToRegister(error: any Error) {
        Self.logger.error("APNs registration failed: \(String(describing: error), privacy: .public)")
        hasFailed = true
    }

    private func registerPusherIfReady() async {
        // `client.client` is nil while `MatrixClient.reset()` runs.
        guard let client, client.client != nil, let deviceToken,
              let userID = try? client.userSession().userID
        else { return }
        if let registered, registered.userID == userID, registered.deviceToken == deviceToken { return }

        do {
            try await client.registerPusher(
                deviceToken: deviceToken,
                appID: PushGateway.pusherAppID(for: Self.buildKind),
                deviceDisplayName: UIDevice.current.name,
                lang: Self.language
            )
            // A new session can start during the call. It registers itself.
            guard self.client === client else { return }
            registered = (userID, deviceToken)
            hasFailed = false
            Self.logger.info("pusher registered with \(PushGateway.url, privacy: .public)")
        } catch {
            Self.logger.error("pusher registration failed: \(String(describing: error), privacy: .public)")
            if self.client === client { hasFailed = true }
        }
    }

    /// The build kind of this app, for the pusher app id (MATRIX-276). Decided
    /// here in the app target, whose Debug configuration sets `DEBUG`.
    static let buildKind: PushGateway.BuildKind = {
        #if DEBUG
            .debug
        #else
            .release
        #endif
    }()

    /// The pusher `lang`: the first preferred language, for example `en-US`.
    static var language: String {
        Locale.preferredLanguages.first ?? "en"
    }
}

/// Forwards the APNs registration callbacks to `PushRegistration`.
///
/// MATRIX-286: it also makes `PushNotificationResponder` the notification
/// center's delegate and registers the notification categories before the
/// launch ends, as iOS asks. A notification action can launch the app in
/// the background, with no scene and no session yet.
final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _: UIApplication,
        didFinishLaunchingWithOptions _: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = PushNotificationResponder.shared
        center.setNotificationCategories(MatrixNotifications.categories)
        return true
    }

    func application(_: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        PushRegistration.shared.didRegister(deviceToken: deviceToken)
    }

    func application(_: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        PushRegistration.shared.didFailToRegister(error: error)
    }
}
