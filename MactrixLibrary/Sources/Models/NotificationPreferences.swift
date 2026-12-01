import Foundation

/// The user's global notification settings (MATRIX-117, Settings >
/// Notifications), and the Dock badge switch (MATRIX-119).
///
/// Each value is stored with `@AppStorage` under its `...StorageKey`. The
/// keys are persisted user settings: do not rename them. A key that was never
/// written reads as its default, so a fresh install shows notifications,
/// plays a sound, and shows the Dock badge.
///
/// Per-room mute (a push rule) and the MATRIX-77 label mute are not settings
/// here: they apply before these values, see
/// `NotificationDecision.decide(isMutedByLabel:isLowPriority:settings:)`.
public struct NotificationPreferences: Equatable, Sendable {
    /// Post a system notification for a new message.
    public var showsNotifications: Bool
    /// Play the default notification sound with each notification.
    public var playsSound: Bool
    /// Show the number of unread chats on the Dock icon, and on iOS on the
    /// app icon (MATRIX-244; iOS has no switch, so it keeps the default).
    /// The counting rule is `DockBadge.counts(_:isMutedByLabel:)`.
    public var showsDockBadge: Bool

    /// `UserDefaults` key of `showsNotifications`. Same naming style as
    /// `ComposerKeyDecision.SendMode.storageKey`.
    public static let showNotificationsStorageKey = "showNotifications"
    /// `UserDefaults` key of `playsSound`.
    public static let playNotificationSoundStorageKey = "playNotificationSound"
    /// `UserDefaults` key of `showsDockBadge` (MATRIX-119).
    public static let showDockBadgeStorageKey = "showDockBadge"

    /// Value of `showsNotifications` when the user never changed it.
    public static let defaultShowsNotifications = true
    /// Value of `playsSound` when the user never changed it.
    public static let defaultPlaysSound = true
    /// Value of `showsDockBadge` when the user never changed it.
    public static let defaultShowsDockBadge = true

    public init(
        showsNotifications: Bool = NotificationPreferences.defaultShowsNotifications,
        playsSound: Bool = NotificationPreferences.defaultPlaysSound,
        showsDockBadge: Bool = NotificationPreferences.defaultShowsDockBadge
    ) {
        self.showsNotifications = showsNotifications
        self.playsSound = playsSound
        self.showsDockBadge = showsDockBadge
    }

    /// Reads the current settings from `defaults`. A missing or non-Bool
    /// value reads as its default.
    ///
    /// Read this at the moment a notification is due, not once at launch, so
    /// a change in Settings applies at once.
    public init(defaults: UserDefaults) {
        let storedShow: Bool? = defaults.object(forKey: Self.showNotificationsStorageKey) as? Bool
        let storedSound: Bool? = defaults.object(forKey: Self.playNotificationSoundStorageKey) as? Bool
        let storedDockBadge: Bool? = defaults.object(forKey: Self.showDockBadgeStorageKey) as? Bool
        self.init(
            showsNotifications: storedShow ?? Self.defaultShowsNotifications,
            playsSound: storedSound ?? Self.defaultPlaysSound,
            showsDockBadge: storedDockBadge ?? Self.defaultShowsDockBadge
        )
    }
}

/// Whether a notification from the sync listener posts, and with which sound
/// (MATRIX-117).
///
/// Pure decision logic, kept out of `MatrixNotifications` so the rule is unit
/// tested without `UNUserNotificationCenter`.
public enum NotificationDecision: Equatable, Sendable {
    /// Post a `UNNotificationRequest`. `playsSound` decides whether the
    /// content carries the default sound.
    case post(playsSound: Bool)
    /// Post nothing.
    case suppress(SuppressReason)

    /// Why a notification does not post. Used for the debug log.
    public enum SuppressReason: Equatable, Sendable {
        /// The room has the Matrix low priority tag (MATRIX-272).
        case lowPriority
        /// Every label that holds the room is muted (MATRIX-77).
        case mutedByLabel
        /// The user turned off Settings > Notifications > Show notifications.
        case notificationsOff
    }

    /// Decides what to do with one notification.
    ///
    /// MATRIX-272: a Low Priority room never shows a message notification,
    /// so the tag applies first, before the label mute and the settings. A
    /// mention, a keyword, a followed thread, or the room's notification
    /// mode does not change this. A local notification (a reminder or a
    /// snooze end that the user set) passes `isLowPriority: false`.
    ///
    /// The label mute applies next, the same as before MATRIX-117. Per-room
    /// mute is a push rule: it applies upstream of this function, and this
    /// function does not change it. The SDK calls the sync notification
    /// handler only for an event whose push actions notify, and the `.mute`
    /// mode is an override rule that does not notify (MATRIX-272 check of
    /// the pinned SDK).
    ///
    /// A merged chat (MATRIX-144) has no tag of its own: each member room
    /// decides with its own tag, as for the mute and the Dock badge. A
    /// merged chat is in Low Priority when every member is, so then no
    /// member notifies.
    ///
    /// - Parameters:
    ///   - isMutedByLabel: the room is in `MatrixNotifications.labelMutedRoomIds`.
    ///   - isLowPriority: the room has the low priority tag
    ///     (`RoomInfo.isLowPriority`), read when the notification is due.
    ///   - settings: the user's settings, read when the notification is due.
    public static func decide(isMutedByLabel: Bool, isLowPriority: Bool, settings: NotificationPreferences) -> NotificationDecision {
        if isLowPriority {
            return .suppress(.lowPriority)
        }
        if isMutedByLabel {
            return .suppress(.mutedByLabel)
        }
        guard settings.showsNotifications else {
            return .suppress(.notificationsOff)
        }
        return .post(playsSound: settings.playsSound)
    }
}
