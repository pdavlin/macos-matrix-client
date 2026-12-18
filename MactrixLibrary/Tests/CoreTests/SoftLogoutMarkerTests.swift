@testable import Core
import Foundation
import MatrixRustSDK
import Testing
import Utils

/// MATRIX-324: the soft-logout marker of the saved session. The launch does
/// not restore a marked session, the Notification Service Extension does not
/// use it, and "Sign In Again" refuses the user name of another account
/// before any request.
@MainActor
struct SoftLogoutMarkerTests {
    private struct ReadError: Error {}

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

    private static let user = "@dev:example.org"

    private static func session(storeID: String = "store") -> UserSession {
        UserSession(
            session: Session(
                accessToken: "token",
                refreshToken: nil,
                userId: user,
                deviceId: "DEVICE",
                homeserverUrl: "https://matrix.example.org",
                oauthData: nil,
                slidingSyncVersion: .native
            ),
            storeID: storeID,
            storePassphrase: "passphrase"
        )
    }

    // MARK: - The launch

    @Test func aMarkedSessionIsNotRestored() throws {
        let marked = Self.session().markedSoftLoggedOut()

        #expect(try MatrixClient.savedSession(policy: .anySession) { marked } == nil)
        #expect(!MatrixClient.hasSavedSession(policy: .anySession) { marked })
    }

    @Test func aMarkedSessionShowsSignInAgainForItsAccount() throws {
        let marked = Self.session().markedSoftLoggedOut()

        let state = MatrixClient.savedSessionState(policy: .anySession) { marked }
        guard case let .softLoggedOut(account) = state else {
            Issue.record("expected the soft-logout state, got \(state)")
            return
        }
        #expect(account.userID == Self.user)
        #expect(account.deviceID == "DEVICE")
        #expect(account.storeID == "store")
        #expect(account.homeserverURL == "https://matrix.example.org")
        #expect(try MatrixClient.savedSoftLogoutAccount(policy: .anySession) { marked } == account)
    }

    @Test func anUnmarkedSessionIsRestored() throws {
        let session = Self.session()

        #expect(MatrixClient.savedSessionState(policy: .anySession) { session } == .saved)
        #expect(try MatrixClient.savedSoftLogoutAccount(policy: .anySession) { session } == nil)
        #expect(try MatrixClient.savedSession(policy: .anySession) { session }?.storeID == "store")
    }

    @Test func theLaunchStatesOfNoItemAndAFailedRead() {
        #expect(MatrixClient.savedSessionState(policy: .anySession) { nil } == .none)
        // MATRIX-304: a failed read is not a sign-out.
        #expect(MatrixClient.savedSessionState(policy: .anySession) { throw ReadError() } == .saved)
    }

    /// MATRIX-213: no read in a test host without dev credentials.
    @Test func aTestHostWithoutDevCredentialsReadsNoMarker() throws {
        var reads = 0
        let load: () throws -> UserSession? = {
            reads += 1
            return Self.session().markedSoftLoggedOut()
        }

        #expect(MatrixClient.savedSessionState(policy: .noSession, load: load) == .none)
        #expect(try MatrixClient.savedSoftLogoutAccount(policy: .noSession, load: load) == nil)
        #expect(reads == 0)
    }

    // MARK: - The keychain item

    /// An item that an older build saved has no marker, and decodes.
    @Test func anOlderItemDecodesWithNoMarker() throws {
        var json = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(Self.session())) as? [String: Any])
        #expect(json["softLogout"] == nil)
        json.removeValue(forKey: "softLogout")

        let decoded = try JSONDecoder().decode(UserSession.self, from: JSONSerialization.data(withJSONObject: json))

        #expect(!decoded.isSoftLoggedOut)
    }

    @Test func theMarkerIsSaved() throws {
        let data = try JSONEncoder().encode(Self.session().markedSoftLoggedOut())

        let decoded = try JSONDecoder().decode(UserSession.self, from: data)

        #expect(decoded.isSoftLoggedOut)
        #expect(decoded.storePassphrase == "passphrase")
        #expect(decoded.deviceID == "DEVICE")
    }

    /// A new save of the session (a sign-in again, or a refresh) clears it.
    @Test func aNewSessionHasNoMarker() {
        #expect(!Self.session().isSoftLoggedOut)
    }

    /// The sign-out of a soft logout marks the item after `endSaves()`.
    @Test func theGateMarksItsOwnItemAfterTheEndOfTheSaves() throws {
        let memory = MemoryStore(Self.session(storeID: "a"))
        let gate = SessionKeychainGate(storeID: "a", store: memory.store)
        gate.endSaves()

        #expect(try gate.markSoftLoggedOut())
        #expect(memory.saved?.isSoftLoggedOut == true)
        #expect(memory.saved?.storeID == "a")
    }

    /// MATRIX-309: not the session of another store.
    @Test func theGateDoesNotMarkTheItemOfAnotherStore() throws {
        let memory = MemoryStore(Self.session(storeID: "b"))
        let gate = SessionKeychainGate(storeID: "a", store: memory.store)

        #expect(try !gate.markSoftLoggedOut())
        #expect(memory.saved?.isSoftLoggedOut == false)
        #expect(try !SessionKeychainGate(storeID: "a", store: MemoryStore().store).markSoftLoggedOut())
    }

    // MARK: - The user name

    @Test func theUserNameOfTheAccountSendsItsUserID() throws {
        let account = SoftLogoutAccount(Self.session())

        #expect(try account.loginUsername(for: "@dev:example.org") == Self.user)
        #expect(try account.loginUsername(for: " dev ") == Self.user)
        #expect(try account.loginUsername(for: "Dev") == Self.user)
        #expect(try account.loginUsername(for: "@DEV:example.org") == Self.user)
    }

    @Test func theUserNameOfAnotherAccountIsRefused() {
        let account = SoftLogoutAccount(Self.session())

        for name in ["@other:example.org", "@dev:other.org", "other", "", "dev:example.org", "@dev"] {
            #expect(throws: SignInAgainError.otherAccount(userID: Self.user), "\(name)") {
                try account.loginUsername(for: name)
            }
        }
    }

    // MARK: - The messages

    @Test func theMessages() {
        #expect(
            SignInAgainError.message(for: SignInAgainError.otherAccount(userID: Self.user))
                == "This device is signed in as @dev:example.org. To use another account, choose Sign Out."
        )
        #expect(SignInAgainError.message(for: ClientError.Generic(msg: "Invalid password", details: nil)) == "Invalid password")
        // The server's answer to a wrong password.
        let forbidden = ClientError.MatrixApi(kind: .forbidden, code: "M_FORBIDDEN", msg: "Invalid username or password", details: nil)
        #expect(SignInAgainError.message(for: forbidden) == "The password is not correct. Try again.")
        let other = ClientError.MatrixApi(
            kind: .limitExceeded(retryAfterMs: nil),
            code: "M_LIMIT_EXCEEDED",
            msg: "Too many requests",
            details: nil
        )
        #expect(SignInAgainError.message(for: other) == "Too many requests")
    }

    // MARK: - The restore at launch

    /// One read gives the account: no second read can fail and show the
    /// sign-in, and no client is built.
    @Test func theRestoreGivesTheAccountOfAMarkedSessionFromOneRead() async throws {
        var reads = 0
        let result = try await MatrixClient.restoreSavedSession(policy: .anySession) {
            reads += 1
            return Self.session().markedSoftLoggedOut()
        }

        guard case let .softLoggedOut(account) = result else {
            Issue.record("expected the soft-logout result")
            return
        }
        #expect(account == SoftLogoutAccount(Self.session()))
        #expect(reads == 1)
    }

    @Test func theRestoreOfNoItemAndOfAFailedRead() async throws {
        let result = try await MatrixClient.restoreSavedSession(policy: .anySession) { nil }
        guard case SessionRestore.none = result else {
            Issue.record("expected no session")
            return
        }
        do {
            _ = try await MatrixClient.restoreSavedSession(policy: .anySession) { throw ReadError() }
            Issue.record("a failed read did not throw")
        } catch {
            #expect(error is ReadError)
        }
    }

    // MARK: - The store folders

    @Test func onlyAFolderNameIsAStoreID() {
        #expect(MatrixClient.isStoreFolderName("6F1C2B9A-0000-4000-8000-000000000000"))
        for bad in ["", ".", "..", "../x", "a/b", "/", "a\\b"] {
            #expect(!MatrixClient.isStoreFolderName(bad), "\(bad)")
        }
    }
}
