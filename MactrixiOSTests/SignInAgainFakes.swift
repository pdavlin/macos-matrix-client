@testable import Core
@testable import MactrixiOS
import MatrixRustSDK
import XCTest

// MATRIX-324: the fakes of `SignInAgainTests` and `SignInAgainLoginTests`.
// The SDK clients are real, with no store and no server (`SyncStartTests`).
// The keychain is in memory, and the sign-in is a fake (`LoginHookedClient`).

enum KeptSession {
    static let user = "@dev:example.org"

    /// A saved session that the server ended with a soft logout.
    static func marked(storeID: String = "kept-store") -> UserSession {
        unmarked(storeID: storeID).markedSoftLoggedOut()
    }

    static func unmarked(storeID: String = "kept-store") -> UserSession {
        UserSession(
            session: Session(
                accessToken: "rejected",
                refreshToken: nil,
                userId: user,
                deviceId: "KEPT",
                homeserverUrl: "http://127.0.0.1:1",
                oauthData: nil,
                slidingSyncVersion: .native
            ),
            storeID: storeID,
            storePassphrase: "passphrase"
        )
    }

    static var account: SoftLogoutAccount {
        SoftLogoutAccount(marked())
    }
}

/// A bounded wait: a condition that does not become true fails the test.
@MainActor
func waitForCondition(_ condition: @MainActor () -> Bool) async throws {
    let end = ContinuousClock.now + .seconds(2)
    while !condition(), ContinuousClock.now < end {
        try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertTrue(condition(), "the condition did not become true")
}

/// Ends a session of a test with no keychain and no server.
@MainActor
func endTestSession(_ client: MatrixClient, _ keychain: KeptKeychain) async {
    client.removeSavedSession = {}
    client.keychainGate.use(keychain.store)
    try? await client.reset()
}

/// The one saved session, in memory and not in the keychain. It counts its
/// reads.
final class KeptKeychain: @unchecked Sendable {
    private let lock = NSLock()
    private var item: UserSession?
    private var readCount = 0

    init(_ item: UserSession?) {
        self.item = item
    }

    var saved: UserSession? {
        lock.withLock { item }
    }

    var reads: Int {
        lock.withLock { readCount }
    }

    /// A read as the keychain does it, for `load:` of the code.
    func read() -> UserSession? {
        lock.withLock {
            readCount += 1
            return item
        }
    }

    func replace(with session: UserSession?) {
        lock.withLock { item = session }
    }

    var store: UserSessionStore {
        UserSessionStore(
            save: { session in self.replace(with: session) },
            load: { self.saved }
        )
    }
}

/// The keychain, the store folders, and the SDK of a sign-in again.
@MainActor
final class KeptDeviceFake {
    let keychain: KeptKeychain
    var loadSavedCalls = 0
    var storeExists = true
    var builds: [UserSession] = []
    var clients: [LoginHookedClient] = []
    var removed: [SoftLogoutAccount] = []

    var logins: [LoginHookedClient.Login] {
        clients.flatMap(\.logins)
    }

    init(_ keychain: KeptKeychain) {
        self.keychain = keychain
    }

    var sessions: KeptDeviceSessions {
        KeptDeviceSessions(
            loadSaved: {
                self.loadSavedCalls += 1
                return self.keychain.saved
            },
            storeExists: { _ in self.storeExists },
            buildClient: { session in
                self.builds.append(session)
                let client = try await LoginHookedClient.make()
                self.clients.append(client)
                return client
            },
            save: { client in
                // The rule of `SessionKeychainGate.save`.
                let gate = SessionKeychainGate(storeID: client.storeID, store: self.keychain.store)
                return try gate.save(client.userSession())
            },
            remove: { account in
                self.removed.append(account)
                self.keychain.replace(with: nil)
            }
        )
    }
}

/// An SDK client with no store and no server. Its sign-in records its
/// arguments. By the password:
/// - "wrong": the server's answer to a wrong password, before any state.
/// - "offline": no answer, and no state.
/// - "store fails": the server accepted it, and the store did not open.
/// - else: a session with the device ID that it got, as the server gives.
final class LoginHookedClient: Client, @unchecked Sendable {
    struct Login: Equatable {
        let username: String
        let password: String
        let initialDeviceName: String?
        let deviceId: String?
    }

    nonisolated(unsafe) var logins: [Login] = []

    static func make() async throws -> LoginHookedClient {
        let sdkClient = try await MatrixClient.builder(for: .known(url: "http://127.0.0.1:1")).build()
        return LoginHookedClient(unsafeFromHandle: sdkClient.uniffiCloneHandle())
    }

    override func login(username: String, password: String, initialDeviceName: String?, deviceId: String?) async throws {
        logins.append(Login(username: username, password: password, initialDeviceName: initialDeviceName, deviceId: deviceId))
        switch password {
        case "wrong":
            throw ClientError.MatrixApi(kind: .forbidden, code: "M_FORBIDDEN", msg: "Invalid username or password", details: nil)
        case "offline":
            throw ClientError.Generic(msg: "error sending request", details: nil)
        default:
            break
        }
        try await restoreSession(session: Session(
            accessToken: "new-token",
            refreshToken: nil,
            userId: username,
            deviceId: deviceId ?? "NEW",
            homeserverUrl: "http://127.0.0.1:1",
            oauthData: nil,
            slidingSyncVersion: .native
        ))
        if password == "store fails" {
            throw ClientError.Generic(msg: "the account in the store does not match", details: nil)
        }
    }
}
