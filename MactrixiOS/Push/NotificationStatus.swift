import UserNotifications

/// What the app knows about its notifications, for Settings (MATRIX-299).
///
/// A message reaches a closed app only with both: the user's permission, and
/// the registration of this device with Apple and the homeserver
/// (`PushRegistration`).
enum NotificationStatus: CaseIterable {
    /// The permission was not read yet.
    case unknown
    /// The user did not answer the permission prompt.
    case notAsked
    /// The user does not allow notifications.
    case refused
    /// Allowed, but iOS has no place to show them (`isShown`).
    case hidden
    /// Allowed, and the registration did not end yet.
    case settingUp
    /// Allowed, and the last try to register failed. The registration of an
    /// earlier launch can still work.
    case failed
    /// Allowed and registered.
    case isOn

    init(permission: UNAuthorizationStatus?, isShown: Bool, isRegistered: Bool, hasFailed: Bool) {
        switch permission {
        case .notDetermined:
            self = .notAsked
        case .denied:
            self = .refused
        case .authorized, .provisional, .ephemeral:
            if !isShown {
                self = .hidden
            } else if isRegistered {
                self = .isOn
            } else {
                self = hasFailed ? .failed : .settingUp
            }
        case nil:
            self = .unknown
        @unknown default:
            self = .unknown
        }
    }

    /// Whether iOS shows notifications in at least one place. The user can
    /// turn off each place in iOS Settings and still allow notifications.
    static func isShown(
        banners: UNNotificationSetting,
        lockScreen: UNNotificationSetting,
        notificationCenter: UNNotificationSetting
    ) -> Bool {
        [banners, lockScreen, notificationCenter].contains(.enabled)
    }
}
