@testable import Core
import MatrixRustSDK
import Models
import XCTest

/// MATRIX-309: on the Mac a failed restore has Retry, in the main window
/// and in each room window, and Sign In. A Retry and a sign-in must not
/// leave two clients, or a client that syncs with no owner. `AppState` is
/// in Core, so it runs here with the clients of `SyncStartTests`.
@MainActor
final class AppStateSignInRaceTests: XCTestCase {
    private struct KeychainLocked: Error {}

    /// The one saved session, in memory and not in the keychain.
    private final class MemoryKeychain: @unchecked Sendable {
        private let lock = NSLock()
        private var item: UserSession?

        var saved: UserSession? {
            lock.withLock { item }
        }

        var store: UserSessionStore {
            UserSessionStore(
                save: { session in self.lock.withLock { self.item = session } },
                load: { self.lock.withLock { self.item } }
            )
        }

        /// Gives `clients` this keychain, with the session of `saved`.
        @MainActor func install(_ clients: [MatrixClient], saved: MatrixClient) {
            lock.withLock { item = MemoryKeychain.session(of: saved, token: "saved") }
            clients.forEach { $0.keychainGate.use(store) }
        }

        @MainActor static func session(of client: MatrixClient, token: String) -> UserSession {
            UserSession(session: refresh(token), storeID: client.storeID, storePassphrase: client.storePassphrase)
        }

        static func refresh(_ token: String) -> Session {
            Session(
                accessToken: token,
                refreshToken: "refresh",
                userId: "@dev:example.org",
                deviceId: "DEVICE",
                homeserverUrl: "http://127.0.0.1:1",
                oauthData: nil,
                slidingSyncVersion: .native
            )
        }
    }

    @MainActor private final class Seen {
        var loaded: String?
        var logouts = 0
    }

    @MainActor private final class Log {
        var restores = 0
        var saved: [MatrixClient] = []
        var built: MatrixClient?
    }

    /// Sequence B: a sign-in ends after a Retry opened the saved session
    /// (the sheet closed during the browser step of an OAuth sign-in). The
    /// restored session is signed out, the new one is the session, its sync
    /// starts, and it is saved again.
    ///
    /// The sign-out of the restored session does not clear the objects of
    /// the process, which the new client set when it was built.
    func testASignInAfterARestoreSignsOutTheRestoredSession() async throws {
        let restored = try await HookedClient.makeClient(WaitLog())
        let signedIn = try await HookedClient.makeClient(WaitLog())
        ThreadFollowStore.shared.menuStates.store(isFollowed: true, root: "$root", at: Date())
        let keychain = MemoryKeychain()
        let log = Log()
        let appState = AppState(restore: { restored }, saveSession: { log.saved.append($0) })
        await appState.restoreSavedSession()
        XCTAssertTrue(appState.matrixClient === restored)

        await appState.installSignedIn(signedIn)
        keychain.install([restored, signedIn], saved: signedIn)
        // A token refresh of the signed-out client does not write over the
        // new session; one of the new client does.
        restored.saveSessionInKeychain(session: MemoryKeychain.refresh("restored"))
        XCTAssertEqual(keychain.saved?.storeID, signedIn.storeID)
        signedIn.saveSessionInKeychain(session: MemoryKeychain.refresh("refreshed"))
        XCTAssertEqual(keychain.saved?.accessToken, "refreshed")

        XCTAssertTrue(appState.matrixClient === signedIn)
        XCTAssertNil(restored.client)
        XCTAssertNil(restored.syncService)
        XCTAssertTrue(signedIn.syncServiceStarted)
        XCTAssertEqual(log.saved.count, 1)
        XCTAssertTrue(log.saved.first === signedIn)
        XCTAssertTrue(MatrixClient.sharedStateOwner === signedIn)
        XCTAssertEqual(ThreadFollowStore.shared.menuStates.states.isFollowed("$root"), true)
        try await appState.reset()
    }

    /// Sequence B, with a restored client that was built after the client
    /// of the sign-in: the new session takes the objects of the process back.
    func testASignInTakesTheSharedStateFromARestoreBuiltAfterIt() async throws {
        let signedIn = try await HookedClient.makeClient(WaitLog())
        let restored = try await HookedClient.makeClient(WaitLog())
        XCTAssertTrue(MatrixClient.sharedStateOwner === restored)
        let appState = AppState(restore: { restored })
        await appState.restoreSavedSession()

        await appState.installSignedIn(signedIn)

        XCTAssertTrue(appState.matrixClient === signedIn)
        XCTAssertTrue(MatrixClient.sharedStateOwner === signedIn)
        try await appState.reset()
        XCTAssertNil(MatrixClient.sharedStateOwner)
    }

    /// The usual sign-in: no other client, nothing to sign out or save.
    func testASignInWithNoSessionStartsItsSync() async throws {
        let signedIn = try await HookedClient.makeClient(WaitLog())
        let log = Log()
        let appState = AppState(restore: { nil }, saveSession: { log.saved.append($0) })

        await appState.installSignedIn(signedIn)

        XCTAssertTrue(appState.matrixClient === signedIn)
        XCTAssertTrue(signedIn.syncServiceStarted)
        XCTAssertTrue(log.saved.isEmpty)
        try await appState.reset()
    }

    /// Sequence C: a sign-in ends while a Retry restores. The sign-in is the
    /// session. The restored client gets no sync, and no sign-out, which
    /// would remove the saved session of the sign-in. The restored client was
    /// built last, so the sign-in takes the objects of the process back.
    func testASignInDuringARestoreKeepsTheSignIn() async throws {
        let signedIn = try await HookedClient.makeClient(WaitLog())
        let restored = try await HookedClient.makeClient(WaitLog())
        let keychain = MemoryKeychain()
        keychain.install([restored, signedIn], saved: signedIn)
        let gate = AsyncStream<Void>.makeStream()
        let log = Log()
        let appState = AppState(restore: {
            log.restores += 1
            if log.restores == 1 { throw KeychainLocked() }
            for await _ in gate.stream {}
            return restored
        })
        await appState.restoreSavedSession()
        XCTAssertTrue(appState.restoreFailed)

        let retry = Task { await appState.retrySessionRestore() }
        while log.restores < 2 {
            await Task.yield()
        }
        await appState.installSignedIn(signedIn)
        gate.continuation.finish()
        await retry.value

        XCTAssertTrue(appState.matrixClient === signedIn)
        XCTAssertFalse(appState.restoreFailed)
        XCTAssertNil(restored.syncService)
        XCTAssertNotNil(restored.client, "no sign-out of the restored session")
        XCTAssertTrue(MatrixClient.sharedStateOwner === signedIn)
        for ending in appState.endingRestores.values {
            await ending.value
        }
        XCTAssertTrue(appState.endingRestores.isEmpty, "a finished logout is removed")
        // The dropped client's token refresh does not write over the session
        // of the sign-in, also with the store ID of the saved session.
        keychain.install([restored, signedIn], saved: restored)
        restored.saveSessionInKeychain(session: MemoryKeychain.refresh("restored"))
        XCTAssertEqual(keychain.saved?.accessToken, "saved")
        keychain.install([restored, signedIn], saved: signedIn)
        signedIn.saveSessionInKeychain(session: MemoryKeychain.refresh("refreshed"))
        XCTAssertEqual(keychain.saved?.accessToken, "refreshed")
        try await appState.reset()
    }

    /// Sequence C, with a restore that fails: the sign-in is the session,
    /// and the Mac does not show "Could Not Open Chats" after its sign-out.
    /// The restore throws after it built its client, so the sign-in takes
    /// the objects of the process back.
    func testARestoreThatFailsDuringASignInIsNotAFailure() async throws {
        let signedIn = try await HookedClient.makeClient(WaitLog())
        let gate = AsyncStream<Void>.makeStream()
        let log = Log()
        let appState = AppState(restore: {
            log.restores += 1
            if log.restores == 2 {
                for await _ in gate.stream {}
                log.built = try await HookedClient.makeClient(WaitLog())
            }
            throw KeychainLocked()
        })
        await appState.restoreSavedSession()

        let retry = Task { await appState.retrySessionRestore() }
        while log.restores < 2 {
            await Task.yield()
        }
        await appState.installSignedIn(signedIn)
        gate.continuation.finish()
        await retry.value

        XCTAssertTrue(appState.matrixClient === signedIn)
        XCTAssertFalse(appState.restoreFailed)
        XCTAssertNotNil(log.built)
        XCTAssertTrue(MatrixClient.sharedStateOwner === signedIn)
        try await appState.reset()
        XCTAssertFalse(appState.restoreFailed)
    }

    /// A sign-out of the one session clears the objects of the process
    /// (MATRIX-191, MATRIX-261).
    func testASignOutOfTheOneSessionClearsTheSharedStores() async throws {
        let client = try await HookedClient.makeClient(WaitLog())
        let link = try XCTUnwrap(MusicLink.classify("https://open.spotify.com/track/4uLU6hMCjMI75M1A2tKUQC"))
        ThreadFollowStore.shared.menuStates.store(isFollowed: true, root: "$root", at: Date())
        let appState = AppState(restore: { client })
        await appState.restoreSavedSession()
        XCTAssertTrue(MatrixClient.sharedStateOwner === client)

        try await appState.reset()

        XCTAssertNil(ThreadFollowStore.shared.menuStates.states.isFollowed("$root"))
        XCTAssertNil(MusicLinkTitleStore.shared.load(link), "the store has no read")
        XCTAssertNil(MatrixClient.sharedStateOwner)
    }

    /// A sign-out stops the saves at once, and the loads only after its
    /// logout: on iOS the logout can need the tokens that the Notification
    /// Service Extension refreshed.
    func testASignOutStopsTheSavesAtOnceAndTheLoadsAfterItsLogout() async throws {
        let client = try await HookedClient.makeClient(WaitLog())
        let keychain = MemoryKeychain()
        keychain.install([client], saved: client)
        let hooked = try XCTUnwrap(client.client as? HookedClient)
        let seen = Seen()
        hooked.duringLogout = { @MainActor in
            seen.logouts += 1
            client.saveSessionInKeychain(session: MemoryKeychain.refresh("during"))
            seen.loaded = (try? client.retrieveSessionFromKeychain(userId: "@dev:example.org"))?.accessToken
        }
        defer { hooked.duringLogout = nil }
        let appState = AppState(restore: { client })
        await appState.restoreSavedSession()

        try await appState.reset()

        XCTAssertEqual(seen.logouts, 1)
        XCTAssertEqual(seen.loaded, "saved", "the logout can load")
        XCTAssertEqual(keychain.saved?.accessToken, "saved", "no save after the sign-out began")
        client.saveSessionInKeychain(session: MemoryKeychain.refresh("after"))
        XCTAssertEqual(keychain.saved?.accessToken, "saved", "no save after the sign-out")
        XCTAssertThrowsError(try client.retrieveSessionFromKeychain(userId: "@dev:example.org"), "no load after the logout")
    }
}
