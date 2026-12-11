import Foundation
import Intents
import MatrixRustSDK
import Models
import OSLog
import Synchronization
import UserNotifications

/// MATRIX-146: what a communication notification reads from the account.
/// `MatrixClient` is the live source; `startSync()` sets it.
@MainActor public protocol CommunicationNotificationSource: AnyObject, Sendable {
    /// The account's Matrix user ID, or nil.
    var notificationOwnUserId: String? { get }
    /// The avatar of a room that the notification does not describe: an
    /// other member room of a merged chat. Nil when it has none.
    func notificationAvatarUrl(forRoomId roomId: String) -> String?
    /// The bytes of a small picture for an mxc URL, or nil on failure.
    func notificationAvatarData(mxcUrl: String) async -> Data?
}

/// The result of an operation, or nil when `timeout` ends first. It
/// returns at the timeout also when the operation ignores cancellation,
/// which a task group cannot do.
enum TimeLimit {
    static func value<T: Sendable>(
        within timeout: Duration,
        _ operation: @escaping @MainActor @Sendable () async -> T?
    ) async -> T? {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            let work = Task { @MainActor in await once.resume(operation()) }
            Task {
                try? await Task.sleep(for: timeout)
                once.resume(nil)
                work.cancel()
            }
        }
    }

    private final class ResumeOnce<T: Sendable>: Sendable {
        private let continuation: Mutex<CheckedContinuation<T?, Never>?>

        init(_ continuation: CheckedContinuation<T?, Never>) {
            self.continuation = Mutex(continuation)
        }

        func resume(_ value: T?) {
            continuation.withLock { $0.take() }?.resume(returning: value)
        }
    }
}

extension MatrixClient: CommunicationNotificationSource {
    public var notificationOwnUserId: String? {
        try? client?.userId()
    }

    public func notificationAvatarUrl(forRoomId roomId: String) -> String? {
        chatListRow(forRoomId: roomId)?.avatarUrl
    }

    /// A 96 point square thumbnail at 2x, from the SDK's media store or
    /// the homeserver.
    public func notificationAvatarData(mxcUrl: String) async -> Data? {
        guard let client else { return nil }
        return await NotificationAvatar.thumbnail(client: client, mxcUrl: mxcUrl)
    }
}

/// The avatar pictures of a communication notification: the Mac's sync
/// listener (MATRIX-146) and the iOS Notification Service Extension
/// (MATRIX-284) load them the same way.
enum NotificationAvatar {
    /// The thumbnail's width and height in pixels: 96 points at 2x.
    static let pixelSize: UInt64 = 192

    /// A small square thumbnail of `mxcUrl`, from the SDK's media store or
    /// the homeserver. Nil on a failure, or when the server sends more than
    /// `PushAvatarBudget.maximumBytes` (the extension's memory limit).
    static func thumbnail(client: any ClientProtocol, mxcUrl: String) async -> Data? {
        do {
            let source = try MediaSource.fromUrl(url: mxcUrl)
            let data = try await client.getMediaThumbnail(mediaSource: source, width: pixelSize, height: pixelSize)
            guard data.count <= PushAvatarBudget.maximumBytes else {
                Logger.notification.error("notification avatar too large: \(data.count) bytes")
                return nil
            }
            return data
        } catch {
            Logger.notification.error("failed to load notification avatar: \(error)")
            return nil
        }
    }

    /// The bytes of `mxcUrl` from `load`, or nil when there is no URL, a
    /// failure, or no result within `timeout`.
    static func data(
        _ mxcUrl: String?,
        within timeout: Duration,
        load: @escaping @MainActor @Sendable (String) async -> Data?
    ) async -> Data? {
        guard let mxcUrl else { return nil }
        let data = await TimeLimit.value(within: timeout) { await load(mxcUrl) }
        if data == nil {
            Logger.notification.debug("notification avatar not loaded in time: \(mxcUrl)")
        }
        return data
    }
}

extension MatrixNotifications {
    /// The intent parameter that carries the group image.
    static let groupImageParameter = "speakableGroupName"

    /// The intent of `plan`. A group has two recipients, the account and
    /// the sender, because the system shows a group conversation only for
    /// more than one recipient. A DM has the account only. The Mac
    /// (MATRIX-146) and the iOS Notification Service Extension (MATRIX-284)
    /// use it.
    static func intent(
        for plan: CommunicationNotificationPlan,
        body: String,
        ownUserId: String?,
        senderImage: INImage?,
        groupImage: INImage?
    ) -> INSendMessageIntent {
        let sender = INPerson(
            personHandle: INPersonHandle(value: plan.senderId, type: .unknown),
            nameComponents: nil,
            displayName: plan.senderDisplayName,
            image: senderImage,
            contactIdentifier: nil,
            customIdentifier: plan.senderId
        )
        let meId = ownUserId ?? "me"
        let me = INPerson(
            personHandle: INPersonHandle(value: meId, type: .unknown),
            nameComponents: nil,
            displayName: nil,
            image: nil,
            contactIdentifier: nil,
            customIdentifier: meId,
            isMe: true
        )
        let intent = INSendMessageIntent(
            recipients: plan.isGroup ? [me, sender] : [me],
            outgoingMessageType: .outgoingMessageText,
            content: body,
            speakableGroupName: plan.groupName.map { INSpeakableString(spokenPhrase: $0) },
            conversationIdentifier: plan.conversationIdentifier,
            serviceName: nil,
            sender: sender,
            attachments: nil
        )
        if plan.isGroup, let groupImage {
            // The Swift overlay's key path form is unavailable on macOS;
            // the Objective-C method it wraps has the class's macOS 11
            // availability.
            intent.__setImage(groupImage, forParameterNamed: groupImageParameter)
        }
        return intent
    }

    /// Donates `intent` as an incoming message and returns `content`
    /// updated from it: a communication notification. If the system
    /// refuses the intent (for example, a build without the Communication
    /// Notifications entitlement), returns `content`.
    static func applying(_ intent: INSendMessageIntent, to content: UNNotificationContent) async -> UNNotificationContent {
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        do {
            try await interaction.donate()
        } catch {
            Logger.notification.error("failed to donate the message intent: \(error)")
        }
        do {
            return try content.updating(from: intent)
        } catch {
            Logger.notification.error("communication notification not applied: \(error)")
            return content
        }
    }
}

#if os(macOS)
    extension MatrixNotifications {
        /// How long a notification waits for its avatars. A picture that is
        /// not loaded by then is left out: an avatar never holds back or
        /// drops a notification.
        static let avatarTimeout: Duration = .milliseconds(1500)

        /// Picture bytes by mxc URL, so the next message of a chat shows
        /// its avatars at once.
        private static let avatarDataCache = NSCache<NSString, NSData>()

        /// MATRIX-146: `content` as a communication notification: the
        /// sender's avatar, and for a group or a merged chat the chat's name
        /// and image. Donates the message as an `INSendMessageIntent`. If
        /// macOS refuses the intent (for example, a build without the
        /// Communication Notifications entitlement), returns `content`.
        func communicationContent(
            for content: UNMutableNotificationContent,
            notification: NotificationItem,
            senderId: String,
            roomId: String,
            remap: MergedNotificationRemap
        ) async -> UNMutableNotificationContent {
            let source = communicationSource
            let plan = CommunicationNotificationPlan.plan(
                room: .init(id: roomId, avatarUrl: notification.roomInfo.avatarUrl, isDirect: notification.roomInfo.isDirect),
                sender: .init(
                    id: senderId,
                    displayName: notification.senderInfo.displayName,
                    avatarUrl: notification.senderInfo.avatarUrl
                ),
                remap: remap,
                avatarUrl: { source?.notificationAvatarUrl(forRoomId: $0) }
            )
            async let senderData = Self.avatarData(plan.senderAvatarUrl, source: source)
            async let groupData = Self.avatarData(plan.groupAvatarUrl, source: source)
            let intent = await Self.intent(
                for: plan,
                body: content.subtitle,
                ownUserId: source?.notificationOwnUserId,
                senderImage: senderData.map { INImage(imageData: $0) },
                groupImage: groupData.map { INImage(imageData: $0) }
            )
            let updated = await Self.applying(intent, to: content)
            return (updated.mutableCopy() as? UNMutableNotificationContent) ?? content
        }

        /// The picture bytes of `mxcUrl`, from the cache, else loaded within
        /// `avatarTimeout`. Nil when there is no URL, no source, a failure,
        /// or a timeout.
        private static func avatarData(_ mxcUrl: String?, source: (any CommunicationNotificationSource)?) async -> Data? {
            guard let mxcUrl, let source else { return nil }
            let key = NSString(string: mxcUrl)
            if let cached = avatarDataCache.object(forKey: key) {
                return cached as Data
            }
            let data = await NotificationAvatar.data(mxcUrl, within: avatarTimeout) { [weak source] url in
                await source?.notificationAvatarData(mxcUrl: url)
            }
            if let data {
                avatarDataCache.setObject(data as NSData, forKey: key)
            }
            return data
        }
    }
#endif
