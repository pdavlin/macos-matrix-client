@testable import Core
import Testing

/// MATRIX-309: on the Mac, a saved session that does not open is not a
/// sign-out. The app shows Retry and Sign In, and Retry runs the restore
/// again.
@MainActor
struct AppStateRestoreTests {
    private struct KeychainLocked: Error {}

    private final class Restores {
        var count = 0
        var fails = true
    }

    private func appState(_ restores: Restores) -> AppState {
        AppState {
            restores.count += 1
            if restores.fails { throw KeychainLocked() }
            // No saved session any more.
            return nil
        }
    }

    @Test func aFailedRestoreIsNotASignOut() async {
        let restores = Restores()
        let appState = appState(restores)

        await appState.restoreSavedSession()

        #expect(appState.restoreFailed)
        #expect(appState.matrixClient == nil)
        #expect(appState.hasFinishedSessionRestore)
        #expect(!appState.isRestoring)
        // A second window shares the restore of the launch.
        await appState.restoreSavedSession()
        #expect(restores.count == 1)
    }

    @Test func retryRunsTheRestoreAgain() async {
        let restores = Restores()
        let appState = appState(restores)
        await appState.restoreSavedSession()

        await appState.retrySessionRestore()
        #expect(restores.count == 2)
        #expect(appState.restoreFailed)

        restores.fails = false
        await appState.retrySessionRestore()
        #expect(restores.count == 3)
        #expect(!appState.restoreFailed)
        #expect(appState.matrixClient == nil)
    }

    @Test func retryDoesNothingAfterARestoreThatWorked() async {
        let restores = Restores()
        restores.fails = false
        let appState = appState(restores)
        await appState.restoreSavedSession()

        await appState.retrySessionRestore()

        #expect(restores.count == 1)
        #expect(!appState.restoreFailed)
    }

    @Test func retriesAtTheSameTimeShareOneRestore() async {
        let restores = Restores()
        let appState = appState(restores)
        await appState.restoreSavedSession()

        async let first: Void = appState.retrySessionRestore()
        async let second: Void = appState.retrySessionRestore()
        _ = await (first, second)

        #expect(restores.count == 2)
    }

    /// Sequence A of the review: while the main window shows the sign-in, a
    /// Retry in a room window does not open a second session.
    @Test func noRetryWhileASignInRuns() async {
        let restores = Restores()
        let appState = appState(restores)
        await appState.restoreSavedSession()

        appState.signInDidOpen()
        #expect(appState.signInRuns)
        await appState.retrySessionRestore()
        #expect(restores.count == 1)

        appState.signInDidClose()
        #expect(!appState.signInRuns)
        await appState.retrySessionRestore()
        #expect(restores.count == 2)
    }

    /// Two main windows can each show the sheet.
    @Test func eachSheetCounts() {
        let appState = appState(Restores())
        appState.signInDidOpen()
        appState.signInDidOpen()
        appState.signInDidClose()
        #expect(appState.signInRuns)
        appState.signInDidClose()
        appState.signInDidClose()
        #expect(!appState.signInRuns)
    }
}
