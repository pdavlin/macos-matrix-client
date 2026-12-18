@testable import Core
@testable import MactrixiOS
import MatrixRustSDK
import XCTest

/// MATRIX-324: the rules of "Sign In Again" (`AppState.signInOnKeptDevice`).
/// Another account and a changed or missing store are refused before any
/// request. After a wrong password the marker, the store, and the client
/// with no session stay. A client that the SDK can have changed is never
/// used again: a second sign-in on it stops the app. The fakes are in
/// `SignInAgainFakes.swift`.
@MainActor
final class SignInAgainLoginTests: XCTestCase {
    /// The user name of another account: no read, no client, no request.
    func testAnotherAccountIsRefusedBeforeARequest() async {
        let (appState, fake) = await softLoggedOut()

        for name in ["@other:example.org", "@dev:other.org", "other"] {
            do {
                _ = try await appState.signInOnKeptDevice(username: name, password: "secret")
                XCTFail("\(name) signed in")
            } catch {
                XCTAssertEqual(error as? SignInAgainError, .otherAccount(userID: KeptSession.user), name)
            }
        }

        XCTAssertEqual(fake.loadSavedCalls, 0)
        XCTAssertTrue(fake.builds.isEmpty)
        XCTAssertTrue(fake.logins.isEmpty)
        XCTAssertNotNil(appState.softLogoutAccount)
        XCTAssertEqual(fake.keychain.saved?.isSoftLoggedOut, true)
    }

    /// The server's answer to a wrong password: the marker, the store, and
    /// the client with no session stay. The next try uses the same client.
    func testAWrongPasswordKeepsTheMarkerAndTheClientForAnotherTry() async throws {
        let (appState, fake) = await softLoggedOut()

        do {
            _ = try await appState.signInOnKeptDevice(username: KeptSession.user, password: "wrong")
            XCTFail("a wrong password signed in")
        } catch {
            XCTAssertEqual(SignInAgainError.message(for: error), "The password is not correct. Try again.")
        }

        XCTAssertFalse(appState.signInAgainRuns)
        XCTAssertNil(appState.matrixClient)
        XCTAssertEqual(appState.softLogoutAccount, KeptSession.account)
        XCTAssertEqual(fake.keychain.saved?.isSoftLoggedOut, true)
        XCTAssertTrue(fake.removed.isEmpty)

        let client = try await appState.signInOnKeptDevice(username: KeptSession.user, password: "secret")

        XCTAssertEqual(fake.builds.count, 1, "one client on the store")
        XCTAssertEqual(fake.logins.map(\.password), ["wrong", "secret"])
        XCTAssertEqual(fake.logins.map(\.deviceId), ["KEPT", "KEPT"])
        XCTAssertTrue(client.client === fake.clients.first)
        XCTAssertEqual(fake.keychain.saved?.isSoftLoggedOut, false)
        await endTestSession(client, fake.keychain)
    }

    /// Any failure that is not the server's answer can come after the SDK
    /// set the authentication data, also with no `session()`. The next try
    /// builds a new client.
    func testAFailureThatIsNotTheServersAnswerUsesANewClient() async throws {
        for password in ["offline", "store fails"] {
            let (appState, fake) = await softLoggedOut()

            _ = try? await appState.signInOnKeptDevice(username: KeptSession.user, password: password)
            XCTAssertEqual(appState.softLogoutAccount, KeptSession.account, password)
            let client = try await appState.signInOnKeptDevice(username: KeptSession.user, password: "secret")

            XCTAssertEqual(fake.builds.count, 2, password)
            XCTAssertTrue(client.client === fake.clients.last, password)
            XCTAssertEqual(fake.clients.first?.logins.count, 1, password)
            await endTestSession(client, fake.keychain)
        }
    }

    /// A sign-in of another store replaced the saved session: no request.
    func testAChangedSavedSessionIsRefused() async {
        let (appState, fake) = await softLoggedOut()
        fake.keychain.replace(with: KeptSession.marked(storeID: "another-store"))

        do {
            _ = try await appState.signInOnKeptDevice(username: KeptSession.user, password: "secret")
            XCTFail("signed in on a changed session")
        } catch {
            XCTAssertEqual(error as? SignInAgainError, .sessionChanged)
        }
        XCTAssertTrue(fake.builds.isEmpty)
        XCTAssertTrue(fake.logins.isEmpty)
    }

    /// The write of the marker can fail at the soft logout. The item of the
    /// same store, user, and device is still the kept device.
    func testAnItemWithNoMarkerOfTheSameDeviceSignsIn() async throws {
        let (appState, fake) = await softLoggedOut()
        fake.keychain.replace(with: KeptSession.unmarked())

        let client = try await appState.signInOnKeptDevice(username: KeptSession.user, password: "secret")

        XCTAssertEqual(fake.logins.map(\.deviceId), ["KEPT"])
        await endTestSession(client, fake.keychain)
    }

    /// A marked item with no store: the SDK would make new keys for the
    /// saved device. No client and no request, and Sign Out is the way out.
    func testAMissingStoreIsRefused() async {
        let (appState, fake) = await softLoggedOut()
        fake.storeExists = false

        do {
            _ = try await appState.signInOnKeptDevice(username: KeptSession.user, password: "secret")
            XCTFail("signed in with no store")
        } catch {
            XCTAssertEqual(error as? SignInAgainError, .storeMissing)
        }
        XCTAssertTrue(fake.builds.isEmpty)
        XCTAssertTrue(fake.logins.isEmpty)
        XCTAssertNotNil(appState.softLogoutAccount)
    }

    // MARK: - Helpers

    /// An `AppState` that shows "Sign In Again" for `KeptSession.marked()`.
    private func softLoggedOut() async -> (AppState, KeptDeviceFake) {
        let keychain = KeptKeychain(KeptSession.marked())
        let fake = KeptDeviceFake(keychain)
        let appState = AppState(
            sessionRestore: { try await MatrixClient.restoreSavedSession(policy: .anySession) { keychain.read() } },
            keptDevice: fake.sessions
        )
        await appState.restoreSavedSession()
        XCTAssertEqual(appState.softLogoutAccount, KeptSession.account)
        return (appState, fake)
    }
}
