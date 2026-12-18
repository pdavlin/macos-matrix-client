import Foundation
import MatrixRustSDK
import OSLog

// MARK: - MATRIX-324: sign in again after a soft logout

public extension AppState {
    /// Shows "Sign In Again" for `account`, which the restore of the iPhone
    /// found. It does nothing while a session is open.
    func showSignInAgain(for account: SoftLogoutAccount) {
        guard matrixClient == nil else { return }
        softLogoutAccount = account
    }

    /// Waits a short time for the SDK client of the session that ended to be
    /// gone. A view or a model can still hold it.
    ///
    /// The weak reference proves only that the Swift `Client` wrapper is
    /// gone, not the Rust client: each SDK room, timeline, and room list
    /// handle holds a clone of the Rust client. `reset()` clears `rooms` and
    /// the room list handles of the session, but an SDK room or timeline that
    /// a view keeps can still hold the Rust client.
    ///
    /// - Returns: Whether the wrapper is gone.
    internal func endedClientIsGone() async -> Bool {
        let end = ContinuousClock.now + endedClientWait
        while endedSDKClient != nil, ContinuousClock.now < end {
            try? await Task.sleep(for: .milliseconds(20))
        }
        return endedSDKClient == nil
    }

    /// Signs in again on the device of `softLogoutAccount`, with its store
    /// and keys, and returns the new session. The caller makes it the session
    /// and starts its sync, as after a sign-in (`installSignedIn` on the Mac,
    /// `SessionLifecycle.attach` on the iPhone).
    ///
    /// - It refuses the user name of another account before any request.
    /// - It refuses a store that is not on the device: the SDK would make
    ///   new keys for the saved device. Sign Out is the way out.
    /// - The old client of the store is gone: `reset()` ended it, and a
    ///   sign-out that runs ends first. Each try uses one client with no
    ///   session on the saved store (`keptDeviceClient`). A client that
    ///   restored a session cannot sign in: the SDK stops the app.
    /// - It sends the saved device ID, so the server keeps the device, and
    ///   the SDK opens the device's keys in the store.
    /// - It saves the new session over the saved one, under the same store
    ///   ID, by the MATRIX-309 rules. The new item has no marker.
    /// - A wrong password throws, and the marker, the store, and the client
    ///   with no session stay for the next try.
    func signInOnKeptDevice(username: String, password: String) async throws -> MatrixClient {
        guard !signInAgainRuns else { throw SignInAgainError.busy }
        guard let account = softLogoutAccount, matrixClient == nil else { throw SignInAgainError.sessionChanged }
        let loginUsername = try account.loginUsername(for: username)
        signInAgainRuns = true
        defer { signInAgainRuns = false }

        await resetTask?.value
        for task in endingRestores.values {
            await task.value
        }
        // The same store, user, and device. The marker can be missing: the
        // write at the soft logout can fail, and the device is still kept.
        guard matrixClient == nil, softLogoutAccount == account,
              let saved = try keptDevice.loadSaved(),
              saved.storeID == account.storeID, saved.userID == account.userID, saved.deviceID == account.deviceID
        else { throw SignInAgainError.sessionChanged }
        // The SDK would make new keys for the saved device on an empty store.
        // A sign-in needs its store, as a restore does (`attemptRestore`).
        guard keptDevice.storeExists(saved.storeID) else { throw SignInAgainError.storeMissing }

        // No two clients on one store: the old client of the session ends
        // first.
        guard await endedClientIsGone() else { throw SignInAgainError.oldSessionOpen }

        let sdkClient: ClientProtocol
        if let kept = keptDeviceClient, kept.storeID == account.storeID {
            sdkClient = kept.client
        } else {
            sdkClient = try await keptDevice.buildClient(saved)
            keptDeviceClient = (account.storeID, sdkClient)
        }
        do {
            try await sdkClient.login(
                username: loginUsername,
                password: password,
                initialDeviceName: nil,
                deviceId: account.deviceID
            )
        } catch {
            // Only the answer of the server (a wrong password) comes before
            // the SDK sets any state of the client. Another failure can come
            // after the SDK set the authentication data, and a second sign-in
            // on that client stops the app ("Client authentication data was
            // already set"), also when it has no `session()`. The next try
            // builds a new client.
            if case ClientError.MatrixApi = error {} else {
                keptDeviceClient = nil
            }
            throw error
        }
        keptDeviceClient = nil
        Logger.viewCycle.info("signed in again on the device of a soft logout")

        let client = await MatrixClient(storeID: saved.storeID, storePassphrase: saved.storePassphrase, client: sdkClient)
        let didSave: Bool
        do {
            didSave = try keptDevice.save(client)
        } catch {
            // As a sign-in: the session works, and the next launch asks again.
            Logger.viewCycle.error("Failed to save the session of a sign-in again: \(error)")
            didSave = true
        }
        guard didSave else {
            // A sign-in of another store replaced the saved session.
            client.keychainGate.end()
            throw SignInAgainError.sessionChanged
        }
        return client
    }

    /// Sign Out on "Sign In Again": removes the kept store and the saved
    /// session, and the sign-in shows. The server rejects the token, so no
    /// logout is sent, and the old device stays in the account's list.
    func signOutKeptDevice() {
        guard !signInAgainRuns, matrixClient == nil, let account = softLogoutAccount else { return }
        // The client with no session goes before its store.
        keptDeviceClient = nil
        do {
            try keptDevice.remove(account)
        } catch {
            Logger.viewCycle.error("Failed to remove the kept session: \(error)")
        }
        softLogoutAccount = nil
        didReset?()
    }
}
