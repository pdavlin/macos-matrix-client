import Foundation
import Intents
import MatrixRustSDK
import Models
import OSLog
import UserNotifications
import Utils

/// MATRIX-89: the Notification Service Extension's lookup of a pushed event.
///
/// MATRIX-284: the lookup also applies the Mac's client gate
/// (`NotificationDecision`) and makes the banner a communication
/// notification: the sender's picture, and for a group chat the group's name
/// and picture.
public enum PushNotificationContent {
    /// A resolved push: the banner text, how it shows, and what its
    /// communication notification needs.
    public struct Resolution {
        public let display: NotificationDisplay
        public let presentation: PushPresentation
        /// Nil for an invite, which shows as a plain banner.
        let plan: CommunicationNotificationPlan?
        /// The client that resolved the push, kept for the avatar downloads.
        let service: NotificationServiceClient
        /// MATRIX-286: the pushed message: its room, its event, and the
        /// root of its thread.
        let target: NotificationTarget
        /// MATRIX-255: the category of the push, or nil for an invite.
        let category: String?

        /// Whether the push shows as a banner. False: the Notification
        /// Center list only.
        public var showsBanner: Bool {
            guard case .banner = presentation else { return false }
            return true
        }

        /// Puts the resolved text and the presentation on `content`. A
        /// list-only push has no sound and the passive interruption level,
        /// so iOS shows no banner and does not light the screen.
        ///
        /// MATRIX-286: the target goes in its `userInfo`, which the app's
        /// notification delegate reads. MATRIX-255: a message gets the
        /// message category (Reply, Mark as Read), a message in a thread the
        /// thread category (and Unfollow Thread).
        public func apply(to content: UNMutableNotificationContent) {
            PushNotificationContent.apply(display, presentation: presentation, to: content)
            PushNotificationContent.apply(target, category: category, to: content)
        }
    }

    /// The text of `display` and the presentation on `content`.
    static func apply(_ display: NotificationDisplay, presentation: PushPresentation, to content: UNMutableNotificationContent) {
        content.title = display.title
        content.subtitle = display.subtitle
        content.body = display.body
        content.threadIdentifier = display.threadIdentifier
        switch presentation {
        case let .banner(playsSound):
            content.sound = playsSound ? .default : nil
        case .listOnly:
            content.sound = nil
            content.interruptionLevel = .passive
        }
    }

    /// MATRIX-286: the target's keys in `userInfo`. The other keys of the
    /// push stay. MATRIX-255: and the category. Nil (an invite) removes the
    /// fallback's message category, so the push has no actions.
    static func apply(_ target: NotificationTarget, category: String?, to content: UNMutableNotificationContent) {
        for (key, value) in target.userInfo {
            content.userInfo[key] = value
        }
        content.categoryIdentifier = category ?? ""
    }

    /// MATRIX-255: the push's own room and event, and the message category,
    /// on the content that shows when the extension cannot resolve the
    /// event. The push can be a message in a thread or an invite: the
    /// extension does not know. The message category is the guess: Mark as
    /// Read is right for each, and a Reply goes to the room's main timeline.
    public static func applyFallback(_ payload: PushNotificationPayload, to content: UNMutableNotificationContent) {
        apply(
            NotificationTarget(roomId: payload.roomID, eventId: payload.eventID),
            category: NotificationAction.messageCategoryIdentifier,
            to: content
        )
    }

    /// Resolves the pushed event with the SDK, or returns `nil` if the
    /// extension must keep the generic content of the push.
    ///
    /// `.eventFilteredOut` and `.eventRedacted` also return `nil`. To remove a
    /// notification, the extension needs the
    /// `com.apple.developer.usernotifications.filtering` entitlement, which
    /// this app does not have. So those pushes show the generic content.
    @MainActor
    public static func resolve(_ payload: PushNotificationPayload) async -> Resolution? {
        do {
            let service = try await MatrixClient.notificationServiceClient()
            let status = try await service.notificationClient.getNotification(roomId: payload.roomID, eventId: payload.eventID)
            switch status {
            case let .event(item):
                let decision = await gateDecision(client: service.client, roomID: payload.roomID)
                return Resolution(
                    display: NotificationDisplay(summary: item.summary(roomID: payload.roomID)),
                    presentation: PushPresentation.presentation(decision: decision, isNoisy: item.isNoisy),
                    plan: item.communicationPlan(roomID: payload.roomID),
                    service: service,
                    target: item.target(roomID: payload.roomID, eventID: payload.eventID),
                    category: item.categoryIdentifier
                )
            case .eventNotFound:
                Logger.notification.warning("push: event not found, showing the generic content")
            case .eventFilteredOut:
                Logger.notification.info("push: event filtered out by the push rules, showing the generic content")
            case .eventRedacted:
                Logger.notification.info("push: event redacted, showing the generic content")
            }
        } catch {
            Logger.notification.error("push: failed to resolve the event: \(String(describing: error), privacy: .public)")
        }
        return nil
    }

    /// MATRIX-284: the Mac's client gate for a push, from the inputs the
    /// extension can read in the App Group store:
    /// - The low priority tag: the room's info in the SDK store.
    /// - The label mute: the labels account data in the SDK store, as the
    ///   app last synced it.
    /// - Settings > Notifications: not an input. The iOS app has no such
    ///   settings (iOS Settings > Notifications > Round turns banners and
    ///   sounds off), and the Mac's switches are in the Mac's own defaults.
    ///   The gate uses the defaults: show, with sound.
    ///
    /// A read that fails counts as not low priority and not muted: the push
    /// shows.
    @MainActor
    static func gateDecision(client: any ClientProtocol, roomID: String) async -> NotificationDecision {
        var isLowPriority = false
        do {
            if let room = try client.getRoom(roomId: roomID) {
                isLowPriority = try await room.roomInfo().isLowPriority
            }
        } catch {
            Logger.notification.error("push: low priority read failed: \(String(describing: error), privacy: .public)")
        }
        var isMutedByLabel = false
        do {
            let labels = try await ChatLabelDocument.read(client.accountData(eventType: ChatLabelDocument.eventType))
            isMutedByLabel = labels.document.labelMutedRoomIds.contains(roomID)
        } catch {
            Logger.notification.error("push: labels read failed: \(String(describing: error), privacy: .public)")
        }
        return NotificationDecision.decide(
            isMutedByLabel: isMutedByLabel,
            isLowPriority: isLowPriority,
            settings: NotificationPreferences()
        )
    }

    /// MATRIX-284: `content` as a communication notification for
    /// `resolution`. The avatars load within
    /// `PushAvatarBudget.timeout(elapsed:)`; with no time left the
    /// notification has no pictures. A picture that does not load in time
    /// is left out. If the system refuses the intent, returns `content`.
    ///
    /// - Parameter elapsed: the time since the push arrived.
    @MainActor
    public static func communicationContent(
        for content: UNNotificationContent,
        resolution: Resolution,
        elapsed: Duration
    ) async -> UNNotificationContent {
        await communicationContent(for: content, resolution: resolution, avatarTimeout: PushAvatarBudget.timeout(elapsed: elapsed))
    }

    @MainActor
    static func communicationContent(
        for content: UNNotificationContent,
        resolution: Resolution,
        avatarTimeout: Duration?
    ) async -> UNNotificationContent {
        guard let plan = resolution.plan else { return content }
        let client = resolution.service.client
        let load: @MainActor @Sendable (String) async -> Data? = { url in
            await NotificationAvatar.thumbnail(client: client, mxcUrl: url)
        }
        var senderData: Data?
        var groupData: Data?
        if let avatarTimeout {
            async let sender = NotificationAvatar.data(plan.senderAvatarUrl, within: avatarTimeout, load: load)
            async let group = NotificationAvatar.data(plan.groupAvatarUrl, within: avatarTimeout, load: load)
            (senderData, groupData) = await (sender, group)
        }
        let intent = MatrixNotifications.intent(
            for: plan,
            body: content.body,
            ownUserId: try? client.userId(),
            senderImage: senderData.map { INImage(imageData: $0) },
            groupImage: groupData.map { INImage(imageData: $0) }
        )
        return await MatrixNotifications.applying(intent, to: content)
    }
}

extension NotificationItem {
    /// MATRIX-286: the pushed message, with the root of its thread. An
    /// invite is in no thread.
    func target(roomID: String, eventID: String) -> NotificationTarget {
        guard case let .timeline(event: event) = event else { return NotificationTarget(roomId: roomID, eventId: eventID) }
        return NotificationTarget(roomId: roomID, eventId: eventID, threadRoot: event.threadRootEventId() ?? threadId)
    }

    /// MATRIX-255: the category of a pushed message, with its actions. An
    /// invite has none.
    var categoryIdentifier: String? {
        guard case let .timeline(event: event) = event else { return nil }
        return NotificationAction.categoryIdentifier(threadRoot: event.threadRootEventId() ?? threadId)
    }

    /// MATRIX-284: the communication plan of a pushed message, or nil for
    /// an invite. The extension does not read merged chats: the push shows
    /// the room, as its title does.
    func communicationPlan(roomID: String) -> CommunicationNotificationPlan? {
        guard case let .timeline(event: event) = event else { return nil }
        let senderId = event.senderId()
        return CommunicationNotificationPlan.plan(
            room: .init(id: roomID, avatarUrl: roomInfo.avatarUrl, isDirect: roomInfo.isDirect),
            sender: .init(id: senderId, displayName: senderInfo.displayName, avatarUrl: senderInfo.avatarUrl),
            remap: MergedNotificationRemap.remap(
                roomId: roomID,
                roomDisplayName: roomInfo.displayName,
                senderDisplayName: senderInfo.displayName ?? senderId,
                document: MergedChatDocument()
            ),
            avatarUrl: { _ in nil }
        )
    }

    /// The SDK-free summary that `NotificationDisplay` formats.
    func summary(roomID: String) -> NotificationSummary {
        let sender: String
        let body: NotificationSummary.Body
        switch event {
        case let .invite(sender: inviter):
            sender = senderInfo.displayName ?? inviter
            body = .invite
        case let .timeline(event: timelineEvent):
            sender = senderInfo.displayName ?? timelineEvent.senderId()
            body = Self.body(of: timelineEvent)
        }
        return NotificationSummary(
            roomID: roomID,
            roomDisplayName: roomInfo.displayName,
            isDirect: roomInfo.isDirect,
            senderDisplayName: sender,
            body: body,
            isNoisy: isNoisy
        )
    }

    private static func body(of event: TimelineEvent) -> NotificationSummary.Body {
        guard let content = try? event.content() else { return .other }
        switch content {
        case let .messageLike(content: messageLike):
            switch messageLike {
            case let .roomMessage(messageType: messageType, inReplyToEventId: _):
                return body(of: messageType)
            case .roomEncrypted:
                return .encrypted
            case .sticker:
                return .sticker
            case .poll:
                return .poll
            default:
                return .other
            }
        case .state:
            return .other
        }
    }

    private static func body(of messageType: MessageType) -> NotificationSummary.Body {
        switch messageType {
        case let .text(content: content):
            .text(content.displayBody)
        case let .notice(content: content):
            .text(content.body)
        case let .emote(content: content):
            .text(content.body)
        case .image, .gallery:
            .image
        case .video:
            .video
        case .audio:
            .audio
        case .file:
            .file
        case .location:
            .location
        case let .other(msgtype: _, body: body):
            .text(body)
        }
    }
}
