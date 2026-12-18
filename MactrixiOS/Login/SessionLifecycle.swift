import Core
import Foundation
import Observation
import OSLog
import UIKit
import Utils

/// Owns the iOS session: keychain restore at launch, attaching a client after
/// sign-in, starting sync, and teardown after an auth error.
///
/// Signed-in state is read from `AppState.matrixClient`, not stored here. So
/// any `appState.reset()` (sign out from settings, or the identity-reset
/// banner) returns the app to the sign-in screen with no extra wiring.
///
/// This is the only place on iOS that calls `MatrixClient.startSync()` and
/// `MatrixClient.stopSync()`.
///
/// MATRIX-242: sync stops when every scene is in the background, and starts
/// again when the first scene becomes active (`SceneSyncLifecycle`). Each
/// start and stop runs after the one before it, so the SDK gets them in the
/// order the scenes changed.
///
/// MATRIX-325: sync also waits for an active scene at launch. A background
/// launch for a notification action has no scene: it restores the session
/// and starts no sync.
@MainActor @Observable
final class SessionLifecycle {
    enum Phase: Equatable {
        /// The keychain has a saved session, and its restore has not
        /// finished. MATRIX-297: with no saved session, the phase is
        /// `signedOut` from the first frame.
        case restoring
        /// MATRIX-304: the restore failed on this device (the keychain or
        /// the store). The session is still saved, so this is not a
        /// sign-out: the chat list's shape stays, with Retry.
        case restoreFailed
        case signedOut
        case signedIn
        /// MATRIX-324: the server ended the saved session with a soft logout
        /// and kept the device. "Sign In Again" shows for the account, and
        /// no restore runs. Also before the first restore: the launch reads
        /// the marker in its one keychain read, so no chat list shows.
        case softLoggedOut(SoftLogoutAccount)
    }

    let appState: AppState

    /// Whether the launch restore has its answer: a client, or no session to
    /// use. A failed restore is not an answer (MATRIX-304).
    private(set) var hasFinishedRestore = false
    /// MATRIX-304: whether the last restore failed. It stays true while a
    /// new try runs, so the screen does not change until the try has a
    /// result.
    private(set) var restoreFailed = false
    /// MATRIX-304: whether the user chose to sign in after a failed restore.
    /// The sign-in screen then has Back, and no restore runs.
    private(set) var signsInAgain = false

    @ObservationIgnored private let checkSavedSession: @MainActor () -> SavedSessionState
    @ObservationIgnored private let restore: @MainActor () async throws -> SessionRestore
    @ObservationIgnored private let startSync: @MainActor (MatrixClient) async throws -> Void
    @ObservationIgnored private let stopSync: @MainActor (MatrixClient) async -> Void
    @ObservationIgnored private let registerForPush: @MainActor (MatrixClient) async -> Void

    /// MATRIX-242: the phases of the scenes. MATRIX-325: a test reads it.
    @ObservationIgnored private(set) var scenes = SceneSyncLifecycle()
    /// MATRIX-242: the last sync start or stop. The next one waits for it.
    @ObservationIgnored private var lastSyncStep: Task<Void, Never>?
    /// MATRIX-297: whether the launch has a session to restore. Read one
    /// time, when the first view asks for the phase: a background launch
    /// with no scene does not need it. MATRIX-324: or a session that ended
    /// with a soft logout.
    @ObservationIgnored private lazy var savedSession = checkSavedSession()
    /// MATRIX-286: the restore that runs now.
    private var restoreTask: Task<Void, Never>?

    private static let subsystem = Bundle.main.bundleIdentifier ?? "io.davlin.matrixclient.ios"
    private static let logger = Logger(subsystem: subsystem, category: "session")
    /// MATRIX-242: the sync lifecycle logs in the category of Core's sync logs.
    private static let syncLogger = Logger(subsystem: subsystem, category: "matrix-client")

    /// MATRIX-242: how long the background task stays after the SDK stop
    /// returns. The SDK can still write to the store for a short time: the
    /// lease of the cross-process lock ends at the next renewal (50 ms in
    /// the pinned SDK), and a sync response that the SDK received before the
    /// stop is handled to its end.
    private static let settleAfterStop = Duration.milliseconds(500)

    /// - Parameters:
    ///   - savedSession: whether `restore` has a session to load, or a
    ///     session that ended with a soft logout (MATRIX-324). The default
    ///     reads the keychain through `MatrixClient.savedSessionState`.
    ///   - sessionRestore: loads the saved session, with what its one
    ///     keychain read found (MATRIX-324). The default is
    ///     `MatrixClient.restoreSavedSession`, the same call the Mac app uses.
    ///   - startSync: starts the sync loop of a new client, or restarts it.
    ///   - stopSync: stops the sync loop before iOS suspends the app.
    ///   - registerForPush: asks for notification permission and registers the
    ///     APNs pusher (MATRIX-89). It does not start sync.
    init(
        appState: AppState,
        savedSession: @escaping @MainActor () -> SavedSessionState = { MatrixClient.savedSessionState() },
        sessionRestore: @escaping @MainActor () async throws -> SessionRestore = { try await MatrixClient.restoreSavedSession() },
        startSync: @escaping @MainActor (MatrixClient) async throws -> Void = { try await $0.startSync() },
        stopSync: @escaping @MainActor (MatrixClient) async -> Void = { await $0.stopSync() },
        registerForPush: @escaping @MainActor (MatrixClient) async -> Void = { await PushRegistration.shared.sessionDidStart($0) }
    ) {
        self.appState = appState
        checkSavedSession = savedSession
        restore = sessionRestore
        self.startSync = startSync
        self.stopSync = stopSync
        self.registerForPush = registerForPush
        appState.didReset = { RoomListFavouriteMemory.remove() }
    }

    /// For a test: a restore that gives a client or nil.
    convenience init(
        appState: AppState,
        savedSession: @escaping @MainActor () -> SavedSessionState = { MatrixClient.savedSessionState() },
        restore: @escaping @MainActor () async throws -> MatrixClient?,
        startSync: @escaping @MainActor (MatrixClient) async throws -> Void = { try await $0.startSync() },
        stopSync: @escaping @MainActor (MatrixClient) async -> Void = { await $0.stopSync() },
        registerForPush: @escaping @MainActor (MatrixClient) async -> Void = { await PushRegistration.shared.sessionDidStart($0) }
    ) {
        self.init(
            appState: appState,
            savedSession: savedSession,
            sessionRestore: { try await SessionRestore(restore()) },
            startSync: startSync,
            stopSync: stopSync,
            registerForPush: registerForPush
        )
    }

    var phase: Phase {
        if appState.matrixClient != nil { return .signedIn }
        if let account = appState.softLogoutAccount { return .softLoggedOut(account) }
        if hasFinishedRestore || signsInAgain { return .signedOut }
        if restoreFailed { return .restoreFailed }
        switch savedSession {
        case .none: return .signedOut
        case .saved: return .restoring
        case let .softLoggedOut(account): return .softLoggedOut(account)
        }
    }

    /// Whether a restore runs now. With `restoreFailed`, the line shows it.
    var isRestoring: Bool { restoreTask != nil }

    /// Restores the saved session once per launch. With no session to use,
    /// the sign-in screen shows.
    ///
    /// MATRIX-304: a throw is a local failure, not a sign-out
    /// (`MatrixClient.attemptRestore`). The next call tries again: Retry, a
    /// scene that becomes active, Back on the sign-in screen, or the next
    /// notification action.
    ///
    /// MATRIX-286: the launch screen and a notification action (a background
    /// launch) can both ask. A second call waits for the restore that runs,
    /// so only one client restores.
    ///
    /// MATRIX-323: at its end it signs out a session whose token the server
    /// rejected. The token can be rejected in a background launch, before
    /// `SessionGate` observes the flag, and the gate calls this when it
    /// appears.
    func restoreOnLaunch() async {
        await startRestore().value
        await appState.endRejectedSession()
    }

    /// The restore that runs, or a new one.
    @discardableResult
    private func startRestore() -> Task<Void, Never> {
        if let restoreTask { return restoreTask }
        let task = Task {
            await restoreOnce()
            restoreTask = nil
        }
        restoreTask = task
        return task
    }

    private func restoreOnce() async {
        // One try or one sign-in at a time: a restore removes the stores of
        // other sessions, and its client saves its tokens in the keychain.
        guard !hasFinishedRestore, !signsInAgain else { return }
        guard appState.matrixClient == nil else {
            hasFinishedRestore = true
            return
        }

        do {
            let result = try await restore()
            restoreFailed = false
            switch result {
            case let .restored(client):
                hasFinishedRestore = true
                await attach(client)
            case .none:
                hasFinishedRestore = true
            case let .softLoggedOut(account):
                // MATRIX-324: from the one read of the restore. Before
                // `hasFinishedRestore`, so that the phase does not show the
                // sign-in for a moment.
                appState.showSignInAgain(for: account)
                hasFinishedRestore = true
            }
        } catch {
            Self.logger.error("failed to restore session: \(String(describing: error), privacy: .public)")
            restoreFailed = true
        }
    }

    /// MATRIX-304: shows the sign-in screen after a failed restore. It is
    /// the way out when the saved session never opens, for example with a
    /// damaged store. It deletes nothing: the saved session stays until a
    /// sign-in replaces it, and `goBackToRestore()` tries it again.
    ///
    /// It waits for a try that runs, and uses its session when it opens.
    func signInAgain() async {
        while let restoreTask {
            await restoreTask.value
        }
        guard phase == .restoreFailed else { return }
        Self.logger.info("the user signs in again after a failed restore")
        signsInAgain = true
    }

    /// MATRIX-304: Back on the sign-in screen that `signInAgain()` showed. It
    /// runs the restore again. Do not call it while a sign-in runs.
    func goBackToRestore() async {
        guard signsInAgain, appState.matrixClient == nil else { return }
        signsInAgain = false
        await restoreOnLaunch()
    }

    /// Makes a client the app's session, starts its sync loop, and registers
    /// for push. The push registration does not block: it can wait on the
    /// permission prompt.
    ///
    /// MATRIX-242: while every scene is in the background, sync does not
    /// start here. It starts when a scene becomes active. MATRIX-325: also
    /// before the first scene of the launch became active, for example in a
    /// background launch for a notification action, with no scene.
    func attach(_ client: MatrixClient) async {
        appState.matrixClient = client
        // MATRIX-304: a new sign-in replaced the session that did not open.
        hasFinishedRestore = true
        restoreFailed = false
        signsInAgain = false
        // MATRIX-323: no sync and no push registration for a session whose
        // token the server rejected. `restoreOnLaunch()` signs it out.
        guard !client.sessionHasEnded else {
            Self.logger.info("attach: the session ended; no sync and no push registration")
            return
        }
        if scenes.allowsSync {
            await enqueueSyncStep { await self.start(client) }.value
        } else {
            Self.syncLogger.info("sync lifecycle: start waits for an active scene")
        }
        Task { await registerForPush(client) }
    }

    /// Call when `MatrixClient.authenticationFailed` becomes true. A full
    /// reset, not only dropping the reference: otherwise the stale keychain
    /// session repeats the auth error at the next launch (MATRIX-48). After
    /// a soft logout the reset keeps the store and the saved session
    /// (MATRIX-323).
    func handleAuthenticationFailure() async {
        Self.logger.info("auth failed: tearing down the session")
        try? await appState.reset()
    }

    /// MATRIX-324: "Sign In Again" after a soft logout. It signs in on the
    /// kept device, and the new session starts as after a sign-in. A throw
    /// leaves the screen for another try.
    ///
    /// The screen can show before the restore at launch read the account.
    /// Both actions wait for it.
    func signInOnKeptDevice(username: String, password: String) async throws {
        while let restoreTask {
            await restoreTask.value
        }
        let client = try await appState.signInOnKeptDevice(username: username, password: password)
        await attach(client)
    }

    /// MATRIX-324: Sign Out on "Sign In Again". The kept store and the saved
    /// session go, and the sign-in shows.
    func signOutKeptDevice() async {
        while let restoreTask {
            await restoreTask.value
        }
        guard appState.softLogoutAccount != nil else { return }
        appState.signOutKeptDevice()
        hasFinishedRestore = true
    }

    /// MATRIX-242: records a change of one scene, and stops or starts sync
    /// when the change asks for it. `SceneSyncObserver` calls this.
    ///
    /// MATRIX-304: a failed restore runs again when a scene becomes active.
    /// In a background launch before the first unlock after a restart, the
    /// keychain item is locked. When the user opens the app, it is not.
    func scene(_ scene: String, did change: SceneSyncLifecycle.Change) {
        let action = scenes.scene(scene, did: change)
        if change == .entered(.active), phase == .restoreFailed {
            startRestore()
        }
        guard let action, let client = appState.matrixClient else { return }
        switch action {
        case .stopForBackground:
            stopForBackground(client)
        case .startForForeground:
            Self.syncLogger.info("sync lifecycle: start for foreground")
            // MATRIX-244: a push can set the app icon badge while the app
            // is in the background. Show the app's own count again.
            client.dockBadge.reapply()
            enqueueSyncStep { await self.start(client) }
        }
    }

    /// MATRIX-242: the Retry button of the chat list's sync line. The
    /// MATRIX-237 restart path, as the Mac sidebar's "Restart sync".
    ///
    /// MATRIX-304: while the SDK reports that sync runs, a start does
    /// nothing. The line then has Retry because the requests get no answer,
    /// so this stops them first.
    func retrySync() async {
        guard let client = appState.matrixClient else { return }
        Self.syncLogger.info("sync lifecycle: retry")
        await enqueueSyncStep {
            if self.isCurrent(client), client.syncStatusLine == .hidden {
                await self.stopSync(client)
            }
            await self.start(client)
        }.value
    }

    /// Stops sync inside a UIKit background task, so iOS lets the stop end
    /// before it suspends the app.
    private func stopForBackground(_ client: MatrixClient) {
        Self.syncLogger.info("sync lifecycle: stop for background")
        let backgroundTask = AppBackgroundTask(name: "Stop sync") {
            Self.syncLogger.error("sync lifecycle: the background time ended before the stop")
        }
        let stop = enqueueSyncStep {
            guard self.isCurrent(client) else { return }
            await self.stopSync(client)
            Self.syncLogger.info("sync lifecycle: stopped for background")
        }
        // Not a sync step: a start for the foreground does not wait for it.
        Task {
            await stop.value
            try? await Task.sleep(for: Self.settleAfterStop)
            backgroundTask.end()
        }
    }

    private func start(_ client: MatrixClient) async {
        guard isCurrent(client) else { return }
        do {
            try await startSync(client)
        } catch {
            // The sync line shows "Sync error" with Retry (MATRIX-242).
            // Same handling as the Mac `MainView`.
            Self.logger.error("failed to start sync: \(String(describing: error), privacy: .public)")
        }
    }

    /// Whether `client` is still the session. A step that waited can find
    /// it signed out.
    private func isCurrent(_ client: MatrixClient) -> Bool {
        appState.matrixClient === client && !client.sessionHasEnded
    }

    /// Runs `step` after the last sync step ends.
    @discardableResult
    private func enqueueSyncStep(_ step: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = lastSyncStep
        let task = Task {
            await previous?.value
            await step()
        }
        lastSyncStep = task
        return task
    }
}

/// MATRIX-242: a UIKit background task. iOS lets the app run until `end()`,
/// or until the background time ends. MATRIX-255: a notification action
/// uses it too (`NotificationActionRunner`).
@MainActor
final class AppBackgroundTask {
    private var identifier = UIBackgroundTaskIdentifier.invalid

    /// - Parameter onExpiry: called when the background time ends before
    ///   `end()`. The task ends after it.
    init(name: String, onExpiry: @escaping @MainActor () -> Void) {
        identifier = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated {
                onExpiry()
                self?.end()
            }
        }
    }

    func end() {
        guard identifier != .invalid else { return }
        UIApplication.shared.endBackgroundTask(identifier)
        identifier = .invalid
    }
}
