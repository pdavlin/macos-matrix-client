@testable import Core
@testable import MactrixiOS
import Utils
import XCTest

/// MATRIX-83: launch restore and the signed-out route.
///
/// Most of these tests cover the paths that end signed out. The dev-account
/// smoke covers a session that syncs.
@MainActor
final class SessionLifecycleTests: XCTestCase {
    private struct TestError: Error {}

    @MainActor
    private final class Counter {
        var value = 0
    }

    func testPhaseIsRestoringBeforeTheRestoreRuns() {
        let lifecycle = SessionLifecycle(appState: AppState(), savedSession: { .saved }, restore: { nil }, startSync: { _ in })

        XCTAssertEqual(lifecycle.phase, .restoring)
    }

    /// MATRIX-297: with no saved session, the sign-in screen shows from the
    /// first frame, before the restore runs.
    func testNoSavedSessionIsSignedOutBeforeTheRestoreRuns() {
        let lifecycle = SessionLifecycle(appState: AppState(), savedSession: { .none }, restore: { nil }, startSync: { _ in })

        XCTAssertEqual(lifecycle.phase, .signedOut)
    }

    /// MATRIX-297: the default check goes through `SessionRestorePolicy`.
    /// This test host has no dev account, so it has no saved session.
    func testATestHostIsSignedOutBeforeTheRestoreRuns() throws {
        try XCTSkipUnless(SessionRestorePolicy.current == .noSession, "this test host has the dev account")
        let lifecycle = SessionLifecycle(appState: AppState())

        XCTAssertEqual(lifecycle.phase, .signedOut)
    }

    /// MATRIX-304: a failed restore is not a sign-out.
    func testAFailedRestoreDoesNotShowTheSignIn() async {
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            savedSession: { .saved },
            restore: { throw TestError() },
            startSync: { _ in }
        )
        XCTAssertEqual(lifecycle.phase, .restoring)

        await lifecycle.restoreOnLaunch()

        XCTAssertEqual(lifecycle.phase, .restoreFailed)
    }

    /// MATRIX-304: Retry, and a scene that becomes active, run the restore
    /// again. The screen does not change until the new try has a result.
    func testAFailedRestoreRunsAgainWhenASceneBecomesActive() async {
        let calls = Counter()
        let (gate, openGate) = AsyncStream<Void>.makeStream()
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            savedSession: { .saved },
            restore: {
                calls.value += 1
                if calls.value == 1 { throw TestError() }
                for await _ in gate {}
                return nil
            },
            startSync: { _ in }
        )
        // A background launch before the first unlock: the read fails.
        await lifecycle.restoreOnLaunch()

        // A scene change starts a restore at once, or not at all.
        lifecycle.scene("scene", did: .entered(.inactive))
        XCTAssertFalse(lifecycle.isRestoring)

        lifecycle.scene("scene", did: .entered(.active))
        XCTAssertTrue(lifecycle.isRestoring)
        XCTAssertEqual(lifecycle.phase, .restoreFailed)

        // The launch screen asks too: it waits for the same try.
        openGate.finish()
        await lifecycle.restoreOnLaunch()
        XCTAssertFalse(lifecycle.isRestoring)
        XCTAssertEqual(calls.value, 2)
        XCTAssertEqual(lifecycle.phase, .signedOut)

        lifecycle.scene("scene", did: .entered(.active))
        XCTAssertFalse(lifecycle.isRestoring)
        XCTAssertEqual(calls.value, 2)
    }

    /// MATRIX-304: the way out when the saved session never opens. Nothing
    /// restores behind the sign-in screen, and Back tries the session again.
    func testSignInAgainAfterAFailedRestoreShowsTheSignInWithBack() async {
        let calls = Counter()
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            savedSession: { .saved },
            restore: {
                calls.value += 1
                throw TestError()
            },
            startSync: { _ in }
        )
        await lifecycle.signInAgain()
        XCTAssertEqual(lifecycle.phase, .restoring)
        await lifecycle.restoreOnLaunch()

        await lifecycle.signInAgain()
        XCTAssertEqual(lifecycle.phase, .signedOut)
        XCTAssertTrue(lifecycle.signsInAgain)

        lifecycle.scene("scene", did: .entered(.active))
        XCTAssertFalse(lifecycle.isRestoring)
        await lifecycle.restoreOnLaunch()
        XCTAssertEqual(calls.value, 1)
        XCTAssertEqual(lifecycle.phase, .signedOut)

        await lifecycle.goBackToRestore()
        XCTAssertEqual(calls.value, 2)
        XCTAssertFalse(lifecycle.signsInAgain)
        XCTAssertEqual(lifecycle.phase, .restoreFailed)
    }

    func testBackOpensTheSavedSessionWhenItCanBeRead() async throws {
        let client = try await makeClient()
        let calls = Counter()
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            savedSession: { .saved },
            restore: {
                calls.value += 1
                if calls.value == 1 { throw TestError() }
                return client
            },
            startSync: { _ in },
            registerForPush: { _ in }
        )
        await lifecycle.restoreOnLaunch()
        await lifecycle.signInAgain()

        await lifecycle.goBackToRestore()

        XCTAssertEqual(lifecycle.phase, .signedIn)
        XCTAssertTrue(lifecycle.appState.matrixClient === client)
    }

    /// MATRIX-304: a try that succeeds behind the sign-in screen would remove
    /// the store of the new sign-in. Sign In waits for the try, and uses the
    /// session that it opens.
    func testSignInAgainWaitsForTheTryThatRuns() async throws {
        let client = try await makeClient()
        let calls = Counter()
        let (gate, openGate) = AsyncStream<Void>.makeStream()
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            savedSession: { .saved },
            restore: {
                calls.value += 1
                if calls.value == 1 { throw TestError() }
                for await _ in gate {}
                return client
            },
            startSync: { _ in },
            registerForPush: { _ in }
        )
        await lifecycle.restoreOnLaunch()
        lifecycle.scene("scene", did: .entered(.active))

        let signIn = Task { await lifecycle.signInAgain() }
        while calls.value == 1 { await Task.yield() }
        XCTAssertTrue(lifecycle.isRestoring)
        XCTAssertEqual(lifecycle.phase, .restoreFailed)

        openGate.finish()
        await signIn.value
        XCTAssertEqual(lifecycle.phase, .signedIn)
        XCTAssertFalse(lifecycle.signsInAgain)
        XCTAssertTrue(lifecycle.appState.matrixClient === client)
    }

    /// MATRIX-304: after the new sign-in, a later sign-out has no Back.
    func testASignInAfterAFailedRestoreEndsTheChoice() async throws {
        let client = try await makeClient()
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            savedSession: { .saved },
            restore: { throw TestError() },
            startSync: { _ in },
            registerForPush: { _ in }
        )
        await lifecycle.restoreOnLaunch()
        await lifecycle.signInAgain()

        await lifecycle.attach(client)
        XCTAssertEqual(lifecycle.phase, .signedIn)

        lifecycle.appState.matrixClient = nil
        XCTAssertEqual(lifecycle.phase, .signedOut)
        XCTAssertFalse(lifecycle.signsInAgain)
    }

    /// MATRIX-304: a restore never removes the store of a sign-in of this
    /// process. The sign-in here does not end: no server answers.
    func testARestoreKeepsTheStoreOfASignIn() async throws {
        let before = MatrixClient.storesOfSignIns
        _ = try? await MatrixClient.loginDetails(homeServer: "http://127.0.0.1:1")
        let signInStore = try XCTUnwrap(MatrixClient.storesOfSignIns.subtracting(before).first)
        let parent = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: parent) }
        for store in [signInStore, "restored", "orphan"] {
            try FileManager.default.createDirectory(at: parent.appending(component: store), withIntermediateDirectories: true)
        }

        MatrixClient.removeOrphanedStores(keeping: "restored", in: [parent])

        let stores = try FileManager.default.contentsOfDirectory(atPath: parent.path(percentEncoded: false))
        XCTAssertEqual(Set(stores), [signInStore, "restored"])
    }

    /// MATRIX-297: the views read the phase often; the keychain is read one
    /// time, and not before a view asks.
    func testTheSavedSessionIsCheckedOneTime() {
        let checks = Counter()
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            savedSession: {
                checks.value += 1
                return .saved
            },
            restore: { nil },
            startSync: { _ in }
        )
        XCTAssertEqual(checks.value, 0)

        _ = lifecycle.phase
        _ = lifecycle.phase

        XCTAssertEqual(checks.value, 1)
    }

    func testNoSavedSessionEndsSignedOut() async {
        let lifecycle = SessionLifecycle(appState: AppState(), restore: { nil }, startSync: { _ in })

        await lifecycle.restoreOnLaunch()

        XCTAssertEqual(lifecycle.phase, .signedOut)
        XCTAssertNil(lifecycle.appState.matrixClient)
    }

    func testRestoreRunsOncePerLaunch() async {
        let restoreCalls = Counter()
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            restore: {
                restoreCalls.value += 1
                return nil
            },
            startSync: { _ in }
        )

        await lifecycle.restoreOnLaunch()
        await lifecycle.restoreOnLaunch()

        XCTAssertEqual(restoreCalls.value, 1)
    }

    func testAuthenticationFailureWithoutAClientStaysSignedOut() async {
        let lifecycle = SessionLifecycle(appState: AppState(), restore: { nil }, startSync: { _ in })
        await lifecycle.restoreOnLaunch()

        await lifecycle.handleAuthenticationFailure()

        XCTAssertEqual(lifecycle.phase, .signedOut)
    }

    /// MATRIX-242: with no session, a scene change and Retry start and stop
    /// nothing.
    func testSceneChangesWithoutASessionStartAndStopNothing() async {
        let syncCalls = Counter()
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            restore: { nil },
            startSync: { _ in syncCalls.value += 1 },
            stopSync: { _ in syncCalls.value += 1 }
        )
        await lifecycle.restoreOnLaunch()

        let changes: [SceneSyncLifecycle.Change] = [.entered(.active), .entered(.background), .entered(.active)]
        for change in changes {
            lifecycle.scene("scene", did: change)
        }
        await lifecycle.retrySync()

        XCTAssertEqual(syncCalls.value, 0)
        XCTAssertEqual(lifecycle.phase, .signedOut)
    }

    /// MATRIX-325: a launch to the foreground. The scene is active before the
    /// restore ends, so the attach starts sync, with no wait.
    func testAForegroundLaunchStartsSyncAtTheAttach() async throws {
        let client = try await makeClient()
        var starts: [MatrixClient] = []
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            restore: { client },
            startSync: { starts.append($0) },
            registerForPush: { _ in }
        )
        lifecycle.scene("scene", did: .entered(.inactive))
        lifecycle.scene("scene", did: .entered(.active))

        await lifecycle.restoreOnLaunch()

        XCTAssertEqual(starts.count, 1)
        XCTAssertTrue(starts.first === client)
    }

    /// MATRIX-325: a background launch for a notification action has no
    /// scene. The restore starts no sync, and the first active scene starts
    /// it one time.
    func testABackgroundLaunchStartsSyncWhenASceneBecomesActive() async throws {
        let client = try await makeClient()
        var starts: [MatrixClient] = []
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            restore: { client },
            startSync: { starts.append($0) },
            registerForPush: { _ in }
        )

        await lifecycle.restoreOnLaunch()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(lifecycle.phase, .signedIn)
        XCTAssertTrue(starts.isEmpty, "no scene: no sync")

        lifecycle.scene("scene", did: .entered(.inactive))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(starts.isEmpty, "an inactive scene starts no sync")

        lifecycle.scene("scene", did: .entered(.active))
        lifecycle.scene("scene", did: .entered(.inactive))
        lifecycle.scene("scene", did: .entered(.active))
        let deadline = ContinuousClock.now + .seconds(10)
        while starts.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(starts.count, 1)
        XCTAssertTrue(starts.first === client)
    }

    /// MATRIX-325: the app's scene observer sends a real activation of the
    /// test host's scene to the app's session, so sync can start. It shows
    /// that an activation reached the lifecycle, not that it was the first
    /// one of the launch.
    func testAnActivationOfTheAppsSceneReachesTheSession() async throws {
        let session = RootViewModel.shared.session
        let deadline = ContinuousClock.now + .seconds(10)
        while !session.scenes.allowsSync, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(session.scenes.allowsSync)
    }

    /// MATRIX-304: a start does nothing while the SDK reports that sync runs,
    /// so Retry stops sync first. In the other states it only starts.
    func testRetryStopsSyncThatRuns() async throws {
        let client = try await makeClient()
        var steps: [String] = []
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            restore: { client },
            startSync: { _ in steps.append("start") },
            stopSync: { _ in steps.append("stop") },
            registerForPush: { _ in }
        )
        lifecycle.scene("scene", did: .entered(.active))
        await lifecycle.restoreOnLaunch()
        XCTAssertEqual(lifecycle.phase, .signedIn)
        XCTAssertEqual(steps, ["start"])

        client.applySyncState(.offline)
        await lifecycle.retrySync()
        XCTAssertEqual(steps, ["start", "start"])

        client.applySyncState(.running)
        await lifecycle.retrySync()
        XCTAssertEqual(steps, ["start", "start", "stop", "start"])
    }

    /// A client with no store, no session, and no request
    /// (`MatrixClient.Homeserver`).
    private func makeClient() async throws -> MatrixClient {
        let sdkClient = try await MatrixClient.builder(for: .known(url: "http://127.0.0.1:1")).build()
        return await MatrixClient(storeID: "test", storePassphrase: "", client: sdkClient)
    }

    func testRootViewModelOwnsTheLifecycleOfItsAppState() {
        let appState = AppState()
        let model = RootViewModel(appState: appState)

        XCTAssertTrue(model.session.appState === appState)
    }
}
