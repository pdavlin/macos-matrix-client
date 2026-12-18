@testable import Core
@testable import MactrixiOS
import MatrixRustSDK
import XCTest

/// MATRIX-323: the homeserver rejects the token while sync runs. With a soft
/// logout the app only logged it, and sync sent the rejected token without
/// end. Now sync stops at the first callback and the sign-in shows, as for a
/// hard logout. The server keeps the device of a soft logout, so the store
/// and the saved session stay, and the app does not log out.
///
/// The SDK client is real, with a session that no server knows and an
/// address where nothing answers (`SyncStartTests`).
@MainActor
final class SoftLogoutTests: XCTestCase {
    func testASoftLogoutStopsSyncAndShowsTheSignIn() async throws {
        let run = try await signedIn()
        defer { run.removeStore() }

        run.client.didReceiveAuthError(isSoftLogout: true)
        try await run.waitForTheStop()

        // Before the teardown: the callback itself stops sync.
        XCTAssertTrue(run.client.authenticationFailed)
        XCTAssertTrue(run.client.sessionHasEnded)
        XCTAssertEqual(run.waits.names.last, "stop", "\(run.waits.names)")

        await run.lifecycle.handleAuthenticationFailure()

        XCTAssertEqual(Self.signInAgainUser(run.lifecycle.phase), "@dev:example.org", "MATRIX-324: Sign In Again")
        XCTAssertNil(run.client.client)
        XCTAssertEqual(run.removals, 0, "the saved session stays")
        XCTAssertFalse(run.waits.names.contains("logout"), "\(run.waits.names)")
        XCTAssertTrue(run.storeExists, "the store with the device's keys stays")
    }

    func testAHardLogoutStopsSyncAndRemovesTheSession() async throws {
        let run = try await signedIn()
        defer { run.removeStore() }

        run.client.didReceiveAuthError(isSoftLogout: false)
        try await run.waitForTheStop()

        XCTAssertTrue(run.client.authenticationFailed)
        XCTAssertTrue(run.client.sessionHasEnded)
        XCTAssertEqual(run.waits.names.last, "stop", "\(run.waits.names)")

        await run.lifecycle.handleAuthenticationFailure()

        XCTAssertEqual(run.lifecycle.phase, .signedOut)
        XCTAssertNil(run.client.client)
        XCTAssertEqual(run.removals, 1)
        XCTAssertEqual(run.waits.names.last, "logout", "\(run.waits.names)")
        XCTAssertFalse(run.storeExists)
    }

    /// The SDK calls again for each request that it retries. Only the first
    /// call acts: one stop, and a later hard logout does not change it.
    func testOnlyTheFirstCallbackActs() async throws {
        let run = try await signedIn()
        defer { run.removeStore() }

        run.client.didReceiveAuthError(isSoftLogout: true)
        run.client.didReceiveAuthError(isSoftLogout: false)
        run.client.didReceiveAuthError(isSoftLogout: true)
        try await run.waitForTheStop()
        for _ in 0 ..< 50 {
            await Task.yield()
        }

        XCTAssertEqual(run.waits.names.filter { $0 == "stop" }.count, 1, "\(run.waits.names)")
        XCTAssertTrue(run.client.softLogout)
        try await run.client.reset()
    }

    // MARK: - The token is rejected before a view observes the flag

    /// The token is already rejected when the session attaches, for example
    /// after a notification action restored it in a background launch. It
    /// gets no sync and no push registration, and the restore signs it out.
    /// The scene is active here, so only the rejected token stops the sync
    /// start (MATRIX-325: with no scene, no sync starts).
    func testARejectedClientGetsNoSyncAndNoPushAtTheAttach() async throws {
        let waits = WaitLog()
        let client = try await HookedClient.makeClient(waits)
        var removals = 0
        client.removeSavedSession = { removals += 1 }
        let store = URL.sessionData(for: client.storeID)
        try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: store) }
        client.didReceiveAuthError(isSoftLogout: true)
        try await waitUntil { client.authenticationFailed }
        var pushRegistrations = 0
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            savedSession: { .saved },
            restore: { client },
            registerForPush: { _ in pushRegistrations += 1 }
        )
        lifecycle.scene("scene", did: .entered(.active))

        await lifecycle.restoreOnLaunch()
        for _ in 0 ..< 50 {
            await Task.yield()
        }

        XCTAssertEqual(pushRegistrations, 0)
        XCTAssertFalse(waits.names.contains("finish"), "no sync start: \(waits.names)")
        XCTAssertEqual(Self.signInAgainUser(lifecycle.phase), "@dev:example.org", "MATRIX-324: Sign In Again")
        XCTAssertEqual(removals, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.path(percentEncoded: false)))
    }

    /// The token is rejected while no `SessionGate` observes the flag. When
    /// the gate appears, its restore call signs the session out.
    func testARejectionBeforeTheGateSignsOutWhenItAppears() async throws {
        let run = try await signedIn()
        defer { run.removeStore() }
        run.client.didReceiveAuthError(isSoftLogout: true)
        try await run.waitForTheStop()
        XCTAssertEqual(run.lifecycle.phase, .signedIn)

        // What `SessionGate.task` calls.
        await run.lifecycle.restoreOnLaunch()

        XCTAssertEqual(Self.signInAgainUser(run.lifecycle.phase), "@dev:example.org", "MATRIX-324: Sign In Again")
        XCTAssertNil(run.client.client)
        XCTAssertEqual(run.removals, 0)
        XCTAssertTrue(run.storeExists)
    }

    /// The Mac: the token is rejected while only room windows are open, or
    /// during the restore. A window that appears signs the session out.
    func testAMacWindowThatAppearsSignsOutARejectedSession() async throws {
        for isSoftLogout in [false, true] {
            for rejectedInTheRestore in [true, false] {
                let label = "soft logout: \(isSoftLogout), rejected in the restore: \(rejectedInTheRestore)"
                let waits = WaitLog()
                let client = try await HookedClient.makeClient(waits)
                var removals = 0
                client.removeSavedSession = { removals += 1 }
                let appState = AppState(restore: {
                    if rejectedInTheRestore {
                        client.didReceiveAuthError(isSoftLogout: isSoftLogout)
                        try await self.waitUntil { client.authenticationFailed }
                    }
                    return client
                })

                await appState.restoreSavedSession()
                if !rejectedInTheRestore {
                    XCTAssertNotNil(appState.matrixClient, label)
                    XCTAssertTrue(client.syncServiceStarted, label)
                    client.didReceiveAuthError(isSoftLogout: isSoftLogout)
                    try await waitUntil { waits.names.contains("stop") }
                    // A room window or the main window appears.
                    await appState.restoreSavedSession()
                }

                XCTAssertNil(appState.matrixClient, label)
                XCTAssertEqual(removals, isSoftLogout ? 0 : 1, label)
                XCTAssertEqual(waits.names.contains("logout"), !isSoftLogout, label)
            }
        }
    }

    /// The user signs out, and a soft-logout callback comes during the
    /// sign-out. The sign-out still removes the store and the saved session.
    func testASoftLogoutDuringASignOutDoesNotKeepTheStore() async throws {
        let run = try await signedIn()
        defer { run.removeStore() }
        // The next wait is the stop of the sync service in `reset()`.
        run.waits.end(at: run.waits.names.count) {
            run.client.didReceiveAuthError(isSoftLogout: true)
            for _ in 0 ..< 50 {
                await Task.yield()
            }
        }

        try await run.lifecycle.appState.reset()

        XCTAssertEqual(run.lifecycle.phase, .signedOut)
        XCTAssertFalse(run.client.softLogout)
        XCTAssertEqual(run.removals, 1)
        XCTAssertTrue(run.waits.names.contains("logout"), "\(run.waits.names)")
        XCTAssertFalse(run.storeExists)
    }

    // MARK: - Helpers

    /// MATRIX-324: the user of "Sign In Again", which a soft logout shows.
    private static func signInAgainUser(_ phase: SessionLifecycle.Phase) -> String? {
        guard case let .softLoggedOut(account) = phase else { return nil }
        return account.userID
    }

    /// A bounded wait: a condition that does not become true fails the test.
    private func waitUntil(_ condition: @MainActor () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(2)
        while !condition(), ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertTrue(condition(), "the condition did not become true")
    }

    @MainActor
    private final class Run {
        let waits: WaitLog
        let client: MatrixClient
        let lifecycle: SessionLifecycle
        var removals = 0
        let store: URL

        init(waits: WaitLog, client: MatrixClient, lifecycle: SessionLifecycle) {
            self.waits = waits
            self.client = client
            self.lifecycle = lifecycle
            store = .sessionData(for: client.storeID)
        }

        var storeExists: Bool {
            FileManager.default.fileExists(atPath: store.path(percentEncoded: false))
        }

        /// A bounded wait, so that a callback that does not stop sync fails
        /// the test and does not hang it.
        func waitForTheStop() async throws {
            let end = ContinuousClock.now + .seconds(2)
            while !waits.names.contains("stop"), ContinuousClock.now < end {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(waits.names.contains("stop"), "sync did not stop: \(waits.names)")
        }

        func removeStore() {
            try? FileManager.default.removeItem(at: store)
        }
    }

    /// A restored session with sync started, and a store folder.
    private func signedIn() async throws -> Run {
        let waits = WaitLog()
        let client = try await HookedClient.makeClient(waits)
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            savedSession: { .saved },
            restore: { client },
            registerForPush: { _ in }
        )
        lifecycle.scene("scene", did: .entered(.active))
        let run = Run(waits: waits, client: client, lifecycle: lifecycle)
        client.removeSavedSession = { run.removals += 1 }
        try FileManager.default.createDirectory(at: run.store, withIntermediateDirectories: true)

        await lifecycle.restoreOnLaunch()

        XCTAssertEqual(lifecycle.phase, .signedIn)
        XCTAssertTrue(client.syncServiceStarted)
        XCTAssertEqual(waits.names.last, "start")
        return run
    }
}
