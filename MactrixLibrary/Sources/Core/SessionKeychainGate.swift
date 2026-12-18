import Foundation
import MatrixRustSDK
import Synchronization

/// MATRIX-309: the keychain side of the session delegate of a
/// `MatrixClient`.
///
/// The keychain has one saved session. The SDK calls the session delegate
/// after a token refresh (save) and, on iOS, for the tokens of another
/// process (load). A client that a sign-in replaced (sequence B), or a
/// restored client that a sign-in made unused (sequence C), can still
/// refresh its token. Its save must not write its session over the session
/// of the sign-in. So a save writes only when the item is empty or has this
/// client's store ID, and never after the client ended. A load gives only
/// the item of this client. A sign-out stops the saves first and the loads
/// after its logout, because on iOS the logout can need the tokens that the
/// Notification Service Extension refreshed.
///
/// Only a restored client has this gate: a sign-in client and the client of
/// the extension use `MatrixClientSessionDelegate`.
///
/// The delegate methods are nonisolated, so the state is in a `Mutex`.
final class SessionKeychainGate: Sendable {
    private struct State {
        var savesEnded = false
        var loadsEnded = false
        var store: UserSessionStore
    }

    private let storeID: String
    private let state: Mutex<State>

    init(storeID: String, store: UserSessionStore = .keychain) {
        self.storeID = storeID
        state = Mutex(State(store: store))
    }

    /// Stops all later saves: the sign-out of the client began.
    func endSaves() {
        state.withLock { $0.savesEnded = true }
    }

    /// Stops all later saves and loads: the client was dropped, or its
    /// sign-out logged out.
    func end() {
        state.withLock {
            $0.savesEnded = true
            $0.loadsEnded = true
        }
    }

    /// For a test: a store in memory, not the keychain.
    func use(_ store: UserSessionStore) {
        state.withLock { $0.store = store }
    }

    /// Saves `session` if this client did not end and the saved session is
    /// empty or is this client's.
    ///
    /// - Returns: Whether it saved.
    func save(_ session: UserSession) throws -> Bool {
        try state.withLock { state in
            guard !state.savesEnded else { return false }
            if let saved = try state.store.load(), saved.storeID != storeID {
                return false
            }
            try state.store.save(session)
            return true
        }
    }

    /// MATRIX-324: marks the saved session as ended by a soft logout, if it
    /// is this client's. The sign-out of a soft logout calls it after
    /// `endSaves()`: the marker is not a new session, so it writes also
    /// then, and only over this client's item.
    ///
    /// - Returns: Whether it marked the item.
    func markSoftLoggedOut() throws -> Bool {
        try state.withLock { state in
            guard let saved = try state.store.load(), saved.storeID == storeID else { return false }
            try state.store.save(saved.markedSoftLoggedOut())
            return true
        }
    }

    /// The saved session if it is this client's and this client did not
    /// end, else nil.
    func load() throws -> UserSession? {
        try state.withLock { state in
            guard !state.loadsEnded, let saved = try state.store.load(), saved.storeID == storeID else { return nil }
            return saved
        }
    }
}
