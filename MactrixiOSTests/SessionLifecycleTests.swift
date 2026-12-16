import Core
@testable import MactrixiOS
import Utils
import XCTest

/// MATRIX-83: launch restore and the signed-out route.
///
/// A signed-in `MatrixClient` needs a homeserver, so these tests cover the
/// paths that end signed out. The dev-account smoke covers the signed-in path.
@MainActor
final class SessionLifecycleTests: XCTestCase {
    private struct TestError: Error {}

    @MainActor
    private final class Counter {
        var value = 0
    }

    func testPhaseIsRestoringBeforeTheRestoreRuns() {
        let lifecycle = SessionLifecycle(appState: AppState(), hasSavedSession: { true }, restore: { nil }, startSync: { _ in })

        XCTAssertEqual(lifecycle.phase, .restoring)
    }

    /// MATRIX-297: with no saved session, the sign-in screen shows from the
    /// first frame, before the restore runs.
    func testNoSavedSessionIsSignedOutBeforeTheRestoreRuns() {
        let lifecycle = SessionLifecycle(appState: AppState(), hasSavedSession: { false }, restore: { nil }, startSync: { _ in })

        XCTAssertEqual(lifecycle.phase, .signedOut)
    }

    /// MATRIX-297: the default check goes through `SessionRestorePolicy`.
    /// This test host has no dev account, so it has no saved session.
    func testATestHostIsSignedOutBeforeTheRestoreRuns() throws {
        try XCTSkipUnless(SessionRestorePolicy.current == .noSession, "this test host has the dev account")
        let lifecycle = SessionLifecycle(appState: AppState())

        XCTAssertEqual(lifecycle.phase, .signedOut)
    }

    func testASavedSessionThatDoesNotRestoreEndsSignedOut() async {
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            hasSavedSession: { true },
            restore: { throw TestError() },
            startSync: { _ in }
        )
        XCTAssertEqual(lifecycle.phase, .restoring)

        await lifecycle.restoreOnLaunch()

        XCTAssertEqual(lifecycle.phase, .signedOut)
    }

    /// MATRIX-297: the views read the phase often; the keychain is read one
    /// time, and not before a view asks.
    func testTheSavedSessionIsCheckedOneTime() {
        let checks = Counter()
        let lifecycle = SessionLifecycle(
            appState: AppState(),
            hasSavedSession: {
                checks.value += 1
                return true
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

    func testFailedRestoreEndsSignedOut() async {
        let lifecycle = SessionLifecycle(appState: AppState(), restore: { throw TestError() }, startSync: { _ in })

        await lifecycle.restoreOnLaunch()

        XCTAssertEqual(lifecycle.phase, .signedOut)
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

    func testRootViewModelOwnsTheLifecycleOfItsAppState() {
        let appState = AppState()
        let model = RootViewModel(appState: appState)

        XCTAssertTrue(model.session.appState === appState)
    }
}
