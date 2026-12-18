@testable import Core
import Foundation
import MatrixRustSDK
import Testing

/// MATRIX-309: the session delegate of a `MatrixClient` writes the keychain
/// only for its own saved session, and never after the client ended.
struct SessionKeychainGateTests {
    private final class MemoryStore: @unchecked Sendable {
        private let lock = NSLock()
        private var item: UserSession?

        init(_ item: UserSession? = nil) {
            self.item = item
        }

        var saved: UserSession? {
            lock.withLock { item }
        }

        var store: UserSessionStore {
            UserSessionStore(
                save: { session in self.lock.withLock { self.item = session } },
                load: { self.lock.withLock { self.item } }
            )
        }
    }

    private static func session(storeID: String, accessToken: String) -> UserSession {
        UserSession(
            session: Session(
                accessToken: accessToken,
                refreshToken: "refresh",
                userId: "@dev:example.org",
                deviceId: "DEVICE",
                homeserverUrl: "https://matrix.example.org",
                oauthData: nil,
                slidingSyncVersion: .native
            ),
            storeID: storeID,
            storePassphrase: "passphrase"
        )
    }

    /// The token refresh of the live client saves.
    @Test func theRefreshOfTheSavedSessionSaves() throws {
        let memory = MemoryStore(Self.session(storeID: "a", accessToken: "old"))
        let gate = SessionKeychainGate(storeID: "a", store: memory.store)

        #expect(try gate.save(Self.session(storeID: "a", accessToken: "new")))
        #expect(memory.saved?.accessToken == "new")
    }

    @Test func aRefreshSavesWhenNoSessionIsSaved() throws {
        let memory = MemoryStore()
        let gate = SessionKeychainGate(storeID: "a", store: memory.store)

        #expect(try gate.save(Self.session(storeID: "a", accessToken: "new")))
        #expect(memory.saved?.storeID == "a")
    }

    /// Sequence C: the keychain holds the session of the sign-in.
    @Test func aRefreshDoesNotWriteOverTheSessionOfAnotherClient() throws {
        let memory = MemoryStore(Self.session(storeID: "b", accessToken: "b"))
        let gate = SessionKeychainGate(storeID: "a", store: memory.store)

        #expect(try !gate.save(Self.session(storeID: "a", accessToken: "a")))
        #expect(memory.saved?.storeID == "b")
        #expect(try gate.load() == nil)
    }

    /// A dropped client, or a client whose sign-out began.
    @Test func anEndedClientSavesAndLoadsNothing() throws {
        let memory = MemoryStore(Self.session(storeID: "a", accessToken: "old"))
        let gate = SessionKeychainGate(storeID: "a", store: memory.store)
        #expect(try gate.load()?.accessToken == "old")

        gate.end()

        #expect(try !gate.save(Self.session(storeID: "a", accessToken: "new")))
        #expect(memory.saved?.accessToken == "old")
        #expect(try gate.load() == nil)
    }

    /// The start of a sign-out: no save, but its logout can still load.
    @Test func aSignOutThatBeganSavesNothingAndStillLoads() throws {
        let memory = MemoryStore(Self.session(storeID: "a", accessToken: "old"))
        let gate = SessionKeychainGate(storeID: "a", store: memory.store)

        gate.endSaves()

        #expect(try !gate.save(Self.session(storeID: "a", accessToken: "new")))
        #expect(memory.saved?.accessToken == "old")
        #expect(try gate.load()?.accessToken == "old")
    }
}
