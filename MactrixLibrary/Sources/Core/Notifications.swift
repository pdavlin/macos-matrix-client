#if os(macOS)
    import AppKit
#endif
import MatrixRustSDK
import Models
import OSLog
import UserNotifications
import Utils

// This class is Sendable because MatrixRustSDK.SyncNotificationListener requires it to be so
@MainActor @Observable public final class MatrixNotifications: NSObject {
    /// The `userInfo` key of the room id. The local notifications and the
    /// MATRIX-89 Notification Service Extension both set it.
    public nonisolated static let roomIDUserInfoKey = NotificationTarget.roomIdKey

    /// The `userInfo` key that marks a snooze end or a reminder
    /// (MATRIX-207). It shows even for the chat on screen (MATRIX-215).
    public nonisolated static let reminderUserInfoKey = NotificationTarget.reminderKey

    /// The room of the last notification click, until a Mac window opens
    /// it. MATRIX-287: the iOS app does not read it; its notification
    /// delegate keeps a tap in the app model.
    public var selectedRoomId: String?

    /// MATRIX-215: the key window's state, or nil when no Mactrix window is
    /// key. The app sets it when the key window changes. While Mactrix is
    /// active, a message for the chat that this window shows does not show
    /// as a notification (`NotificationPresentation`).
    @ObservationIgnored public weak var keyWindow: WindowState?

    /// MATRIX-298: the scenes of the iOS app, each with its screen and its
    /// in-app banner. A message push that arrives while the app is open
    /// goes to them and not to the system. The Mac does not use it.
    @ObservationIgnored public let inAppMessages = InAppMessageCenter()

    /// MATRIX-298: the chat-list row of the chat that shows a room: the
    /// merged chat's, or the room's. The in-app banner draws its name and
    /// avatar. `startSync()` sets it.
    @ObservationIgnored public var chatRow: @MainActor (String) -> ChatListRowModel? = { _ in nil }

    /// MATRIX-77: rooms whose every label is muted. Mactrix shows no
    /// notification for them; push rules and other clients are untouched.
    @ObservationIgnored var labelMutedRoomIds: Set<String> = []

    /// MATRIX-272: whether a room has the low priority tag, read for each
    /// message notification, so a tag change applies at once. A Low
    /// Priority room shows no message notification. Defaults to no room;
    /// `MatrixClient.startSync()` sets it to `MatrixClient.isLowPriority(roomId:)`.
    @ObservationIgnored public var isLowPriority: @MainActor (String) async -> Bool = { _ in false }

    /// MATRIX-117: the store that holds Settings > Notifications. Read for
    /// each notification, so a change in Settings applies at once.
    @ObservationIgnored private let settingsStore: UserDefaults

    /// MATRIX-144: the account's merged chats, read for each notification. A
    /// message from a member room then shows with the merged chat's name and
    /// stacks with its siblings (`MergedNotificationRemap`). Defaults to no
    /// merges, which shows every notification as before MATRIX-144; the M2.5
    /// integration story sets it to the merged-chats model's document.
    @ObservationIgnored public var mergedChats: @MainActor () -> MergedChatDocument = { MergedChatDocument() }

    /// MATRIX-221: the layer that runs Reply, Mark as Read, and Remind in 1
    /// Hour. `startSync()` sets it and `reset()` clears it. While it is nil,
    /// an action does nothing.
    @ObservationIgnored public var actionPerformer: (any NotificationActionPerformer)?

    /// MATRIX-146: the account data of a Mac communication notification
    /// (avatars, own user ID). `startSync()` sets it. While it is nil, a
    /// message notification still donates its intent, without pictures.
    /// The iOS app does not read it.
    @ObservationIgnored public weak var communicationSource: (any CommunicationNotificationSource)?

    /// MATRIX-317: the notifications of sync, at most one for each chat and
    /// answer.
    @ObservationIgnored let syncQueue: SyncNotificationQueue
    /// The SDK client, for the unread counts and the receipts. `startSync()`
    /// sets it.
    @ObservationIgnored var client: @MainActor () -> (any ClientProtocol)? = { nil }
    @ObservationIgnored private var streamTask: Task<Void, Never>?
    private static let memoryKey = "syncNotificationMemory"

    /// - Parameter settingsStore: the defaults store that Settings >
    ///   Notifications writes with `@AppStorage`.
    public init(settingsStore: UserDefaults = .standard) {
        self.settingsStore = settingsStore
        syncQueue = SyncNotificationQueue(
            memory: settingsStore.data(forKey: Self.memoryKey).flatMap { try? JSONDecoder().decode(SyncNotificationMemory.self, from: $0) },
            save: { settingsStore.set($0.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.memoryKey) }
        )
        super.init()
        #if os(macOS)
            UNUserNotificationCenter.current().delegate = self
            // MATRIX-221: the actions of a message notification. MATRIX-286:
            // and of a message in a thread.
            UNUserNotificationCenter.current().setNotificationCategories(Self.categories)
        #endif
        // MATRIX-286: on iOS the app delegate is the notification center's
        // delegate from launch, before any session exists, and it forwards
        // to the session's `MatrixNotifications`. It also registers
        // `categories`.

        streamTask = Task { [weak self, syncQueue] in
            await syncQueue.run(.init(
                replyArrived: { self?.followThread(of: $0.notification, roomId: $0.roomId) },
                show: { await self?.sendNotification(notification: $0.notification, roomId: $0.roomId) ?? true },
                unreadCount: { try? await self?.client()?.getRoom(roomId: $0)?.roomInfo().numUnreadNotifications },
                receipts: { await self?.client()?.ownReceipts(in: $0, threadRoot: $1) ?? [] }
            ))
        }
    }

    deinit {
        syncQueue.finish()
    }
}

extension MatrixNotifications: @MainActor UNUserNotificationCenterDelegate {
    /// A click opens the chat. Reply, Mark as Read, and Remind in 1 Hour
    /// (MATRIX-221) run in the background: they open no window, and they
    /// need no window that shows the chat. macOS waits until this method
    /// returns, so each action is done or queued by then. MATRIX-255: on
    /// iOS a reply is sent by then.
    public func userNotificationCenter(_: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let target = NotificationTarget(userInfo: response.notification.request.content.userInfo)
        let action = NotificationAction(
            identifier: response.actionIdentifier,
            defaultIdentifier: UNNotificationDefaultActionIdentifier,
            userText: (response as? UNTextInputNotificationResponse)?.userText
        )
        Logger.notification.info(
            "Notification delegate didReceive \(response.actionIdentifier, privacy: .public): \(target?.roomId ?? "<no room id>")"
        )
        guard let target, let action else { return }
        await perform(action, on: target)
    }

    /// Runs the action of a notification response (MATRIX-255: a test
    /// cannot make a response).
    func perform(_ action: NotificationAction, on target: NotificationTarget) async {
        if action == .open {
            selectedRoomId = target.roomId
            return
        }
        // MATRIX-286: Unfollow Thread needs the SDK client only, not the
        // sync or the performer, so it runs in a background launch too.
        if action == .unfollowThread {
            await ThreadFollowStore.shared.unfollow(from: target)
            return
        }
        guard let actionPerformer else {
            Logger.notification.error("notification action for \(target.roomId): the account is not ready")
            return
        }
        await NotificationActionRouter.perform(action, on: target, merges: mergedChats(), now: .now, performer: actionPerformer)
    }

    #if os(macOS)
        /// MATRIX-215: what macOS shows for a notification that arrives while
        /// Mactrix is active. Without this method macOS shows nothing.
        public func userNotificationCenter(
            _: UNUserNotificationCenter,
            willPresent notification: UNNotification
        ) async -> UNNotificationPresentationOptions {
            let userInfo = notification.request.content.userInfo
            let shows = NotificationPresentation.shows(
                roomId: userInfo[Self.roomIDUserInfoKey] as? String,
                isReminder: userInfo[Self.reminderUserInfoKey] as? Bool ?? false,
                appIsActive: NSApp.isActive,
                keyWindowSelection: keyWindow?.chatSelection,
                document: mergedChats()
            )
            return shows ? [.banner, .list, .sound] : []
        }
    #else
        /// MATRIX-298: what iOS shows for a push that arrives while the app
        /// is in the foreground. A message push shows nothing in the
        /// system: each active scene shows the in-app banner or not
        /// (`NotificationPresentation.foreground`). This push is the only
        /// source of the banner; sync makes none.
        ///
        /// The content is the one that the Notification Service Extension
        /// wrote: the title is the chat, the subtitle the sender in a
        /// group, the body the text, and `userInfo` the target. It has no
        /// picture: the avatar comes from the chat's row.
        public func userNotificationCenter(
            _: UNUserNotificationCenter,
            willPresent notification: UNNotification
        ) async -> UNNotificationPresentationOptions {
            let content = notification.request.content
            let push = await foregroundPush(content)
            let document = mergedChats()
            let presentation = inAppMessages.presentation(of: push, document: document)
            Logger.notification.info(
                "foreground push for \(push.target?.roomId ?? "<no room id>"): \(String(describing: presentation), privacy: .public)"
            )
            switch presentation {
            case .system:
                return [.banner, .list, .sound]
            case .systemListOnly:
                return [.list]
            case .app:
                if let message = inAppMessage(content, for: push) {
                    inAppMessages.show(message, for: push, document: document)
                }
                return []
            }
        }
    #endif
}

#if !os(macOS)
    extension MatrixNotifications {
        /// The facts of a push that decide where it shows. A push that the
        /// extension could not rewrite has Sygnal's room and event only. The
        /// low priority tag and the label mute are read here too: such a
        /// push, and a change that the extension does not know yet, have no
        /// passive level.
        func foregroundPush(_ content: UNNotificationContent) async -> ForegroundPush {
            let target = NotificationTarget(userInfo: content.userInfo)
                ?? PushNotificationPayload(userInfo: content.userInfo).map { NotificationTarget(roomId: $0.roomID, eventId: $0.eventID) }
            var isQuiet = content.interruptionLevel == .passive
            if let target, !isQuiet {
                isQuiet = labelMutedRoomIds.contains(target.roomId)
                if !isQuiet { isQuiet = await isLowPriority(target.roomId) }
            }
            return ForegroundPush(
                target: target,
                isReminder: content.userInfo[Self.reminderUserInfoKey] as? Bool ?? false,
                isQuiet: isQuiet
            )
        }

        /// The in-app banner of a push. A chat that the account does not
        /// know yet has the push's title as its name.
        func inAppMessage(_ content: UNNotificationContent, for push: ForegroundPush) -> InAppMessage? {
            guard let target = push.target else { return nil }
            return InAppMessage(
                target: target,
                chat: chatRow(target.roomId) ?? ChatListRowModel(id: target.roomId, title: content.title, isDirect: true),
                sender: content.subtitle,
                text: content.body
            )
        }
    }
#endif

extension MatrixNotifications {
    /// The notification categories of this platform
    /// (`NotificationAction.categoryActionIdentifiers(on:)`): a message, and
    /// a message in a thread. No action has the `.foreground` option, so
    /// none of them brings the app forward.
    ///
    /// - macOS: Reply, Mark as Read, Remind in 1 Hour (MATRIX-221).
    /// - iOS: Reply and Mark as Read (MATRIX-255). The Notification Service
    ///   Extension sets the category of a push.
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
            UNTextInputNotificationAction(
                identifier: identifier,
                title: "Reply",
                options: [],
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
}

extension MatrixNotifications: MatrixRustSDK.SyncNotificationListener {
    public nonisolated func onNotification(notification: MatrixRustSDK.NotificationItem, roomId: String) {
        syncQueue.onNotification(notification: notification, roomId: roomId)
    }
}

public extension MatrixNotifications {
    /// MATRIX-286: a mention in a thread follows the thread, also in a chat
    /// that shows no banner. It does not wait for the server.
    func followThread(of notification: MatrixRustSDK.NotificationItem, roomId: String) {
        guard case let .timeline(event: event) = notification.event else { return }
        ThreadFollowStore.shared.notificationArrived(
            roomId: roomId,
            threadRoot: event.threadRootEventId() ?? notification.threadId,
            hasMention: notification.hasMention
        )
    }

    /// - Returns: false when the message shows nothing because its thread is
    ///   not followed. Then another message of the chat can show.
    func sendNotification(notification: MatrixRustSDK.NotificationItem, roomId: String) async -> Bool {
        let decision = await NotificationDecision.decide(
            isMutedByLabel: labelMutedRoomIds.contains(roomId),
            isLowPriority: isLowPriority(roomId),
            settings: NotificationPreferences(defaults: settingsStore)
        )
        let playsSound: Bool
        switch decision {
        case .post(playsSound: let withSound):
            playsSound = withSound
        case .suppress(.lowPriority):
            Logger.notification.debug("skipping notification from room \(roomId): low priority")
            return true
        case .suppress(.mutedByLabel):
            Logger.notification.debug("skipping notification from room \(roomId): muted by label")
            return true
        case .suppress(.notificationsOff):
            Logger.notification.debug("skipping notification from room \(roomId): notifications are off in Settings")
            return true
        }

        // MATRIX-261: no banner for a reply in a thread that the account does
        // not follow, as the server's push rules decide for the phone. It
        // does nothing while the server's MSC4306 support is not known.
        if case let .timeline(event: event) = notification.event {
            let shows = await ThreadFollowStore.shared.bannerShows(
                roomId: roomId,
                threadRoot: event.threadRootEventId() ?? notification.threadId,
                hasMention: notification.hasMention
            )
            guard shows else {
                Logger.notification.debug("skipping notification from room \(roomId): thread not followed")
                return false
            }
        }

        let content = UNMutableNotificationContent()
        let remap = mergedRemap(for: notification, roomId: roomId)
        content.title = remap?.title ?? notificationTitle(for: notification)
        if let threadIdentifier = remap?.threadIdentifier {
            content.threadIdentifier = threadIdentifier
        }
        Self.applyBody(of: notification.summary(roomID: roomId), to: content)
        content.sound = playsSound ? UNNotificationSound.default : nil
        if case let .timeline(event: event) = notification.event {
            content.userInfo = NotificationTarget(
                roomId: roomId,
                eventId: event.eventId(),
                threadRoot: event.threadRootEventId() ?? notification.threadId
            ).userInfo
            // MATRIX-221: Reply, Mark as Read, Remind in 1 Hour on the Mac.
            // MATRIX-255: Reply and Mark as Read on iOS. MATRIX-286: and
            // Unfollow Thread for a message in a thread. An invite gets none
            // of them.
            let threadRoot = event.threadRootEventId() ?? notification.threadId
            content.categoryIdentifier = NotificationAction.categoryIdentifier(threadRoot: threadRoot)
        } else {
            content.userInfo = NotificationTarget(roomId: roomId).userInfo
        }
        #if os(macOS)
            // MATRIX-146: the sender's avatar, and the chat's name and image
            // for a group or a merged chat. An invite has no remap.
            if case let .timeline(event: event) = notification.event, let remap {
                let communication = await communicationContent(
                    for: content,
                    notification: notification,
                    senderId: event.senderId(),
                    roomId: roomId,
                    remap: remap
                )
                await post(communication, roomId: roomId)
                return true
            }
        #endif
        await post(content, roomId: roomId)
        return true
    }

    /// Posts a local notification that no Matrix event carries: a snooze
    /// end or a reminder (MATRIX-207). Settings > Notifications applies; a
    /// click opens `roomId`. The user set it, so it shows in a Low Priority
    /// chat too (MATRIX-272).
    func postLocalNotification(title: String, body: String, roomId: String) async {
        let decision = NotificationDecision.decide(
            isMutedByLabel: false,
            isLowPriority: false,
            settings: NotificationPreferences(defaults: settingsStore)
        )
        guard case let .post(playsSound) = decision else {
            Logger.notification.debug("skipping local notification for \(roomId): notifications are off in Settings")
            return
        }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = playsSound ? UNNotificationSound.default : nil
        content.userInfo = [Self.roomIDUserInfoKey: roomId, Self.reminderUserInfoKey: true]
        await post(content, roomId: roomId)
    }

    /// MATRIX-215: the one path to macOS for every notification, a message
    /// or a local one. The permission is asked once per launch
    /// (`NotificationPermissionModel`), not for each notification, and read
    /// before each one: while macOS blocks notifications, nothing posts and
    /// nothing logs above debug level.
    private func post(_ content: UNMutableNotificationContent, roomId: String) async {
        let permissions = NotificationPermissionModel.shared
        await permissions.requestAuthorizationOnce()
        guard await permissions.refresh() == .allowed else {
            Logger.notification.debug("skipping notification from room \(roomId): macOS does not allow notifications")
            return
        }

        Logger.notification.debug("sending notification from room \(roomId)")
        content.interruptionLevel = .timeSensitive
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 0.01, repeats: false)
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: trigger)
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            Logger.notification.error("failed to schedule notification: \(error)")
        }
    }

    /// MATRIX-221: removes the delivered message notifications of
    /// `roomIds`, for Mark as Read. A snooze end or a reminder stays.
    func removeDeliveredMessageNotifications(roomIds: [String]) async {
        let center = UNUserNotificationCenter.current()
        let delivered = await center.deliveredNotifications()
        let identifiers = NotificationTarget.messageNotificationIdentifiers(
            in: delivered.map { ($0.request.identifier, $0.request.content.userInfo) },
            roomIds: Set(roomIds)
        )
        guard !identifiers.isEmpty else { return }
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
    }

    func notificationTitle(for notification: NotificationItem) -> String {
        switch notification.event {
        case let .invite(sender: sender):
            return "\(sender) invited you to a room"
        case let .timeline(event: event):
            let sender = notification.senderInfo.displayName ?? event.senderId()
            return MergedNotificationRemap.title(senderDisplayName: sender, chatName: notification.roomInfo.displayName)
        }
    }

    /// MATRIX-144: the merged-chat presentation of a message notification, or
    /// nil for an invite. An invite is never for a member room (members are
    /// joined rooms), so it keeps its own title.
    ///
    /// - Parameters:
    ///   - notification: the SDK notification.
    ///   - roomId: the room it comes from.
    /// - Returns: the title and thread identifier to use.
    func mergedRemap(for notification: NotificationItem, roomId: String) -> MergedNotificationRemap? {
        guard case let .timeline(event: event) = notification.event else { return nil }
        return MergedNotificationRemap.remap(
            roomId: roomId,
            roomDisplayName: notification.roomInfo.displayName,
            senderDisplayName: notification.senderInfo.displayName ?? event.senderId(),
            document: mergedChats()
        )
    }

    /// MATRIX-294: puts the preview of a message notification in
    /// `content.body`. The subtitle stays empty: macOS sets the title and
    /// subtitle of a communication notification (MATRIX-146) from its
    /// intent, so a preview there does not show.
    ///
    /// A message has the text of the iOS push banner
    /// (`NotificationDisplay.text(for:)`). An invite has "Room <name>": its
    /// title already says "<sender> invited you to a room", so the iOS text
    /// "Invited you" would repeat the title and hide the room's name.
    nonisolated static func applyBody(of summary: NotificationSummary, to content: UNMutableNotificationContent) {
        if case .invite = summary.body {
            content.body = "Room \(summary.roomDisplayName)"
        } else {
            content.body = NotificationDisplay.text(for: summary.body)
        }
    }
}
