import Foundation
import MatrixRustSDK
import Models
import OSLog

@MainActor @Observable
public final class AppState {
    public var matrixClient: MatrixClient? {
        didSet {
            // MATRIX-309: a new sign-in replaced the session that did not open.
            // MATRIX-324: a session replaces the one of a soft logout too.
            if matrixClient != nil {
                restoreFailed = false
                softLogoutAccount = nil
                keptDeviceClient = nil
            }
        }
    }

    /// MATRIX-324: the account of a saved session that the server ended with
    /// a soft logout. The server kept the device, and the device keeps its
    /// store and keys. The Mac and the iPhone show "Sign In Again" for it
    /// (`signInOnKeptDevice`), not the sign-in, which makes a new device.
    public internal(set) var softLogoutAccount: SoftLogoutAccount?
    /// MATRIX-324: whether a sign-in again runs now.
    public internal(set) var signInAgainRuns = false
    /// MATRIX-324: the client with no session of the last sign-in again that
    /// failed, on the store of `softLogoutAccount`. The next try uses it, so
    /// that a wrong password does not build a second client on the store.
    @ObservationIgnored var keptDeviceClient: (storeID: String, client: ClientProtocol)?
    /// MATRIX-324: the keychain, the store folders, and the SDK of a sign-in
    /// again. A test replaces them.
    @ObservationIgnored let keptDevice: KeptDeviceSessions
    /// MATRIX-324: the SDK client of the last session that ended. Weak: a
    /// sign-in again waits until it is gone (`endedClientIsGone()`).
    @ObservationIgnored weak var endedSDKClient: AnyObject?
    /// MATRIX-324: how long a sign-in again waits for that client. A test
    /// makes it short.
    @ObservationIgnored var endedClientWait = Duration.seconds(2)

    /// MATRIX-324: whether the Mac main window shows the sign-in: no
    /// session, no failed restore (Retry), and no "Sign In Again".
    public var needsSignIn: Bool {
        matrixClient == nil && !restoreFailed && softLogoutAccount == nil
    }

    /// MATRIX-309: whether the last restore of the saved session failed on
    /// this device (the keychain or the store). The session is still saved,
    /// so this is not a sign-out: the Mac shows Retry and Sign In, and does
    /// not quit. The iPhone has its own state (`SessionLifecycle`).
    public private(set) var restoreFailed = false
    /// MATRIX-309: whether a restore runs now.
    public private(set) var isRestoring = false
    /// MATRIX-309: the Mac sign-in sheets that are open. While one is open,
    /// no restore runs, so a Retry in a room window cannot open a second
    /// session beside the sign-in (the iPhone's `signsInAgain`).
    private var signInSheets = 0
    /// MATRIX-309: whether a sign-in sheet is open.
    public var signInRuns: Bool { signInSheets > 0 }

    /// Whether the saved-session restore at launch finished, with or
    /// without a session (MATRIX-116). A room window restored on relaunch
    /// waits for this before it decides the user is signed out.
    public private(set) var hasFinishedSessionRestore = false

    /// The one restore at launch. Every window that asks shares it.
    @ObservationIgnored private var sessionRestoreTask: Task<Void, Never>?

    /// MATRIX-309: the logouts of restored clients that a sign-in made
    /// unused. A test waits for them.
    @ObservationIgnored var endingRestores: [UUID: Task<Void, Never>] = [:]

    /// MATRIX-304: the sign-out that runs now.
    @ObservationIgnored var resetTask: Task<Void, Never>?

    /// Called at the end of each sign-out, for what the app itself keeps on
    /// the device for the account (MATRIX-305).
    @ObservationIgnored public var didReset: (@MainActor () -> Void)?

    /// Loads the saved session. A test replaces it.
    /// MATRIX-324: with what its one keychain read found.
    @ObservationIgnored private let restore: @MainActor () async throws -> SessionRestore
    /// MATRIX-309: saves the session of a client in the keychain. A test
    /// replaces it.
    @ObservationIgnored private let saveSession: @MainActor (MatrixClient) throws -> Void

    public init() {
        restore = { try await MatrixClient.restoreSavedSession() }
        saveSession = { try $0.userSession().saveUserToKeychain() }
        keptDevice = .live
    }

    /// MATRIX-309: for a test, with no keychain.
    init(
        sessionRestore: @escaping @MainActor () async throws -> SessionRestore,
        saveSession: @escaping @MainActor (MatrixClient) throws -> Void = { _ in },
        keptDevice: KeptDeviceSessions = .none
    ) {
        restore = sessionRestore
        self.saveSession = saveSession
        self.keptDevice = keptDevice
    }

    /// MATRIX-309: for a test, with no keychain, and a restore that gives a
    /// client or nil.
    convenience init(
        restore: @escaping @MainActor () async throws -> MatrixClient?,
        saveSession: @escaping @MainActor (MatrixClient) throws -> Void = { _ in },
        keptDevice: KeptDeviceSessions = .none
    ) {
        self.init(
            sessionRestore: { try await SessionRestore(restore()) },
            saveSession: saveSession,
            keptDevice: keptDevice
        )
    }

    /// MATRIX-309: a Mac sign-in sheet opened. Call `signInDidClose()` when
    /// it closes.
    public func signInDidOpen() {
        signInSheets += 1
    }

    /// MATRIX-309: a Mac sign-in sheet closed.
    public func signInDidClose() {
        signInSheets = max(0, signInSheets - 1)
    }

    /// MATRIX-309: makes the client of a Mac sign-in the session, and starts
    /// its sync.
    ///
    /// A sign-in can end after its sheet closed (the browser step of an
    /// OAuth sign-in). If a Retry opened the saved session in that time, that
    /// session is signed out first, so that no client syncs with no owner.
    /// Its sign-out removes the saved session from the keychain, which then
    /// holds the new one, so the new session is saved again. Then the new
    /// session takes the objects of the process again
    /// (`MatrixClient.claimSharedState()`).
    public func installSignedIn(_ client: MatrixClient) async {
        if let previous = matrixClient, previous !== client {
            Logger.viewCycle.info("a sign-in ended after a restore: signing out the restored session")
            do {
                try await previous.reset()
            } catch {
                Logger.viewCycle.error("Failed to reset the restored client: \(error)")
            }
            do {
                try saveSession(client)
            } catch {
                Logger.viewCycle.error("Failed to save the new session: \(error)")
            }
            // The objects of the process belong to the new session, also
            // when the restored client was built after it.
            client.claimSharedState()
        }
        matrixClient = client
        do {
            try await client.startSync()
        } catch {
            // The sidebar shows "Sync error" with "Restart sync" (MATRIX-56).
            Logger.viewCycle.error("Failed to start sync: \(String(describing: error), privacy: .public)")
        }
    }

    /// Restores the saved session and starts sync, once per app run.
    ///
    /// The main window and every restored room window call this when they
    /// appear (MATRIX-116). The first call does the work and the others wait
    /// for it, so there is never more than one client or one sync service.
    /// A relaunch that restores only room windows still gets a session.
    ///
    /// After it returns, `matrixClient` is the restored client, or `nil` when
    /// no session is saved or the restore failed. A sync start failure is
    /// logged only: the sidebar's "Restart sync" button retries it
    /// (MATRIX-56).
    ///
    /// MATRIX-323: at its end it signs out a session whose token the server
    /// rejected (`endRejectedSession()`), so a window that appears does it.
    public func restoreSavedSession() async {
        if let sessionRestoreTask {
            await sessionRestoreTask.value
        } else {
            // Before the task: a Retry at the same time waits for it.
            isRestoring = true
            let task = Task {
                await performSessionRestore()
                isRestoring = false
            }
            sessionRestoreTask = task
            await task.value
        }
        await endRejectedSession()
    }

    /// MATRIX-323: signs out the session if the server rejected its token.
    ///
    /// The observers of `MatrixClient.authenticationFailed` see only a
    /// change while their view is on screen. The token can be rejected
    /// before that: in a background launch on iOS, or on the Mac while only
    /// room windows are open. So a window or a scene that appears calls
    /// this. A soft logout keeps the store and the saved session
    /// (`MatrixClient.reset()`).
    public func endRejectedSession() async {
        guard matrixClient?.authenticationFailed == true else { return }
        Logger.viewCycle.info("the server rejected the token of the session: signing out")
        try? await reset()
    }

    /// MATRIX-309: Retry after a failed restore. It runs the restore again,
    /// or waits for the one that runs.
    public func retrySessionRestore() async {
        if isRestoring, let sessionRestoreTask {
            await sessionRestoreTask.value
            return
        }
        guard restoreFailed, matrixClient == nil, !signInRuns else { return }
        sessionRestoreTask = nil
        await restoreSavedSession()
    }

    private func performSessionRestore() async {
        defer { hasFinishedSessionRestore = true }
        guard matrixClient == nil else { return }

        let restored: MatrixClient?
        let result: SessionRestore
        do {
            result = try await restore()
        } catch {
            // MATRIX-304: a local failure, not a sign-out. The session stays
            // saved, and Retry runs this again.
            Logger.viewCycle.error("Failed to restore matrix session: \(error)")
            // MATRIX-309: a sign-in that ended during the wait is the session.
            // The restore can throw after the init of its client, so that
            // session takes the objects of the process again.
            restoreFailed = matrixClient == nil
            matrixClient?.claimSharedState()
            return
        }
        // MATRIX-324: a session that ended with a soft logout shows "Sign In
        // Again", from the one read of the restore.
        switch result {
        case let .restored(client): restored = client
        case .none: restored = nil
        case let .softLoggedOut(account):
            restored = nil
            if matrixClient == nil { softLogoutAccount = account }
        }
        // MATRIX-309: a sign-in ended during the wait. Its client is the
        // session, and its sign-in saved its session in the keychain. The
        // restored client goes, with no `reset()`, because that would remove
        // the saved session. Its sync did not start. It ends with no keychain
        // write and logs out its own device (`endUnusedRestore()`). Its init
        // can have run after the init of the new client, so the new session
        // takes the objects of the process again.
        if let signedIn = matrixClient {
            Logger.viewCycle.info("a sign-in ended during the restore: the restored client goes")
            if let restored {
                restored.keychainGate.end()
                let id = UUID()
                endingRestores[id] = Task {
                    await restored.endUnusedRestore()
                    endingRestores[id] = nil
                }
            }
            signedIn.claimSharedState()
            return
        }
        matrixClient = restored
        restoreFailed = false

        guard let matrixClient else { return }
        do {
            try await matrixClient.startSync()
        } catch {
            Logger.viewCycle.error("Failed to start sync: \(String(describing: error), privacy: .public)")
        }
    }

    /// Signs out and lets the client go.
    ///
    /// MATRIX-304: calls at the same time share one sign-out. When the
    /// homeserver rejects the token, each Mac window calls this, and the user
    /// can sign out at that time. A second sign-out that ended later could
    /// also remove the session of a new sign-in.
    public func reset() async throws {
        if let resetTask {
            await resetTask.value
            return
        }
        let task = Task { await performReset() }
        resetTask = task
        await task.value
    }

    private func performReset() async {
        // MATRIX-324: the sign-out of a soft logout keeps the device and
        // marks the saved session. Read before the reset: a sign-out that
        // the user starts during it does not keep the device.
        let client = matrixClient
        // The account from the client itself, not from a second keychain
        // read, which could fail and show the sign-in.
        var session: UserSession?
        if let client, let sdkSession = try? client.client?.session() {
            session = UserSession(session: sdkSession, storeID: client.storeID, storePassphrase: client.storePassphrase)
        }
        // The old SDK client must be gone before a sign-in again builds a new
        // client on its store.
        endedSDKClient = client?.client
        do {
            try await client?.reset()
        } catch {
            Logger.viewCycle.error("Failed to reset matrix client: \(error)")
        }
        // Before `matrixClient` is nil: the Mac main window then shows "Sign
        // In Again", not the sign-in.
        if client?.softLogout == true, let session {
            softLogoutAccount = SoftLogoutAccount(session)
        }
        matrixClient = nil
        didReset?()
        resetTask = nil
    }
}

extension KeptDeviceSessions {
    /// For a test of `AppState` that is not about a soft logout: no marker
    /// and no keychain.
    static var none: KeptDeviceSessions {
        KeptDeviceSessions(
            loadSaved: { nil },
            storeExists: { _ in false },
            buildClient: { _ in throw SignInAgainError.sessionChanged },
            save: { _ in false },
            remove: { _ in }
        )
    }
}
