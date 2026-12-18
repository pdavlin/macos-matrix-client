import Foundation
import Models
import OSLog
import UserNotifications

// The notification categories and their actions (MATRIX-221, MATRIX-286,
// MATRIX-255), out of Notifications.swift for its length.

extension MatrixNotifications {
    /// The notification categories of this platform
    /// (`NotificationAction.categoryActionIdentifiers(on:)`): a message, and
    /// a message in a thread. No action has the `.foreground` option, so
    /// none of them brings the app forward.
    ///
    /// - macOS: Reply, Mark as Read, Remind in 1 Hour (MATRIX-221).
    /// - iOS: Reply and Mark as Read (MATRIX-255). The Notification Service
    ///   Extension sets the category of a push. Reply has the
    ///   `.authenticationRequired` option.
    ///
    /// A message in a thread also has Unfollow Thread (MATRIX-286).
    public nonisolated static var categories: Set<UNNotificationCategory> {
        Set(NotificationAction.categoryActionIdentifiers(on: .current).map { identifier, actions in
            category(identifier, actions: actions.compactMap(action(identifier:)))
        })
    }

    /// The action of an identifier in `NotificationAction`.
    private nonisolated static func action(identifier: String) -> UNNotificationAction? {
        switch identifier {
        case NotificationAction.replyIdentifier:
            // MATRIX-255: on a locked iPhone, a reply needs Face ID or the
            // passcode before it goes out.
            UNTextInputNotificationAction(
                identifier: identifier,
                title: "Reply",
                options: NotificationPlatform.current == .iOS ? [.authenticationRequired] : [],
                textInputButtonTitle: "Send",
                textInputPlaceholder: "Message"
            )
        case NotificationAction.markAsReadIdentifier:
            UNNotificationAction(identifier: identifier, title: "Mark as Read", options: [])
        case NotificationAction.remindInOneHourIdentifier:
            UNNotificationAction(identifier: identifier, title: "Remind in 1 Hour", options: [])
        case NotificationAction.unfollowThreadIdentifier:
            // MATRIX-286: the title is the Follow control's, so the app uses
            // one term for the action.
            UNNotificationAction(
                identifier: identifier,
                title: ThreadFollowControl.unfollowTitle,
                options: [],
                icon: UNNotificationActionIcon(systemImageName: "bell.slash")
            )
        default:
            nil
        }
    }

    private nonisolated static func category(_ identifier: String, actions: [UNNotificationAction]) -> UNNotificationCategory {
        UNNotificationCategory(identifier: identifier, actions: actions, intentIdentifiers: [], options: [])
    }

    /// MATRIX-255: "Reply not sent" with the typed text, when no session or
    /// no notification layer can post it (`postLocalNotification`). It
    /// posts at once through the notification center. A tap opens the
    /// chat, and Mark as Read does not remove it, as for a reminder.
    public nonisolated static func postReplyNotSent(_ text: String, roomId: String) async {
        let content = UNMutableNotificationContent()
        content.title = "Reply not sent"
        content.body = text
        content.sound = .default
        content.userInfo = [roomIDUserInfoKey: roomId, reminderUserInfoKey: true]
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            Logger.notification.error("failed to post Reply not sent: \(error)")
        }
    }
}
