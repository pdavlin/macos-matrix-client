@testable import Core
import MatrixRustSDK
import XCTest

/// MATRIX-309: the Mac search field and the account settings run after a
/// sign-out, or a sign-out comes while they wait for the server. Then
/// `MatrixClient.client` is nil. When it was `ClientProtocol!`, the next use
/// stopped the app. The code is in Core, so it runs here.
///
/// The SDK client is real, with a session that no server knows and an
/// address where nothing answers (as in `SyncStartTests`). `GatedClient`
/// holds one server request until the test opens the gate.
@MainActor
final class SessionEndTests: XCTestCase {
    // MARK: The search field

    func testASignOutDuringASearchWritesNoResult() async throws {
        for query in ["@friend:example.org", "#room:example.org", "!room:example.org"] {
            let (client, gate) = try await makeClient()
            let windowState = WindowState()
            let search = Task { await client.resolveDirectSearch(query, in: windowState) }
            await gate.waitForACall()

            try await client.reset()
            gate.open()
            await search.value

            XCTAssertNil(client.client, query)
            switch windowState.searchDirectResult {
            case .lookingForUser, .lookingForRoom: break
            default: XCTFail("\(query): \(String(describing: windowState.searchDirectResult))")
            }
        }
    }

    func testASearchAfterTheSignOutDoesNothing() async throws {
        let (client, gate) = try await makeClient()
        let windowState = WindowState()
        try await client.reset()

        await client.resolveDirectSearch("@friend:example.org", in: windowState)

        XCTAssertNil(windowState.searchDirectResult)
        XCTAssertEqual(gate.calls, [])
    }

    func testASearchWhileSignedInShowsItsResult() async throws {
        let (client, gate) = try await makeClient()
        let windowState = WindowState()
        gate.open()

        await client.resolveDirectSearch(MatrixClient.directSearchQuery(" @Friend:example.org"), in: windowState)

        guard case let .resolvedUser(profile) = windowState.searchDirectResult else {
            return XCTFail(String(describing: windowState.searchDirectResult))
        }
        XCTAssertEqual(profile.userId, "@friend:example.org")
        XCTAssertEqual(gate.calls, ["getProfile"])
        try await client.reset()
    }

    // MARK: The account settings

    func testTheSettingsAfterTheSignOut() async throws {
        let (client, gate) = try await makeClient()
        XCTAssertEqual(client.ownUserId, "@dev:example.org")
        XCTAssertEqual(client.ownDeviceId, "DEVICE")
        try await client.reset()

        XCTAssertNil(client.ownUserId)
        XCTAssertNil(client.ownDeviceId)
        do {
            _ = try await client.ownDisplayName()
            XCTFail("the read of the name did not throw")
        } catch {
            XCTAssertTrue(error is MatrixClient.SessionEnded, "\(error)")
        }
        do {
            try await client.setOwnDisplayName("New name")
            XCTFail("the change of the name did not throw")
        } catch {
            XCTAssertTrue(error is MatrixClient.SessionEnded, "\(error)")
        }
        XCTAssertEqual(gate.calls, [])
    }

    func testASignOutDuringTheSettingsShowsNoName() async throws {
        let (client, gate) = try await makeClient()
        let read = Task { try await client.ownDisplayName() }
        await gate.waitForACall()

        try await client.reset()
        gate.open()

        let name = try await read.value
        XCTAssertNil(name)
    }

    func testASignOutDuringANameChangeThrows() async throws {
        let (client, gate) = try await makeClient()
        let change = Task { try await client.setOwnDisplayName("New name") }
        await gate.waitForACall()

        try await client.reset()
        gate.open()

        do {
            try await change.value
            XCTFail("the change after the sign-out did not throw")
        } catch {
            XCTAssertTrue(error is MatrixClient.SessionEnded, "\(error)")
        }
    }

    // MARK: - Helpers

    private func makeClient() async throws -> (MatrixClient, Gate) {
        // No store and no request (`MatrixClient.Homeserver`).
        let url = "http://127.0.0.1:1"
        let sdkClient = try await MatrixClient.builder(for: .known(url: url)).build()
        try await sdkClient.restoreSession(session: Session(
            accessToken: "token",
            refreshToken: nil,
            userId: "@dev:example.org",
            deviceId: "DEVICE",
            homeserverUrl: url,
            oauthData: nil,
            slidingSyncVersion: .native
        ))
        let gate = Gate()
        let gated = GatedClient(unsafeFromHandle: sdkClient.uniffiCloneHandle())
        gated.gate = gate
        let client = await MatrixClient(storeID: "SessionEndTests-\(UUID())", storePassphrase: "", client: gated)
        // Not the keychain of the test host.
        client.removeSavedSession = {}
        return (client, gate)
    }
}

/// Holds each server request of `GatedClient` until `open()`.
@MainActor
private final class Gate {
    private(set) var calls: [String] = []
    private let opened = AsyncStream<Void>.makeStream()

    func pass(_ name: String) async {
        calls.append(name)
        for await _ in opened.stream {}
    }

    func open() {
        opened.continuation.finish()
    }

    func waitForACall() async {
        while calls.isEmpty {
            await Task.yield()
        }
    }
}

private final class GatedClient: Client, @unchecked Sendable {
    private struct NoPreview: Error {}

    nonisolated(unsafe) var gate: Gate!

    @MainActor
    override func getProfile(userId: String) async throws -> UserProfile {
        await gate.pass("getProfile")
        return UserProfile(userId: userId, displayName: "Friend", avatarUrl: nil, status: nil, call: nil)
    }

    @MainActor
    override func resolveRoomAlias(roomAlias _: String) async throws -> ResolvedRoomAlias? {
        await gate.pass("resolveRoomAlias")
        return nil
    }

    @MainActor
    override func getRoomPreviewFromRoomId(roomId _: String, viaServers _: [String]) async throws -> RoomPreview {
        await gate.pass("getRoomPreviewFromRoomId")
        throw NoPreview()
    }

    @MainActor
    override func displayName() async throws -> String {
        await gate.pass("displayName")
        return "Old name"
    }

    @MainActor
    override func setDisplayName(name _: String) async throws {
        await gate.pass("setDisplayName")
    }

    /// No request.
    override func logout() async throws {}
}
