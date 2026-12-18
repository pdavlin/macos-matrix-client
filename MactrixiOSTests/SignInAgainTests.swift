@testable import Core
@testable import MactrixiOS
import MatrixRustSDK
import XCTest

/// MATRIX-324: after a soft logout the user signs in again on the same
/// device. The saved session gets a marker, the launch does not restore its
/// rejected token, and "Sign In Again" shows. Its sign-in builds a new client
/// on the saved store and sends the saved device ID. Sign Out removes the
/// store and the saved session. The rules of the sign-in itself are in
/// `SignInAgainLoginTests`. The fakes are in `SignInAgainFakes.swift`.
@MainActor
final class SignInAgainTests: XCTestCase {
    private struct ReadError: Error {}

    // MARK: - The launch

    /// The restore finds the marker in its one keychain read: no client, no
    /// sync, no push registration, and no second read.
    func testTheMarkerShowsSignInAgainAtLaunchWithOneRead() async {
        let keychain = KeptKeychain(KeptSession.marked())
        var pushRegistrations = 0
        var syncStarts = 0
        let lifecycle = SessionLifecycle(
            appState: AppState(sessionRestore: { .none }, keptDevice: KeptDeviceFake(keychain).sessions),
            savedSession: { MatrixClient.savedSessionState(policy: .anySession) { keychain.saved } },
            sessionRestore: { try await MatrixClient.restoreSavedSession(policy: .anySession) { keychain.read() } },
            startSync: { _ in syncStarts += 1 },
            registerForPush: { _ in pushRegistrations += 1 }
        )
        lifecycle.scene("scene", did: .entered(.active))

        XCTAssertEqual(lifecycle.phase, .softLoggedOut(KeptSession.account))

        await lifecycle.restoreOnLaunch()

        XCTAssertEqual(lifecycle.phase, .softLoggedOut(KeptSession.account))
        XCTAssertEqual(lifecycle.appState.softLogoutAccount, KeptSession.account)
        XCTAssertEqual(keychain.reads, 1)
        XCTAssertEqual(syncStarts, 0)
        XCTAssertEqual(pushRegistrations, 0)
        XCTAssertEqual(keychain.saved?.isSoftLoggedOut, true)
    }

    /// The Mac: the main window shows "Sign In Again", not the sign-in sheet.
    func testTheMacRestoreShowsSignInAgain() async {
        let keychain = KeptKeychain(KeptSession.marked())
        let appState = AppState(
            sessionRestore: { try await MatrixClient.restoreSavedSession(policy: .anySession) { keychain.read() } },
            keptDevice: KeptDeviceFake(keychain).sessions
        )

        await appState.restoreSavedSession()

        XCTAssertNil(appState.matrixClient)
        XCTAssertEqual(appState.softLogoutAccount, KeptSession.account)
        XCTAssertFalse(appState.needsSignIn)
        XCTAssertFalse(appState.restoreFailed)
        XCTAssertEqual(keychain.reads, 1)
    }

    /// A failed read is Retry, not the sign-in, which makes a new device.
    func testAFailedReadAtLaunchShowsRetryNotTheSignIn() async {
        let restore: @MainActor () async throws -> SessionRestore = {
            try await MatrixClient.restoreSavedSession(policy: .anySession) { throw ReadError() }
        }
        let appState = AppState(sessionRestore: restore)
        await appState.restoreSavedSession()
        XCTAssertTrue(appState.restoreFailed)
        XCTAssertFalse(appState.needsSignIn)

        let lifecycle = SessionLifecycle(
            appState: AppState(sessionRestore: { .none }),
            savedSession: { .saved },
            sessionRestore: restore,
            startSync: { _ in },
            registerForPush: { _ in }
        )
        await lifecycle.restoreOnLaunch()
        XCTAssertEqual(lifecycle.phase, .restoreFailed)
    }

    // MARK: - A soft logout in the session, and the sign-in again

    /// The whole path: the server ends the session with a soft logout, the
    /// sign-out marks the saved session and shows "Sign In Again", and the
    /// sign-in again uses a new client on the same store, with the saved
    /// device ID, after the old SDK client is gone. The new session syncs,
    /// and the saved session has no marker.
    func testASoftLogoutThenASignInAgainUsesTheSameDeviceAndStore() async throws {
        let run = try await signedIn()
        defer { run.removeStore() }
        weak let oldSDKClient = run.old.client as AnyObject?
        XCTAssertFalse(run.old.rooms.isEmpty)

        try await run.softLogout()

        let account = try XCTUnwrap(run.lifecycle.appState.softLogoutAccount)
        XCTAssertEqual(run.lifecycle.phase, .softLoggedOut(account))
        XCTAssertEqual(account.deviceID, "DEVICE")
        XCTAssertEqual(account.storeID, run.old.storeID)
        XCTAssertEqual(run.keychain.saved?.isSoftLoggedOut, true)
        XCTAssertNil(run.old.client)
        XCTAssertTrue(run.old.rooms.isEmpty, "no SDK room holds the old client")
        XCTAssertTrue(run.storeExists)

        try await run.lifecycle.signInOnKeptDevice(username: "dev", password: "secret")

        XCTAssertNil(oldSDKClient, "the old SDK client is gone")
        let new = try XCTUnwrap(run.lifecycle.appState.matrixClient)
        XCTAssertFalse(new === run.old)
        XCTAssertEqual(run.lifecycle.phase, .signedIn)
        XCTAssertEqual(run.fake.builds.map(\.storeID), [run.old.storeID])
        XCTAssertEqual(run.fake.builds.first?.storePassphrase, run.old.storePassphrase)
        XCTAssertEqual(
            run.fake.logins,
            [.init(username: KeptSession.user, password: "secret", initialDeviceName: nil, deviceId: "DEVICE")]
        )
        XCTAssertEqual(new.storeID, run.old.storeID)
        XCTAssertTrue(new.client === run.fake.clients.first)
        XCTAssertEqual(try new.userSession().deviceID, "DEVICE")
        XCTAssertEqual(run.keychain.saved?.storeID, run.old.storeID)
        XCTAssertEqual(run.keychain.saved?.isSoftLoggedOut, false, "the marker is cleared")
        XCTAssertEqual(run.keychain.saved?.accessToken, "new-token")
        XCTAssertNil(run.lifecycle.appState.softLogoutAccount)
        XCTAssertTrue(run.syncStarts.last === new, "the new session syncs")
        XCTAssertTrue(run.storeExists)
        try await waitForCondition { run.pushRegistrations.last === new }

        await endTestSession(new, run.keychain)
    }

    /// A view or a model that keeps the old SDK client: no second client on
    /// the store, and a clear error.
    func testAnOldClientThatStaysOpenIsRefused() async throws {
        let run = try await signedIn()
        defer { run.removeStore() }
        let kept = try XCTUnwrap(run.old.client)
        try await run.softLogout()
        run.lifecycle.appState.endedClientWait = .milliseconds(100)

        do {
            try await run.lifecycle.signInOnKeptDevice(username: "dev", password: "secret")
            XCTFail("signed in beside the old client")
        } catch {
            XCTAssertEqual(error as? SignInAgainError, .oldSessionOpen)
        }

        XCTAssertTrue(run.fake.builds.isEmpty)
        XCTAssertTrue(run.fake.logins.isEmpty)
        XCTAssertNotNil(run.lifecycle.appState.softLogoutAccount)
        withExtendedLifetime(kept) {}
    }

    /// A hard logout removes the session and sets no marker.
    func testAHardLogoutSetsNoMarker() async throws {
        let run = try await signedIn()
        defer { run.removeStore() }

        run.old.didReceiveAuthError(isSoftLogout: false)
        try await waitForCondition { run.old.authenticationFailed }
        await run.lifecycle.handleAuthenticationFailure()

        XCTAssertEqual(run.lifecycle.phase, .signedOut)
        XCTAssertNil(run.lifecycle.appState.softLogoutAccount)
        // The fake removal of the sign-out leaves the item. It has no marker.
        XCTAssertEqual(run.keychain.saved?.isSoftLoggedOut, false)
        XCTAssertEqual(run.removals, 1)
    }

    // MARK: - Sign Out

    func testSignOutRemovesTheStoreTheItemAndTheMarker() async {
        let keychain = KeptKeychain(KeptSession.marked())
        let fake = KeptDeviceFake(keychain)
        let lifecycle = SessionLifecycle(
            appState: AppState(sessionRestore: { .none }, keptDevice: fake.sessions),
            savedSession: { MatrixClient.savedSessionState(policy: .anySession) { keychain.saved } },
            sessionRestore: { try await MatrixClient.restoreSavedSession(policy: .anySession) { keychain.read() } },
            startSync: { _ in },
            registerForPush: { _ in }
        )
        var resets = 0
        lifecycle.appState.didReset = { resets += 1 }
        await lifecycle.restoreOnLaunch()
        // A wrong password first, so a client with no session is kept.
        _ = try? await lifecycle.signInOnKeptDevice(username: KeptSession.user, password: "wrong")

        await lifecycle.signOutKeptDevice()

        XCTAssertEqual(fake.removed, [KeptSession.account])
        XCTAssertNil(keychain.saved)
        XCTAssertNil(lifecycle.appState.softLogoutAccount)
        XCTAssertEqual(lifecycle.phase, .signedOut)
        XCTAssertEqual(resets, 1)
        XCTAssertEqual(fake.logins.count, 1)
    }

    /// The folders of the store go with the Sign Out of the live app. An ID
    /// that is not one folder name removes nothing, so no store root goes.
    func testTheStoreFoldersAreRemovedOnlyForAFolderName() throws {
        let storeID = "SignInAgainTests-\(UUID())"
        let folders = [URL.sessionData(for: storeID), URL.sessionCaches(for: storeID)]
        for folder in folders {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { MatrixClient.removeStoreFolders(of: storeID) }

        for badID in ["", ".", "..", "../\(storeID)", "a/b", "/"] {
            XCTAssertFalse(MatrixClient.removeStoreFolders(of: badID), badID)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: folders[0].path(percentEncoded: false)))

        XCTAssertTrue(MatrixClient.removeStoreFolders(of: storeID))

        for folder in folders {
            XCTAssertFalse(FileManager.default.fileExists(atPath: folder.path(percentEncoded: false)))
        }
    }

    // MARK: - The Notification Service Extension

    /// A marked item is no session: the extension builds no client and
    /// sends no request with the rejected token. The store exists, so only
    /// the marker refuses it.
    func testTheExtensionDoesNotUseAMarkedSession() async throws {
        let storeID = "SignInAgainTests-\(UUID())"
        try FileManager.default.createDirectory(at: .sessionData(for: storeID), withIntermediateDirectories: true)
        defer { MatrixClient.removeStoreFolders(of: storeID) }
        let keychain = KeptKeychain(KeptSession.marked(storeID: storeID))

        do {
            _ = try await MatrixClient.notificationServiceClient(inAppGroupContainer: true) { keychain.read() }
            XCTFail("the extension used a marked session")
        } catch NotificationServiceClientError.noSavedSession {
            // Expected.
        } catch {
            XCTFail("unexpected error \(error)")
        }
        XCTAssertEqual(keychain.reads, 1)
    }

    // MARK: - Helpers

    @MainActor
    private final class Run {
        let old: MatrixClient
        let keychain: KeptKeychain
        let fake: KeptDeviceFake
        var lifecycle: SessionLifecycle!
        var removals = 0
        var syncStarts: [MatrixClient] = []
        var pushRegistrations: [MatrixClient] = []

        init(old: MatrixClient, keychain: KeptKeychain, fake: KeptDeviceFake) {
            self.old = old
            self.keychain = keychain
            self.fake = fake
        }

        var storeExists: Bool {
            FileManager.default.fileExists(atPath: URL.sessionData(for: old.storeID).path(percentEncoded: false))
        }

        func removeStore() {
            MatrixClient.removeStoreFolders(of: old.storeID)
        }

        /// The server rejects the token with a soft logout, and the gate
        /// signs the session out.
        func softLogout() async throws {
            old.didReceiveAuthError(isSoftLogout: true)
            try await waitForCondition { self.old.authenticationFailed }
            await lifecycle.handleAuthenticationFailure()
        }
    }

    /// A restored session with a store folder, a room in its list, and its
    /// saved session in a keychain in memory.
    private func signedIn() async throws -> Run {
        let old = try await HookedClient.makeClient(WaitLog())
        let session = try old.liveClient().session()
        let keychain = KeptKeychain(UserSession(session: session, storeID: old.storeID, storePassphrase: old.storePassphrase))
        old.keychainGate.use(keychain.store)
        // A room of the list. Each SDK room holds the SDK client.
        old.rooms = [SidebarRoom(room: FakeSDKRoom("!room", FakeSDKLog()))]
        let run = Run(old: old, keychain: keychain, fake: KeptDeviceFake(keychain))
        old.removeSavedSession = { run.removals += 1 }
        run.lifecycle = SessionLifecycle(
            appState: AppState(restore: { old }, keptDevice: run.fake.sessions),
            savedSession: { .saved },
            restore: { old },
            startSync: { run.syncStarts.append($0) },
            registerForPush: { run.pushRegistrations.append($0) }
        )
        run.lifecycle.scene("scene", did: .entered(.active))
        try FileManager.default.createDirectory(at: .sessionData(for: old.storeID), withIntermediateDirectories: true)
        await run.lifecycle.restoreOnLaunch()
        XCTAssertEqual(run.lifecycle.phase, .signedIn)
        XCTAssertTrue(run.syncStarts.last === old)
        return run
    }
}
