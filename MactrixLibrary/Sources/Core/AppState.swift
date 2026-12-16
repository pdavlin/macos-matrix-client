import Foundation
import MatrixRustSDK
import Models
import OSLog

@MainActor @Observable
public final class AppState {
    public var matrixClient: MatrixClient?

    /// Whether the saved-session restore at launch finished, with or
    /// without a session (MATRIX-116). A room window restored on relaunch
    /// waits for this before it decides the user is signed out.
    public private(set) var hasFinishedSessionRestore = false

    /// The one restore at launch. Every window that asks shares it.
    @ObservationIgnored private var sessionRestoreTask: Task<Void, Never>?

    /// MATRIX-304: the sign-out that runs now.
    @ObservationIgnored private var resetTask: Task<Void, Never>?

    /// Called at the end of each sign-out, for what the app itself keeps on
    /// the device for the account (MATRIX-305).
    @ObservationIgnored public var didReset: (@MainActor () -> Void)?

    public init() {}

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
    public func restoreSavedSession() async {
        if let sessionRestoreTask {
            await sessionRestoreTask.value
            return
        }
        let task = Task { await performSessionRestore() }
        sessionRestoreTask = task
        await task.value
    }

    private func performSessionRestore() async {
        defer { hasFinishedSessionRestore = true }
        guard matrixClient == nil else { return }

        do {
            matrixClient = try await MatrixClient.attemptRestore()
        } catch {
            Logger.viewCycle.error("Failed to restore matrix session: \(error)")
            return
        }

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
        do {
            try await matrixClient?.reset()
        } catch {
            Logger.viewCycle.error("Failed to reset matrix client: \(error)")
        }
        matrixClient = nil
        didReset?()
        resetTask = nil
    }
}
