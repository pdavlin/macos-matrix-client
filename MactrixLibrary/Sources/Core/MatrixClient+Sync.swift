import Foundation
import MatrixRustSDK
import Models
import OSLog

// MARK: - Sync lifecycle: start, clear caches, sign-out teardown

public extension MatrixClient {
    /// Starts sync, or restarts it when it was started before.
    ///
    /// MATRIX-237: the sidebar's "Restart sync" calls this again. A started
    /// service is restarted with `SyncService.start()`, which the SDK makes
    /// safe to call again: it restarts an `offline` service and starts an
    /// `idle`, `terminated` or `error` one. A second service is never built:
    /// the first one would keep its sync loop but lose its state listener,
    /// so the line showed "Connecting…" while messages came in.
    func startSync() async throws {
        // MATRIX-309: a second call while a start runs waits for it. Two
        // starts at one time built two sync services, and a sign-out stopped
        // only the last one.
        if let syncStartTask {
            try await syncStartTask.value
            return
        }
        let task = Task { try await runSyncStart() }
        syncStartTask = task
        defer { syncStartTask = nil }
        try await task.value
    }

    private func runSyncStart() async throws {
        syncStartFailed = false
        // MATRIX-304: nil also when the homeserver rejected the token: a
        // start would only retry it. The session teardown follows.
        guard let start = SyncStart(of: self) else { return }
        do {
            if let syncService, syncServiceStarted {
                Logger.matrixClient.info("restarting sync")
                try await start.run(syncService)
            } else {
                try await start.buildAndRun()
            }
            // MATRIX-330: the upload at launch.
            connectAnalytics()
        } catch {
            // The session ended during the start, so nobody waits for it.
            guard !sessionHasEnded else {
                Logger.matrixClient.info("the sync start stopped: the session ended")
                return
            }
            syncStartFailed = true
            // MATRIX-330.
            AnalyticsRecorder.note(.error(area: .sync, code: AnalyticsErrorCode(error: error)))
            throw error
        }
    }

    /// MATRIX-255: makes Reply and Mark as Read on a notification ready
    /// while sync does not run. A notification action can arrive while every
    /// iOS scene is in the background, or in a background launch with no
    /// scene (MATRIX-325), when no sync start connected the actions
    /// (`SyncStart.connectNotifications()`). This connects them as
    /// the start does, after it reads the merged chats from the local store:
    /// Mark as Read then reads each room of a merged chat. It sends no
    /// server request. After a sync start it does nothing.
    func prepareNotificationActions() async {
        guard notifications.actionPerformer == nil, !sessionHasEnded, let client else { return }
        if mergedChats == nil {
            let model = MergedChatsModel(client: client)
            mergedChats = model
            await model.refresh()
        }
        // Nil when the session ended during the read.
        SyncStart(of: self)?.connectNotifications()
    }

    /// Stops the sync loop, and keeps the service and its listeners.
    ///
    /// MATRIX-242: the iOS app calls this before iOS suspends it, and
    /// `startSync()` restarts the same service when the app returns to the
    /// foreground. `SyncService.stop()` stops both sliding syncs, waits for
    /// their tasks, and so releases the cross-process store lock that the
    /// encryption sync holds. The service then reports `idle`. This is not a
    /// sign-out: `reset()` tears the session down.
    func stopSync() async {
        guard let syncService, syncServiceStarted else { return }
        Logger.matrixClient.info("stopping sync")
        await syncService.stop()
    }

    /// Cancels the tasks that apply the SDK listener values.
    internal func cancelListenerTasks() {
        roomEntriesTask?.cancel()
        roomEntriesTask = nil
        for task in listenerTasks {
            task.cancel()
        }
        listenerTasks.removeAll()
    }

    /// The first step of a sign-out: the keychain saves (MATRIX-309) and the
    /// analytics upload (MATRIX-330) stop.
    private func endSessionWrites() {
        keychainGate.endSaves()
        disconnectAnalytics()
    }

    func clearCache() async throws {
        try await liveClient().clearCaches(syncService: syncService)
    }

    /// MATRIX-309: ends a restored client that a sign-in made unused
    /// (`AppState`). Its token refresh no longer writes the keychain, which
    /// holds the session of the sign-in, and it logs out its own device on
    /// the server. It keeps its store: the next launch removes it.
    internal func endUnusedRestore() async {
        restoreIsUnused = true
        keychainGate.end()
        // MATRIX-330: no upload uses this session's connection.
        disconnectAnalytics()
        do {
            try await client?.logout()
        } catch {
            Logger.matrixClient.error("logout of an unused restored client failed: \(error)")
        }
    }

    func reset() async throws {
        // MATRIX-304: a second sign-out does not log out a second time.
        guard !resetHasBegun else { return }
        // Before the first await: a sync start that runs now must stop at its
        // next step, and not build on a session that ends (`SyncStart`).
        resetHasBegun = true
        // MATRIX-309: no token refresh writes this session to the keychain
        // again, after the sign-out removed it or a sign-in replaced it. The
        // loads stop after the logout, which can need them on iOS.
        // MATRIX-330: no upload uses the token of this session again.
        endSessionWrites()
        Logger.matrixClient.debug("matrix client sign out")

        // Tear down the sync machinery BEFORE logout. Every handle below keeps
        // Rust objects alive in the FFI handle maps: an unstopped sync service
        // keeps long-polling with the token that `logout` revokes, observed
        // server-side as a ~5 req/s storm of 401s (S-30).
        cancelListenerTasks()
        roomListSubscription = nil
        roomListPager = nil
        notifications.syncQueue.close()

        // MATRIX-119: drop the per-room subscriptions and clear the badge.
        dockBadge.stop()

        roomListLoadingStateHandle?.cancel()
        roomListLoadingStateHandle = nil
        roomListServiceStateHandle?.cancel()
        roomListServiceStateHandle = nil
        syncNotificationStateHandle?.cancel()
        syncNotificationStateHandle = nil
        syncIndicatorHandle?.cancel()
        syncIndicatorHandle = nil
        syncStateHandle?.cancel()
        syncStateHandle = nil
        verificationStateHandle?.cancel()
        verificationStateHandle = nil
        recoveryStateHandle?.cancel()
        recoveryStateHandle = nil
        ignoredUsersHandle?.cancel()
        ignoredUsersHandle = nil
        clientDelegateHandle?.cancel()
        clientDelegateHandle = nil

        spaceService?.cancelSubscriptions()
        spaceService = nil
        // MATRIX-170: no cache write after the cache folder is removed.
        await roomAccounts.stop()
        // MATRIX-191: the same for the music link titles. MATRIX-309: the
        // objects of the process are cleared only if this session set them
        // last. It is read again after each wait.
        if Self.sharedStateOwner === self { await resetMusicLinkTitles() }

        await syncService?.stop()
        syncService = nil
        syncServiceStarted = false
        roomListService = nil
        roomListServiceState = nil
        // MATRIX-324: each SDK room holds the SDK client. After a soft
        // logout, a sign-in again builds a new client on this store only
        // when the old one is gone.
        rooms = []
        roomListRequestTime = SyncRequestTime()
        showRoomSyncIndicator = nil
        notificationClient = nil
        notifications.actionPerformer = nil
        notifications.communicationSource = nil
        labels = nil
        mergedChats = nil
        inbox?.stopDueTimer()
        inbox = nil
        bookmarks = nil
        scheduledMessages?.stop()
        scheduledMessages = nil
        reactionUsage = nil
        lowPriorityMute = nil
        // MATRIX-224.
        composerDrafts.reset()
        chatListTyping.reset()
        Self.resetTimelineTables()
        // MATRIX-261.
        if Self.sharedStateOwner === self {
            resetThreadFollow()
            Self.sharedStateOwner = nil
        }

        // MATRIX-323: after a soft logout the server keeps the device. A
        // logout that worked would remove it, so there is none. The store
        // with the device's keys stays, and the saved session with the store
        // passphrase and the device ID.
        //
        // MATRIX-324: the saved session gets the soft-logout marker. The next
        // launch then does not restore the rejected token, and shows "Sign In
        // Again" for the account, which signs in on the same device
        // (`AppState.signInOnKeptDevice`). Its Sign Out, or a new sign-in, replaces
        // the saved session.
        let keepsDevice = softLogout
        if keepsDevice {
            do {
                if try !keychainGate.markSoftLoggedOut() {
                    Logger.matrixClient.error("soft logout: the saved session is not this client's; no marker")
                }
            } catch {
                Logger.matrixClient.error("soft logout: failed to mark the saved session: \(error)")
            }
        } else {
            try? await client?.logout()
        }
        keychainGate.end()
        client = nil

        guard !keepsDevice else {
            Logger.matrixClient.info("matrix client sign out after a soft logout: the store and the saved session stay")
            return
        }
        try? FileManager.default.removeItem(at: .sessionData(for: storeID))
        try? FileManager.default.removeItem(at: .sessionCaches(for: storeID))
        try removeSavedSession()
        Logger.matrixClient.debug("matrix client sign out complete")
    }
}

extension MatrixClient {
    /// Empties the timeline tables of the process when a session ends: the
    /// own reaction marks (MATRIX-224), and the open room timelines that
    /// Mark as Read uses (MATRIX-326), so that no timeline of an old client
    /// is used again.
    static func resetTimelineTables() {
        OwnReactionMarks.shared.removeAll()
        OpenRoomTimelines.removeAll()
    }
}
