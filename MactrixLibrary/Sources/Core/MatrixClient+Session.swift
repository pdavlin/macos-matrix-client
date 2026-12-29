import Foundation
import MatrixRustSDK
import OSLog
import Security
import Utils

// MARK: - Session: build, sign-in, restore

public extension MatrixClient {
    func userSession() throws -> UserSession {
        return try UserSession(session: liveClient().session(), storeID: storeID, storePassphrase: storePassphrase)
    }

    /// MATRIX-286: the SDK's MSC4306 support is off in every process, so the
    /// SDK follows no thread by itself.
    ///
    /// At the pinned SDK, `threadSubscriptions: true` starts the event
    /// cache's thread subscriber task (`event_cache/tasks.rs`). For each new
    /// event of a thread, it evaluates the push rules with no thread check
    /// and follows the thread when they say notify. With no thread check the
    /// room rule decides, so in an All Messages room or a DM it followed
    /// every thread that got a reply while a client of the account ran
    /// (upstream issue #6735, open). The SDK has no finer switch, and the
    /// event cache runs in the Notification Service Extension too.
    ///
    /// The app's own rule follows a thread instead (`ThreadAutoFollowRule`):
    /// an own message, a mention, or the first reply to an own message.
    /// `Room.fetchThreadSubscription` and `Room.setThreadSubscription` do
    /// not read the flag, and the server's push rules apply the follow state
    /// with no client. What the flag also turned off: the MSC4308 sync of the
    /// state into the SDK store (the app reads the server), and the thread
    /// check in the extension's local push evaluation, so a reply in a
    /// followed thread of a Mentions and Keywords room shows the push's
    /// generic text. Set it to true again when the SDK fixes #6735.
    static let sdkThreadSubscriptions = false

    /// Where a new client gets its homeserver URL (MATRIX-304).
    enum Homeserver: Equatable, Sendable {
        /// A sign-in: the user typed a server name or a URL. `build()` asks
        /// the server for its `.well-known` file and its versions, and fails
        /// when the server does not answer.
        case discovered(serverNameOrURL: String)
        /// A saved session: it has the URL that its sign-in found. `build()`
        /// makes no request, so it works with no network.
        case known(url: String)
    }

    /// A builder with the homeserver and the sliding sync version, and no
    /// store.
    ///
    /// A saved session needs no version check: a sign-in fails on a server
    /// without native sliding sync, so each saved session has it
    /// (`UserSession.session`).
    ///
    /// The `.known` client still finds the server's `.well-known` file when
    /// an SDK call needs it: the SDK then reads it from the server name of
    /// the user ID.
    static func builder(for homeserver: Homeserver) -> ClientBuilder {
        switch homeserver {
        case let .discovered(serverNameOrURL):
            ClientBuilder()
                .serverNameOrHomeserverUrl(serverNameOrUrl: serverNameOrURL)
                .slidingSyncVersionBuilder(versionBuilder: .discoverNative)
        case let .known(url):
            ClientBuilder()
                .homeserverUrl(url: url)
                .slidingSyncVersionBuilder(versionBuilder: .native)
        }
    }

    /// The builder of every client, with its store folders. A multi-process
    /// client must have a session delegate, or `build()` fails. Only a test
    /// gives `platform` and `base`.
    static func clientBuilder(
        homeserver: Homeserver,
        storeId: String,
        storePassphrase: String,
        process: ClientProcess = .app,
        platform: ClientPlatform = .current,
        base: ClientBuilder? = nil
    ) -> ClientBuilder {
        let sqliteConfig = SqliteStoreBuilder(
            dataPath: URL.sessionData(for: storeId).path(percentEncoded: false),
            cachePath: URL.sessionCaches(for: storeId).path(percentEncoded: false)
        )
        .passphrase(passphrase: storePassphrase)
        .poolMaxSize(poolMaxSize: Self.storePoolMaxSize)

        return configure(base ?? builder(for: homeserver), store: sqliteConfig, process: process, platform: platform)
    }

    /// Sets the options that every client has. The tests with a local server
    /// build their clients with it too, so they test these options.
    ///
    /// The Mac app's client loads missing events in the background
    /// (`ClientProcess.loadsMissingEvents`). On iOS each process has its own
    /// cross-process lock (MATRIX-96).
    static func configure(
        _ builder: ClientBuilder,
        store: SqliteStoreBuilder,
        process: ClientProcess,
        platform: ClientPlatform = .current
    ) -> ClientBuilder {
        let builder = builder
            .sqliteStore(config: store)
            .threadsEnabled(enabled: true, threadSubscriptions: sdkThreadSubscriptions)
            .autoEnableCrossSigning(autoEnableCrossSigning: true)
            .userAgent(userAgent: ClientIdentity.current.userAgent)
            .enableAutomaticBackPagination(enableAutomaticBackPagination: process.loadsMissingEvents(on: platform))

        switch CrossProcessLockChoice.choice(for: process, on: platform) {
        case .sdkDefault:
            return builder
        case let .multiProcess(holderName):
            return builder.crossProcessLockConfig(crossProcessLockConfig: .multiProcess(holderName: holderName))
        }
    }

    struct SecureRandomBytesError: LocalizedError {
        public let code: Int32

        public var errorDescription: String? {
            "Failed to generate secure bytes with status code \(code)"
        }
    }

    static func generateStorePassphrase() throws -> String {
        var result = [UInt8](repeating: UInt8.random(in: 0 ..< UInt8.max), count: 32)
        let status = unsafe SecRandomCopyBytes(kSecRandomDefault, result.count, &result)
        if status != errSecSuccess {
            throw SecureRandomBytesError(code: status)
        }

        return Data(result).base64EncodedString()
    }

    static func loginDetails(homeServer: String) async throws -> HomeserverLogin {
        let storeID = UUID().uuidString
        storesOfSignIns.insert(storeID)
        let storePassphrase = try Self.generateStorePassphrase()

        // This client becomes the app's client after sign-in, on the Mac and
        // on iOS. The delegate saves the tokens that this client refreshes
        // (MATRIX-97). Without it, the next launch restores stale tokens. On
        // iOS, the multi-process client also fails to build without it.
        let client = try await Self.clientBuilder(
            homeserver: .discovered(serverNameOrURL: homeServer),
            storeId: storeID,
            storePassphrase: storePassphrase
        )
        .setSessionDelegate(
            sessionDelegate: MatrixClientSessionDelegate(storeID: storeID, storePassphrase: storePassphrase)
        )
        .build()

        let details = await client.homeserverLoginDetails()
        return HomeserverLogin(storeID: storeID, storePassphrase: storePassphrase, unauthenticatedClient: client, loginDetails: details)
    }

    /// The saved session that this launch may restore, or nil.
    ///
    /// MATRIX-304: nil ends at the sign-in screen, and a throw does not. An
    /// item that cannot be decoded is nil: no later try can use it. A failed
    /// keychain read throws, because a later read can work: before the first
    /// unlock after a restart, the item is locked.
    ///
    /// MATRIX-213: an XCTest host restores no saved session unless the test
    /// injected the dev account. Without dev credentials it does not read the
    /// keychain at all.
    ///
    /// MATRIX-324: a session that the server ended with a soft logout is
    /// nil here too: its token is rejected. `savedSessionState` tells it
    /// apart from no session.
    static func savedSession(
        policy: SessionRestorePolicy = .current,
        load: () throws -> UserSession? = { try UserSession.loadUserFromKeychain() }
    ) throws -> UserSession? {
        guard let userSession = try savedItem(policy: policy, load: load) else { return nil }
        guard !userSession.isSoftLoggedOut else {
            Logger.matrixClient.info("the saved session ended with a soft logout: it is not restored")
            return nil
        }
        return userSession
    }

    /// The saved item that the policy lets this launch read, also one with
    /// the soft-logout marker (MATRIX-324). See `savedSession`.
    static func savedItem(
        policy: SessionRestorePolicy = .current,
        load: () throws -> UserSession? = { try UserSession.loadUserFromKeychain() }
    ) throws -> UserSession? {
        if policy == .noSession {
            Logger.matrixClient.info("XCTest host without dev credentials: no saved session is restored")
            return nil
        }
        let userSession: UserSession?
        do {
            userSession = try load()
        } catch let error as DecodingError {
            Logger.matrixClient.error("the saved session cannot be decoded: \(String(describing: error), privacy: .private)")
            return nil
        }
        guard let userSession else { return nil }
        guard policy.allowsRestore(of: userSession.userID) else {
            Logger.matrixClient.error("XCTest host: the saved session is not the injected dev account; it is not restored")
            return nil
        }
        return userSession
    }

    /// What the saved session lets this launch do (MATRIX-324): the rule of
    /// `savedItem`, and one keychain read.
    ///
    /// A session that the server ended with a soft logout is not restored:
    /// its token is rejected. Its account signs in again on the same device.
    /// A failed read is `.saved` (MATRIX-304): the restore then throws, and
    /// the caller keeps the session and tries again.
    static func savedSessionState(
        policy: SessionRestorePolicy = .current,
        load: () throws -> UserSession? = { try UserSession.loadUserFromKeychain() }
    ) -> SavedSessionState {
        do {
            guard let userSession = try savedItem(policy: policy, load: load) else { return .none }
            return userSession.isSoftLoggedOut ? .softLoggedOut(SoftLogoutAccount(userSession)) : .saved
        } catch {
            Logger.matrixClient.error("failed to read the saved session: \(String(describing: error), privacy: .public)")
            return .saved
        }
    }

    /// MATRIX-324: the account of a saved session that the server ended with
    /// a soft logout, or nil. A failed read throws.
    static func savedSoftLogoutAccount(
        policy: SessionRestorePolicy = .current,
        load: () throws -> UserSession? = { try UserSession.loadUserFromKeychain() }
    ) throws -> SoftLogoutAccount? {
        guard let userSession = try savedItem(policy: policy, load: load), userSession.isSoftLoggedOut else { return nil }
        return SoftLogoutAccount(userSession)
    }

    /// Whether `attemptRestore()` has a session to restore (MATRIX-297). One
    /// keychain read (2 to 4 ms), so the iOS app can ask before its first
    /// frame. True when the read fails (MATRIX-304): the keychain did not
    /// say that there is no session, so the sign-in screen must not show.
    static func hasSavedSession(
        policy: SessionRestorePolicy = .current,
        load: () throws -> UserSession? = { try UserSession.loadUserFromKeychain() }
    ) -> Bool {
        do {
            return try savedSession(policy: policy, load: load) != nil
        } catch {
            Logger.matrixClient.error("failed to read the saved session: \(String(describing: error), privacy: .public)")
            return true
        }
    }

    /// Restores the saved session, or returns nil when there is none to use.
    ///
    /// MATRIX-304: it asks the server nothing, so it needs no network, and a
    /// throw is a local failure (the keychain, or the store). It says nothing
    /// about the token: only the server rejects a token, and the SDK reports
    /// that while sync runs (`didReceiveAuthError`). So a caller must keep
    /// the session after a throw, and can try again.
    static func attemptRestore() async throws -> MatrixClient? {
        guard case let .restored(client) = try await restoreSavedSession() else { return nil }
        return client
    }

    /// MATRIX-324: the restore of the launch, with what its one keychain
    /// read found. A session that the server ended with a soft logout is not
    /// restored: no client, and no request. The caller shows "Sign In Again"
    /// for its account and needs no second read, which could fail and show
    /// the sign-in, which makes a new device. A failed read throws, as in
    /// `attemptRestore` (MATRIX-304).
    static func restoreSavedSession(
        policy: SessionRestorePolicy = .current,
        load: () throws -> UserSession? = { try UserSession.loadUserFromKeychain() }
    ) async throws -> SessionRestore {
        guard let userSession = try savedItem(policy: policy, load: load) else { return .none }
        guard !userSession.isSoftLoggedOut else {
            Logger.matrixClient.info("the saved session ended with a soft logout: it is not restored")
            return .softLoggedOut(SoftLogoutAccount(userSession))
        }
        return try await .restored(restore(userSession))
    }

    private static func restore(_ userSession: UserSession) async throws -> MatrixClient {
        // Probe the store BEFORE building the client. `ClientBuilder` creates
        // the store directory, so once the client exists the directory is
        // always present and proves nothing about whether the session's crypto
        // state was ever there.
        //
        // MATRIX-304: a restore can run again after a failed one. The failed
        // one can have created the directory, so a store that was missing
        // stays missing for this process.
        let storeExists = FileManager.default.fileExists(
            atPath: URL.sessionData(for: userSession.storeID).path(percentEncoded: false)
        )
        if !storeExists {
            storesMissingAtRestore.insert(userSession.storeID)
        }
        let storePreexisted = !storesMissingAtRestore.contains(userSession.storeID)

        let matrixClient = try await MatrixClient(userSession: userSession)

        // Restore the client using the session.
        try await matrixClient.liveClient().restoreSession(session: userSession.session)

        // `restoreSession` succeeds on an empty store: the access token and the
        // device ID come from the keychain, not from the store. So a missing
        // store yields a live session with no crypto state, and every sibling
        // directory then looks like an orphan next to it. Sweeping there
        // deletes the real store. Refuse, and leave the evidence in place for
        // a human to sort out.
        if storePreexisted {
            Self.removeOrphanedStores(keeping: userSession.storeID)
        } else {
            Logger.matrixClient.error(
                """
                session store \(userSession.storeID, privacy: .public) was missing at restore; \
                the SDK created an empty one. Skipping the orphan sweep so that no other store is \
                destroyed. Crypto state is absent: expect UTDs until the store is restored or the \
                session is replaced.
                """
            )
        }

        return matrixClient
    }

    /// Removes store directories left behind by login attempts that never
    /// completed. Safe only once a session is restored AND the restored store
    /// already existed: at that point the single-account contract means every
    /// sibling of the live store is an orphan, and no login flow is in
    /// progress. Never call this with a store the SDK just created — see
    /// `attemptRestore`.
    ///
    /// MATRIX-304: a restore can run again after a failed one, so a sign-in
    /// can have made a store by then. That store stays (`storesOfSignIns`).
    static func removeOrphanedStores(
        keeping storeID: String,
        in parents: [URL] = [SessionStorageLocation.roots.data, SessionStorageLocation.roots.caches]
    ) {
        // MATRIX-330: the analytics store is in the same folder on the Mac.
        let kept = storesOfSignIns.union([storeID, AnalyticsSetup.folderName])
        for parent in parents {
            for orphan in SessionStores.orphanedDirectories(in: parent, keeping: kept) {
                do {
                    try FileManager.default.removeItem(at: orphan)
                    Logger.matrixClient.info("removed orphaned session store \(orphan.lastPathComponent)")
                } catch {
                    Logger.matrixClient.error("failed to remove orphaned session store: \(error)")
                }
            }
        }
    }
}

public enum MatrixClientRestoreSessionError: Error {
    case sessionNotFound, wrongUserId
}

extension MatrixClient: MatrixRustSDK.ClientSessionDelegate {
    public nonisolated func retrieveSessionFromKeychain(userId: String) throws -> MatrixRustSDK.Session {
        Logger.matrixClient.debug("client session delegate: retrieve session from keychain: \(userId, privacy: .sensitive)")

        // MATRIX-309: only the saved session of this client.
        let userSession = try keychainGate.load()
        if let userSession {
            if userSession.userID == userId {
                return userSession.session
            } else {
                Logger.matrixClient.debug(
                    "restored user session has wrong userId: \(userSession.userID, privacy: .sensitive), expected \(userId, privacy: .sensitive)"
                )
                throw MatrixClientRestoreSessionError.wrongUserId
            }
        } else {
            throw MatrixClientRestoreSessionError.sessionNotFound
        }
    }

    public nonisolated func saveSessionInKeychain(session: MatrixRustSDK.Session) {
        Logger.matrixClient.debug("client session delegate: save session in keychain")
        do {
            // MATRIX-309: not over the session of another client.
            let userSession = UserSession(session: session, storeID: storeID, storePassphrase: storePassphrase)
            if try !keychainGate.save(userSession) {
                Logger.matrixClient.info("client session delegate: this client ended or is not the saved session: no save")
            }
        } catch {
            Logger.matrixClient.error("failed to save session in keychain: \(error)")
        }
    }
}

/// Internal, not private: `MatrixClient+Push` probes the store folder (MATRIX-89).
extension URL {
    static func sessionData(for sessionID: String) -> URL {
        SessionStorageLocation.roots.data.appending(component: sessionID)
    }

    static func sessionCaches(for sessionID: String) -> URL {
        SessionStorageLocation.roots.caches.appending(component: sessionID)
    }
}
