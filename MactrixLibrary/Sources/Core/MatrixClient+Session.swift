import Foundation
import MatrixRustSDK
import OSLog
import Security
import Utils

// MARK: - Session: build, sign-in, restore

public extension MatrixClient {
    func userSession() throws -> UserSession {
        return try UserSession(session: client.session(), storeID: storeID, storePassphrase: storePassphrase)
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

    /// The builder of every client. On iOS it sets the cross-process lock of
    /// `process` (MATRIX-96). A multi-process client must have a session
    /// delegate, or `build()` fails.
    static func clientBuilder(
        homeServer: String,
        storeId: String,
        storePassphrase: String,
        process: ClientProcess = .app
    ) -> ClientBuilder {
        let sqliteConfig = SqliteStoreBuilder(
            dataPath: URL.sessionData(for: storeId).path(percentEncoded: false),
            cachePath: URL.sessionCaches(for: storeId).path(percentEncoded: false)
        )
        .passphrase(passphrase: storePassphrase)
        .poolMaxSize(poolMaxSize: Self.storePoolMaxSize)

        let builder = ClientBuilder()
            .serverNameOrHomeserverUrl(serverNameOrUrl: homeServer)
            .sqliteStore(config: sqliteConfig)
            .slidingSyncVersionBuilder(versionBuilder: .discoverNative)
            .threadsEnabled(enabled: true, threadSubscriptions: sdkThreadSubscriptions)
            .autoEnableCrossSigning(autoEnableCrossSigning: true)
            .userAgent(userAgent: ClientIdentity.current.userAgent)

        switch CrossProcessLockChoice.choice(for: process) {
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
        let storePassphrase = try Self.generateStorePassphrase()

        // This client becomes the app's client after sign-in, on the Mac and
        // on iOS. The delegate saves the tokens that this client refreshes
        // (MATRIX-97). Without it, the next launch restores stale tokens. On
        // iOS, the multi-process client also fails to build without it.
        let client = try await Self.clientBuilder(homeServer: homeServer, storeId: storeID, storePassphrase: storePassphrase)
            .setSessionDelegate(
                sessionDelegate: MatrixClientSessionDelegate(storeID: storeID, storePassphrase: storePassphrase)
            )
            .build()

        let details = await client.homeserverLoginDetails()
        return HomeserverLogin(storeID: storeID, storePassphrase: storePassphrase, unauthenticatedClient: client, loginDetails: details)
    }

    /// The saved session that this launch may restore, or nil.
    ///
    /// MATRIX-213: an XCTest host restores no saved session unless the test
    /// injected the dev account. Without dev credentials it does not read the
    /// keychain at all.
    static func savedSession(
        policy: SessionRestorePolicy = .current,
        load: () throws -> UserSession? = { try UserSession.loadUserFromKeychain() }
    ) throws -> UserSession? {
        if policy == .noSession {
            Logger.matrixClient.info("XCTest host without dev credentials: no saved session is restored")
            return nil
        }
        guard let userSession = try load() else { return nil }
        guard policy.allowsRestore(of: userSession.userID) else {
            Logger.matrixClient.error("XCTest host: the saved session is not the injected dev account; it is not restored")
            return nil
        }
        return userSession
    }

    /// Whether `attemptRestore()` has a session to restore (MATRIX-297). One
    /// keychain read (2 to 4 ms), so the iOS app can ask before its first
    /// frame. False when the read fails: the restore reads the same item, so
    /// it fails too and ends at the sign-in screen.
    static func hasSavedSession(
        policy: SessionRestorePolicy = .current,
        load: () throws -> UserSession? = { try UserSession.loadUserFromKeychain() }
    ) -> Bool {
        do {
            return try savedSession(policy: policy, load: load) != nil
        } catch {
            Logger.matrixClient.error("failed to read the saved session: \(String(describing: error), privacy: .public)")
            return false
        }
    }

    static func attemptRestore() async throws -> MatrixClient? {
        guard let userSession = try savedSession() else { return nil }

        // Probe the store BEFORE building the client. `ClientBuilder` creates
        // the store directory, so once the client exists the directory is
        // always present and proves nothing about whether the session's crypto
        // state was ever there.
        let storePreexisted = FileManager.default.fileExists(
            atPath: URL.sessionData(for: userSession.storeID).path(percentEncoded: false)
        )

        let matrixClient = try await MatrixClient(userSession: userSession)

        // Restore the client using the session.
        try await matrixClient.client.restoreSession(session: userSession.session)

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
    static func removeOrphanedStores(keeping storeID: String) {
        let parents = [
            URL.sessionData(for: storeID).deletingLastPathComponent(),
            URL.sessionCaches(for: storeID).deletingLastPathComponent(),
        ]
        for parent in parents {
            for orphan in SessionStores.orphanedDirectories(in: parent, keeping: storeID) {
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

        let userSession = try UserSession.loadUserFromKeychain()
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
            try UserSession(session: session, storeID: storeID, storePassphrase: storePassphrase).saveUserToKeychain()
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
