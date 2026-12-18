import Foundation
import MatrixRustSDK
import Models
import OSLog

/// One start of sync for one session (MATRIX-304).
///
/// The start waits many times, and the session can end at each wait: the
/// homeserver rejects the token, or the user signs out. `MatrixClient.reset()`
/// then sets `MatrixClient.client` to nil. The start used that property after
/// its waits, and the app stopped with a nil error.
///
/// So the start is a type of its own:
///
/// - `client` is the session's SDK client, and it is never nil. The optional
///   `MatrixClient.client` is not in scope.
/// - Each wait goes through `step(_:)`, which throws when the session ended.
///   Use it for each new wait too. No listener, model, or badge then starts
///   for a session that is gone.
/// - No wait is a server request. A server that does not answer would hold
///   the start, and the stop for the background behind it.
@MainActor
struct SyncStart {
    private struct SessionEnded: Error {}

    private let session: MatrixClient
    private let client: ClientProtocol

    /// Nil when the session has ended.
    init?(of session: MatrixClient) {
        guard !session.sessionHasEnded, let client = session.client else { return nil }
        self.session = session
        self.client = client
    }

    /// Waits for `work`, then throws if the session ended.
    private func step<Value>(_ work: @MainActor () async throws -> Value) async throws -> Value {
        let value = try await work()
        guard !session.sessionHasEnded else { throw SessionEnded() }
        return value
    }

    /// Starts `syncService`. If the session ended during the start, stops it
    /// again: the stop of the sign-out can be earlier than this start.
    func run(_ syncService: SyncService) async throws {
        do {
            try await step { await syncService.start() }
        } catch {
            await syncService.stop()
            throw error
        }
    }

    /// Builds the sync service with its listeners and the account's models,
    /// then starts it.
    func buildAndRun() async throws {
        // A service that an earlier call built did not start, so nothing
        // syncs with it. Its listener tasks go with it.
        session.cancelListenerTasks()

        let syncService = try await step { try await client.roundSyncService() }
        session.syncService = syncService

        let roomListService = syncService.roomListService()
        session.roomListService = roomListService
        subscribeToSyncStates(of: syncService, roomListService: roomListService)

        try await subscribeToRoomEntries(of: roomListService)

        session.notificationClient = try await step {
            try await client.notificationClient(processSetup: .singleProcess(syncService: syncService))
        }
        try await registerSyncBanners()
        // MATRIX-215: ask for notification permission once per launch, after
        // a sign-in or a session restore. Not awaited: macOS can show a
        // prompt, and sync must not wait for the user.
        Task { await NotificationPermissionModel.shared.requestAuthorizationOnce() }

        try await subscribeToAccountStates()
        try await readAccountModels()
        connectNotifications()
        try await readInbox()

        // MATRIX-119, MATRIX-244: the Dock badge on macOS, the app icon
        // badge on iOS. Restart sync keeps the room list service
        // (MATRIX-237), so this runs once for each service.
        try await step { await session.dockBadge.start(roomListService: roomListService, labels: session.labels) }

        // MATRIX-273: a Low Priority room also gets the server mute. The
        // reconcile runs on the Mac only.
        if session.lowPriorityMute == nil {
            let controller = LowPriorityMuteController(
                client: client,
                waitForCurrentStore: { [weak session] in await session?.waitForCurrentStore() ?? false }
            )
            #if os(macOS)
                controller.startReconciling(session.dockBadge.unreadChats)
            #endif
            session.lowPriorityMute = controller
        }

        // MATRIX-224: read the saved drafts one time, off the main actor.
        // The composer keeps the cache current after that.
        session.composerDrafts.loadAll(rooms: client.rooms())

        // MATRIX-163: read the account's profile avatar. Not awaited: the
        // read is a server request and must not hold the sync start.
        Task { [weak session] in await session?.refreshOwnAvatar(readsCache: true) }

        // Start the sync loop.
        try await run(syncService)
        session.syncServiceStarted = true
        Logger.matrixClient.info("Matrix sync started")
    }

    // MARK: - SDK listeners

    /// MATRIX-237: the sync service and room list states. Each listener
    /// feeds one ordered stream, see `AsyncSDKListener.deliver(to:)`.
    private func subscribeToSyncStates(of syncService: SyncService, roomListService: RoomListService) {
        let syncStateListener = AsyncSDKListener<SyncServiceState>()
        session.listenerTasks.append(syncStateListener.deliver { [weak session] in session?.applySyncState($0) })
        session.syncStateHandle = syncService.state(listener: syncStateListener)

        let roomListStateListener = AsyncSDKListener<RoomListServiceState>()
        session.listenerTasks.append(roomListStateListener.deliver { [weak session] in session?.applyRoomListState($0) })
        session.roomListServiceStateHandle = roomListService.state(listener: roomListStateListener)
        // MATRIX-317: a new state ends the answer before it.
        session.syncNotificationStateHandle = roomListService.state(listener: session.notifications.syncQueue)

        let syncIndicatorListener = AsyncSDKListener<RoomListServiceSyncIndicator>()
        session.listenerTasks.append(syncIndicatorListener.deliver { [weak session] in session?.applySyncIndicator($0) })
        session.syncIndicatorHandle = roomListService.syncIndicator(
            delayBeforeShowingInMs: 200,
            delayBeforeHidingInMs: 200,
            listener: syncIndicatorListener
        )
    }

    private func subscribeToRoomEntries(of roomListService: RoomListService) async throws {
        let allRooms = try await step { try await roomListService.allRooms() }
        let listener = AsyncSDKListener<[RoomListEntriesUpdate]>()
        let subscription = RoomListSubscription(to: allRooms, pageSize: UInt32(RoomListPages.pageSize), listener: listener)
        _ = subscription.controller.setFilter(kind: session.chatListFilter.roomListFilter(labelRooms: session.chatListLabelRooms))
        session.roomListSubscription = subscription
        let pager = RoomListPager(controller: subscription.controller)
        session.roomListPager = pager

        // MATRIX-310: the SDK adds a page only under its count of the rooms.
        let loadingStateListener = AsyncSDKListener<RoomListLoadingState>()
        session.listenerTasks.append(loadingStateListener.deliver { [weak pager] in pager?.noteLoadingState($0) })
        let loadingState = try allRooms.loadingState(listener: loadingStateListener)
        session.roomListLoadingStateHandle?.cancel()
        session.roomListLoadingStateHandle = loadingState.stateStream
        pager.noteLoadingState(loadingState.state)

        session.roomEntriesTask = Task { [weak session] in
            for await roomEntries in listener {
                guard let session else { break }
                session.updateRoomEntries(roomEntriesUpdate: roomEntries)
            }
        }
    }

    /// MATRIX-284: on iOS, APNs and the Notification Service Extension post
    /// every message banner, so the sync listener would show a second one.
    /// The Mac has no push: its listener posts the banners.
    private func registerSyncBanners() async throws {
        guard MessageBannerSource.current == .syncListener, !session.hasSyncBanners else { return }
        // A start that failed runs again with the same client, and the SDK
        // keeps each listener.
        session.hasSyncBanners = true
        // MATRIX-309: the memory of another account is not used.
        session.notifications.syncQueue.start(userId: try? client.userId())
        try await step { await client.registerNotificationHandler(listener: session.notifications) }
    }

    /// MATRIX-237: the session verification, verification, recovery and
    /// ignored users states, each through one ordered stream.
    private func subscribeToAccountStates() async throws {
        let sessionVerificationListener = AsyncSDKListener<SessionVerificationEvent>()
        session.listenerTasks.append(sessionVerificationListener.deliver { [weak session] in session?.applySessionVerification($0) })
        // MATRIX-309: one try now, from the store, so that a request of the
        // first sync finds the delegate. Only a failure waits for later.
        if let controller = try await step({ await loadVerificationControllerOnce() }) {
            controller.setDelegate(delegate: sessionVerificationListener)
        } else {
            session.listenerTasks.append(listenForVerificationRequests(with: sessionVerificationListener))
        }

        let verificationStateListener = AsyncSDKListener<VerificationState>()
        session.listenerTasks.append(verificationStateListener.deliver { [weak session] in await session?.applyVerificationState($0) })
        session.verificationStateHandle = client.encryption().verificationStateListener(listener: verificationStateListener)

        // Recovery state decides whether this device can pull the backup
        // decryption key out of secret storage. `disabled` or `incomplete`
        // means device-historical events stay undecryptable however many times
        // the device is verified by SAS. Subscribed rather than sampled: the
        // value reads `unknown` until the first sync settles.
        let recoveryStateListener = AsyncSDKListener<RecoveryState>()
        session.listenerTasks.append(recoveryStateListener.deliver { [weak session] in session?.applyRecoveryState($0) })
        session.recoveryStateHandle = client.encryption().recoveryStateListener(listener: recoveryStateListener)

        let ignoredUsersListener = AsyncSDKListener<[String]>()
        session.listenerTasks.append(ignoredUsersListener.deliver { [weak session] in session?.applyIgnoredUsers($0) })
        session.ignoredUsersHandle = client.subscribeToIgnoredUsers(listener: ignoredUsersListener)
        // MATRIX-237: a server request. Offline it throws, and a throw on the
        // sync start left a built service that never started. MATRIX-304: a
        // server that does not answer holds it for 30 seconds, so the sync
        // start does not wait for it either. The subscription sends the list
        // when it changes.
        Task { [weak session, client] in
            do {
                let ignoredUserIds = try await client.ignoredUsers()
                session?.applyIgnoredUsers(ignoredUserIds)
            } catch {
                Logger.matrixClient.error("failed to read ignored users: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// MATRIX-309: the session verification controller, or nil when the SDK
    /// does not have the account's own identity in the crypto store yet. A
    /// restored session has it, so a normal launch loads the controller here.
    private func loadVerificationControllerOnce() async -> SessionVerificationController? {
        do {
            return try await client.getSessionVerificationController()
        } catch {
            Logger.matrixClient.error("session verification controller: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    /// MATRIX-309: gives the session verification controller its delegate
    /// later. Its error ("Failed retrieving user identity") made the start
    /// fail just after a sign-in, and on a launch with no network of a
    /// session that never synced: the own identity comes with the SDK's
    /// encryption setup (a server request after a sign-in) or with a sync.
    /// So the start does not wait. The task waits for that setup, then tries
    /// again until the controller loads (`RetryUntilReady`).
    ///
    /// The task holds the session weakly and reads its client after each
    /// wait, so that it does not keep a client that a sign-out let go. The
    /// SDK's own wait keeps the SDK client until the setup ends: a cancel
    /// does not end an SDK call.
    private func listenForVerificationRequests(with delegate: SessionVerificationControllerDelegate) -> Task<Void, Never> {
        let pauses = session.verificationControllerPauses
        return Task { [weak session] in
            await session?.client?.encryption().waitForE2eeInitializationTasks()
            let controller = await RetryUntilReady.value(
                of: "session verification controller",
                pauses: pauses,
                isOver: { session?.sessionHasEnded ?? true },
                load: {
                    guard let client = session?.client else { throw MatrixClient.SessionEnded() }
                    return try await client.getSessionVerificationController()
                }
            )
            controller?.setDelegate(delegate: delegate)
        }
    }

    // MARK: - Account models

    private func readAccountModels() async throws {
        // MATRIX-77: labels read the local store, so this first read shows
        // what the last session synced; the room list's `running` state
        // re-reads once sync catches up.
        if session.labels == nil {
            session.labels = LabelsModel(client: client, notifications: session.notifications)
        }
        try await step { await session.labels?.refresh() }

        // MATRIX-140: merged chats are read the same way as labels.
        if session.mergedChats == nil {
            session.mergedChats = MergedChatsModel(client: client)
        }
        try await step { await session.mergedChats?.refresh() }

        // MATRIX-208: bookmarks are read the same way.
        if session.bookmarks == nil {
            session.bookmarks = BookmarksModel(client: client)
        }
        try await step { await session.bookmarks?.refresh() }

        // MATRIX-212: the scheduled messages are read the same way. Their
        // text stays in a file in this session's data folder.
        if session.scheduledMessages == nil {
            session.scheduledMessages = ScheduledMessagesModel(
                transport: LiveScheduledMessageTransport(client: client),
                previewStore: ScheduledMessagePreviewStore(
                    file: URL.sessionData(for: session.storeID).appending(component: "ScheduledMessagePreviews.json")
                )
            )
        }
        // MATRIX-304: only the read. Its cleanup is a server request, and the
        // model does it later.
        _ = try await step { await session.scheduledMessages?.read() }

        // MATRIX-262: the reaction use is read the same way.
        if session.reactionUsage == nil {
            session.reactionUsage = MatrixClient.makeReactionUsageStore(client: client)
        }
        try await step { await session.reactionUsage?.refresh() }
    }

    /// MATRIX-144 hookup (MATRIX-141 Phase B): notifications and the Dock
    /// badge read the merged chats live. The badge reads the observable
    /// document inside Observation tracking, so a merge or an unmerge
    /// recomputes it. After a sign-out `mergedChats` is nil: no merges.
    ///
    /// Not private: nothing else fails when one of these is not connected, so
    /// a test checks them.
    func connectNotifications() {
        let notifications = session.notifications
        notifications.mergedChats = { [weak session] in session?.mergedChats?.document ?? MergedChatDocument() }
        session.dockBadge.mergedChats = { [weak session] in session?.mergedChats?.document ?? MergedChatDocument() }
        // MATRIX-272: a Low Priority room shows no message notification.
        notifications.isLowPriority = { [weak session] roomId in await session?.isLowPriority(roomId: roomId) ?? false }
        // MATRIX-317: a message that the user read shows no notification.
        notifications.client = { [weak session] in session?.client }
        // MATRIX-298: the name and avatar of the iOS in-app banner.
        notifications.chatRow = { [weak session] roomId in session?.chatRow(showing: roomId) }
        // MATRIX-221: Reply, Mark as Read, and Remind in 1 Hour on a
        // notification.
        notifications.actionPerformer = LiveNotificationActions(client: session)
        // MATRIX-146: avatars of a Mac communication notification.
        notifications.communicationSource = session
    }

    /// MATRIX-206: inbox states are read the same way as labels. Archived
    /// chats do not count in the Dock badge, and the tracker's unread changes
    /// drive the rule that moves a chat back to the Inbox.
    private func readInbox() async throws {
        if session.inbox == nil {
            let model = InboxStateModel(
                client: client,
                waitForFirstSync: { [weak session] in await session?.waitForFirstSync() ?? false },
                mergedChats: { [weak session] in session?.mergedChats?.document ?? MergedChatDocument() }
            )
            model.startWatching(session.dockBadge.unreadChats)
            session.inbox = model
        }
        _ = try await step { await session.inbox?.read() }
        // MATRIX-304: not awaited. The rule can write to the server. The
        // model writes one change at a time, so the order stays.
        Task { [weak session] in await session?.inbox?.checkActivity() }
        session.dockBadge.inboxHiddenRoomIds = { [weak session] in session?.inbox?.hiddenRoomIds ?? [] }
    }
}
