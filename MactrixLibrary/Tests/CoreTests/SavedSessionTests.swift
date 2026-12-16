@testable import Core
import Foundation
import MatrixRustSDK
import Testing
import Utils

/// MATRIX-297: the check that tells the iOS launch whether to show the chat
/// list's placeholder or the sign-in screen. It uses the rule of the restore
/// (`MatrixClient.savedSession`), so a test host without dev credentials
/// does not read the keychain (MATRIX-213).
@MainActor
struct SavedSessionTests {
    private struct ReadError: Error {}

    private static let user = "@dev:example.org"

    private static let session = UserSession(
        session: Session(
            accessToken: "token",
            refreshToken: nil,
            userId: user,
            deviceId: "DEVICE",
            homeserverUrl: "https://example.org",
            oauthData: nil,
            slidingSyncVersion: .native
        ),
        storeID: "store",
        storePassphrase: "passphrase"
    )

    @Test func aSavedSessionIsFound() {
        #expect(MatrixClient.hasSavedSession(policy: .anySession) { Self.session })
    }

    @Test func anEmptyKeychainHasNoSavedSession() {
        #expect(!MatrixClient.hasSavedSession(policy: .anySession) { nil })
    }

    /// MATRIX-304: a locked keychain does not say that there is no session.
    /// The restore throws, so its caller keeps the session and tries again.
    @Test func aFailedReadIsNotASignOut() {
        #expect(MatrixClient.hasSavedSession(policy: .anySession) { throw ReadError() })
        #expect(throws: ReadError.self) {
            try MatrixClient.savedSession(policy: .anySession) { throw ReadError() }
        }
    }

    /// MATRIX-304: no later read can decode the item, so the user signs in.
    @Test func anItemThatDoesNotDecodeIsNoSavedSession() throws {
        let load = { try JSONDecoder().decode(UserSession.self, from: Data("{}".utf8)) }

        #expect(throws: DecodingError.self) { try load() }
        #expect(!MatrixClient.hasSavedSession(policy: .anySession, load: load))
        #expect(try MatrixClient.savedSession(policy: .anySession, load: load) == nil)
    }

    @Test func aTestHostWithoutDevCredentialsDoesNotReadTheKeychain() {
        var reads = 0
        let hasSession = MatrixClient.hasSavedSession(policy: .noSession) {
            reads += 1
            return Self.session
        }
        #expect(!hasSession)
        #expect(reads == 0)
    }

    @Test func aTestHostWithDevCredentialsFindsOnlyTheDevAccount() {
        #expect(MatrixClient.hasSavedSession(policy: .onlyUser(Self.user)) { Self.session })
        #expect(!MatrixClient.hasSavedSession(policy: .onlyUser("@other:example.org")) { Self.session })
    }
}
