import Core
import Foundation
import OSLog
import UserNotifications
import Utils

/// MATRIX-89: rewrites an APNs push with the decrypted sender and body.
///
/// Sygnal sends `event_id_only` pushes: a generic alert, `mutable-content`,
/// and the room and event identifiers. This extension resolves the event with
/// the SDK from the App Group store and replaces the generic text. Every path
/// delivers some content: the resolved text, or the generic text of the push.
/// The extension memory limit is about 24 MB: the only downloads are the
/// small avatar thumbnails of MATRIX-284.
///
/// MATRIX-244: the push also sets the app icon badge to the unread chat
/// count (`AppIconBadgeStore.badgeForPush(roomID:)`). The `event_id_only`
/// payload carries Synapse's `unread_count`, which this extension does not
/// use: it is not the Dock badge rule.
///
/// MATRIX-284: a message push is a communication notification: the sender's
/// picture, and for a group chat the group's name and picture. The pictures
/// are small thumbnails that load within `PushAvatarBudget`; without them
/// the banner shows as before. The Mac's client gate applies: a Low Priority
/// or label-muted chat's push goes to the Notification Center list only,
/// with no banner and no sound (`PushPresentation`).
final class NotificationService: UNNotificationServiceExtension {
    private let delivery = NotificationDelivery()

    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "io.davlin.matrixclient.ios.notifications",
        category: "notification-service"
    )

    override func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        let arrival = ContinuousClock.now
        let fallback = (request.content.mutableCopy() as? UNMutableNotificationContent) ?? UNMutableNotificationContent()
        // A push arrives only for an event that the push rules say to notify.
        fallback.sound = .default

        guard let payload = PushNotificationPayload(userInfo: request.content.userInfo) else {
            Self.logger.error("push without a valid room_id and event_id: showing the generic content")
            delivery.start(contentHandler: contentHandler, fallback: fallback)
            delivery.finish(with: nil)
            return
        }

        fallback.threadIdentifier = payload.roomID
        // The keys that `MatrixNotifications` reads when the user taps a
        // notification or one of its actions. MATRIX-255: and the message
        // category, so a long press shows Reply and Mark as Read.
        PushNotificationContent.applyFallback(payload, to: fallback)
        // MATRIX-244: the unread chat count, from the app's last count and
        // this push's chat. No snapshot (the app has not counted yet) leaves
        // the badge as it is.
        if let badge = AppIconBadgeStore.shared?.badgeForPush(roomID: payload.roomID) {
            fallback.badge = NSNumber(value: badge)
        }
        delivery.start(contentHandler: contentHandler, fallback: fallback)

        let delivery = delivery
        delivery.setLookup(Task { @MainActor in
            guard let resolution = await PushNotificationContent.resolve(payload) else {
                delivery.finish(with: nil)
                return
            }
            // The text first: if the time ends while the pictures load, the
            // banner still shows the resolved text.
            guard let attempt = delivery.apply(resolution) else { return }
            guard resolution.showsBanner, !Task.isCancelled else {
                delivery.finish(with: nil)
                return
            }
            let content = await PushNotificationContent.communicationContent(
                for: attempt,
                resolution: resolution,
                elapsed: ContinuousClock.now - arrival
            )
            delivery.finish(with: content)
        })
    }

    override func serviceExtensionTimeWillExpire() {
        Self.logger.warning("extension time expired: showing the best content so far")
        delivery.cancelLookup()
        delivery.finish(with: nil)
    }
}

/// Calls the content handler exactly once, from whichever path finishes first:
/// the lookup or `serviceExtensionTimeWillExpire`. The system can call the
/// extension on any thread, so a lock guards the state.
private final class NotificationDelivery: @unchecked Sendable {
    private let lock = NSLock()
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var bestAttempt: UNMutableNotificationContent?
    private var lookup: Task<Void, Never>?

    func start(contentHandler: @escaping (UNNotificationContent) -> Void, fallback: UNMutableNotificationContent) {
        lock.withLock {
            self.contentHandler = contentHandler
            bestAttempt = fallback
        }
    }

    func setLookup(_ task: Task<Void, Never>) {
        lock.withLock { lookup = task }
    }

    func cancelLookup() {
        lock.withLock { lookup }?.cancel()
    }

    /// Applies the resolved text and presentation to the best attempt, and
    /// returns a copy of it, or nil when the content was delivered already.
    func apply(_ resolution: PushNotificationContent.Resolution) -> UNNotificationContent? {
        lock.withLock {
            guard let content = bestAttempt else { return nil }
            resolution.apply(to: content)
            return content.copy() as? UNNotificationContent
        }
    }

    /// Delivers `content`, or the best attempt when it is nil. Calls after
    /// the first do nothing.
    func finish(with content: UNNotificationContent?) {
        let delivery: (handler: (UNNotificationContent) -> Void, content: UNNotificationContent)? = lock.withLock {
            guard let handler = contentHandler, let best = bestAttempt else { return nil }
            contentHandler = nil
            bestAttempt = nil
            lookup = nil
            return (handler, content ?? best)
        }
        guard let delivery else { return }
        delivery.handler(delivery.content)
    }
}
