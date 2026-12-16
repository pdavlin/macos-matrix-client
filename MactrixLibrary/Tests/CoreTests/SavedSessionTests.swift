@testable import Core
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

    @Test func aFailedReadHasNoSavedSession() {
        #expect(!MatrixClient.hasSavedSession(policy: .anySession) { throw ReadError() })
        #expect(throws: ReadError.self) {
            try MatrixClient.savedSession(policy: .anySession) { throw ReadError() }
        }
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
