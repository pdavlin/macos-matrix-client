@testable import Core
@testable import MactrixiOS
import MatrixRustSDK
import Models
import XCTest

/// MATRIX-304: the session ends while sync starts. The start waits many
/// times, and `MatrixClient.reset()` sets the SDK client to nil. Before the
/// fix, the next use of the client stopped the app.
///
/// The SDK client is real, with a session that no server knows and an address
/// where nothing answers. `HookedClient` ends the session inside one wait.
/// Each test does that at every wait of the start.
@MainActor
final class SyncStartTests: XCTestCase {
    func testTheStartRunsSyncWhenTheSessionStays() async throws {
        let waits = WaitLog()
        let client = try await makeClient(waits)

        try await client.startSync()

        XCTAssertTrue(client.syncServiceStarted)
        XCTAssertNotNil(client.inbox)
        XCTAssertEqual(waits.names.first, "finish")
        // MATRIX-314: the first request has the archived rooms.
        XCTAssertEqual(Array(waits.names.suffix(2)), ["setRoomSubscriptions", "start"])
        XCTAssertGreaterThan(waits.names.count, 8, "\(waits.names)")

        try await client.reset()
        XCTAssertEqual(Array(waits.names.suffix(3)), ["start", "stop", "logout"])
    }

    /// MATRIX-314: the SDK starts sync again by itself after a network loss
    /// or a lost position. The app asks for the archived rooms again, and
    /// removes them after the answer.
    func testTheStatesOfTheSDKReachTheInboxCatchUp() async throws {
        let waits = WaitLog()
        let client = try await makeClient(waits)
        try await client.startSync()
        func waitForSets(_ count: Int) async throws {
            while waits.names.filter({ $0 == "setRoomSubscriptions" }).count < count {
                try await Task.sleep(for: .milliseconds(5))
            }
        }

        client.applySyncState(.offline)
        try await waitForSets(2)
        client.applyRoomListState(.recovering)
        client.applyRoomListState(.running)
        try await waitForSets(3)

        try await client.reset()
        XCTAssertNil(client.inboxCatchUp)
    }

    func testASignOutAtEachWaitOfTheStartEndsIt() async throws {
        for index in try await startWaits().indices {
            let waits = WaitLog()
            let client = try await makeClient(waits)
            let appState = AppState()
            appState.matrixClient = client
            waits.end(at: index) { try? await appState.reset() }

            try await client.startSync()

            assertNothingRuns(client, waits, index)
            XCTAssertNil(appState.matrixClient)
        }
    }

    /// The path of the app: the SDK reports the token, the sign-in screen
    /// shows, and the saved session is gone.
    func testARejectedTokenAtEachWaitOfTheStartShowsTheSignIn() async throws {
        for index in try await startWaits().indices {
            let waits = WaitLog()
            let client = try await makeClient(waits)
            var removals = 0
            client.removeSavedSession = { removals += 1 }
            let lifecycle = SessionLifecycle(
                appState: AppState(),
                hasSavedSession: { true },
                restore: { client },
                registerForPush: { _ in }
            )
            waits.end(at: index) {
                client.didReceiveAuthError(isSoftLogout: false)
                while !client.authenticationFailed {
                    await Task.yield()
                }
                await lifecycle.handleAuthenticationFailure()
            }

            await lifecycle.restoreOnLaunch()

            assertNothingRuns(client, waits, index)
            XCTAssertEqual(lifecycle.phase, .signedOut, waits.description(index))
            XCTAssertEqual(removals, 1, waits.description(index))
        }
    }

    /// The token is rejected, and the observer that signs out did not run yet.
    func testTheStartStopsBeforeTheSignOut() async throws {
        for index in try await startWaits().indices {
            let waits = WaitLog()
            let client = try await makeClient(waits)
            waits.end(at: index) { client.authenticationFailed = true }

            try await client.startSync()

            XCTAssertFalse(client.syncServiceStarted, waits.description(index))
            XCTAssertFalse(client.syncStartFailed, waits.description(index))
            XCTAssertNotEqual(waits.names.last, "start", waits.description(index))
            try await client.reset()
        }
    }

    /// Each Mac window signs out when the token is rejected.
    func testSignOutsAtTheSameTimeShareOne() async throws {
        let waits = WaitLog()
        let client = try await makeClient(waits)
        var removals = 0
        client.removeSavedSession = { removals += 1 }
        let appState = AppState()
        appState.matrixClient = client

        // The log-out takes time, so the other calls come while it runs.
        waits.end(at: 0) { try? await Task.sleep(for: .milliseconds(50)) }

        let signOuts = (0 ..< 3).map { _ in Task { try await appState.reset() } }
        // The last one also ends only when the saved session is gone: a new
        // sign-in can follow it.
        for signOut in signOuts.reversed() {
            try await signOut.value
            XCTAssertNil(appState.matrixClient)
            XCTAssertEqual(removals, 1)
        }

        XCTAssertEqual(waits.names.filter { $0 == "logout" }.count, 1)
    }

    /// A step for many chats that runs, or starts, after the sign-out.
    func testChatActionsAfterTheSignOutDoNothing() async throws {
        let client = try await makeClient(WaitLog())
        try await client.reset()

        await client.markAsRead(roomIds: ["!a:example.org"])
        await client.setFavourite(true, roomIds: ["!a:example.org"])
        await client.setMuted(true, roomIds: ["!a:example.org"])
        let facts = await client.matrixLinkFacts(.user(id: "@a:example.org"))
        XCTAssertNil(facts.directRoomId)
        XCTAssertNil(client.chatRow(showing: "!a:example.org"))
        try await client.startSync()
        XCTAssertNil(client.syncService)
    }

    /// A scheduled message that the server has sent leaves the registry with a
    /// server write. The start does not wait for a server that is silent.
    func testTheStartDoesNotWaitForAServerWrite() async throws {
        let waits = WaitLog()
        let client = try await makeClient(waits)
        let hooked = try XCTUnwrap(client.client as? HookedClient)
        var sent = ScheduledMessageDocument()
        sent.add(ScheduledMessage(delayId: "delay", roomId: "!a:example.org", sendAt: .now.addingTimeInterval(-86400)))
        hooked.accountData = try [ScheduledMessageDocument.eventType: sent.jsonString()]
        let (silence, endSilence) = AsyncStream<Void>.makeStream()
        hooked.silence = silence

        try await client.startSync()

        XCTAssertTrue(client.syncServiceStarted)
        // The cleanup comes later, and it waits for the server.
        while !waits.names.contains("setAccountData") {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(client.scheduledMessages?.document, sent)
        endSilence.finish()
        while client.scheduledMessages?.document == sent {
            try await Task.sleep(for: .milliseconds(5))
        }
        try await client.reset()
    }

    /// MATRIX-298: the in-app banner needs the merged chats, the chat's row,
    /// and the Low Priority state. With one not connected, the banner has a
    /// wrong name, no picture, or shows when it must not.
    func testTheStartConnectsTheNotifications() async throws {
        let client = try await makeClient(WaitLog())
        let hooked = try XCTUnwrap(client.client as? HookedClient)
        let rooms = ["!a:example.org", "!b:example.org"]
        let merged = MergedChatDocument(merges: [MergedChat(id: "merge", name: "Merged name", rooms: rooms)])
        hooked.accountData = try [MergedChatDocument.eventType: MergedChatStoredDocument(merged).jsonString()]
        let room = FakeRoom(noHandle: .init())
        hooked.room = room
        client.mergedChats = MergedChatsModel(client: hooked)
        await client.mergedChats?.refresh()
        let notifications = client.notifications
        XCTAssertTrue(notifications.mergedChats().merges.isEmpty)
        XCTAssertNil(notifications.chatRow(rooms[0]))

        try XCTUnwrap(SyncStart(of: client)).connectNotifications()

        XCTAssertEqual(notifications.mergedChats().merges.map(\.id), ["merge"])
        XCTAssertEqual(client.dockBadge.mergedChats().merges.map(\.id), ["merge"])
        XCTAssertEqual(notifications.chatRow(rooms[0])?.title, "Merged name")
        XCTAssertEqual(room.infoReads, 0)
        _ = await notifications.isLowPriority(rooms[0])
        XCTAssertEqual(room.infoReads, 1)
        XCTAssertNotNil(notifications.actionPerformer)
        XCTAssertNotNil(notifications.communicationSource)
        try await client.reset()
    }

    // MARK: - Helpers

    /// The waits of one start that ends well, "finish" to "start".
    private func startWaits() async throws -> [String] {
        let waits = WaitLog()
        let client = try await makeClient(waits)
        try await client.startSync()
        let names = waits.names
        try await client.reset()
        return names
    }

    private func makeClient(_ waits: WaitLog) async throws -> MatrixClient {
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
        let hooked = HookedClient(unsafeFromHandle: sdkClient.uniffiCloneHandle())
        hooked.waits = waits
        let client = await MatrixClient(storeID: "SyncStartTests-\(UUID())", storePassphrase: "", client: hooked)
        // Not the keychain of the test host.
        client.removeSavedSession = {}
        return client
    }

    private func assertNothingRuns(_ client: MatrixClient, _ waits: WaitLog, _ index: Int, line: UInt = #line) {
        let message = waits.description(index)
        XCTAssertNil(client.client, message, line: line)
        XCTAssertNil(client.syncService, message, line: line)
        XCTAssertNil(client.roomListService, message, line: line)
        XCTAssertNil(client.roomListSubscription, message, line: line)
        XCTAssertNil(client.notificationClient, message, line: line)
        XCTAssertNil(client.ignoredUsersHandle, message, line: line)
        XCTAssertNil(client.labels, message, line: line)
        XCTAssertNil(client.inbox, message, line: line)
        XCTAssertNil(client.inboxCatchUp, message, line: line)
        XCTAssertNil(client.lowPriorityMute, message, line: line)
        XCTAssertTrue(client.listenerTasks.isEmpty, message, line: line)
        XCTAssertFalse(client.syncServiceStarted, message, line: line)
        XCTAssertFalse(client.syncStartFailed, message, line: line)
        // No service starts after the sign-out, and one that started stops.
        XCTAssertNotEqual(waits.names.last, "start", message, line: line)
    }
}

/// The waits of the SDK calls, in order. It runs one action inside one wait.
@MainActor
private final class WaitLog {
    private(set) var names: [String] = []
    private var endIndex: Int?
    private var end: () async -> Void = {}

    func end(at index: Int, with action: @escaping () async -> Void) {
        endIndex = index
        end = action
    }

    func wait(_ name: String) async {
        names.append(name)
        if names.count - 1 == endIndex {
            await end()
        }
    }

    func description(_ index: Int) -> String {
        "ended at wait \(index) of \(names)"
    }
}

private final class HookedClient: Client, @unchecked Sendable {
    nonisolated(unsafe) var waits: WaitLog!
    /// The account data by event type.
    nonisolated(unsafe) var accountData: [String: String] = [:]
    /// The room of every room ID.
    nonisolated(unsafe) var room: FakeRoom?
    /// A write ends when this stream ends.
    nonisolated(unsafe) var silence: AsyncStream<Void>?

    override func syncService() -> SyncServiceBuilder {
        let builder = HookedSyncServiceBuilder(unsafeFromHandle: super.syncService().uniffiCloneHandle())
        builder.waits = waits
        return builder
    }

    override func notificationClient(processSetup: NotificationProcessSetup) async throws -> NotificationClient {
        await waits.wait("notificationClient")
        return try await super.notificationClient(processSetup: processSetup)
    }

    /// The real one needs the identity that a first sync brings.
    override func getSessionVerificationController() async throws -> SessionVerificationController {
        await waits.wait("verificationController")
        return FakeVerificationController(noHandle: .init())
    }

    override func accountData(eventType: String) async throws -> String? {
        await waits.wait("accountData")
        return accountData[eventType]
    }

    override func setAccountData(eventType _: String, content _: String) async throws {
        await waits.wait("setAccountData")
        guard let silence else { return }
        for await _ in silence {}
    }

    override func getRoom(roomId _: String) throws -> MatrixRustSDK.Room? {
        room
    }

    override func ignoredUsers() async throws -> [String] {
        []
    }

    override func logout() async throws {
        await waits.wait("logout")
    }
}

private final class FakeRoom: MatrixRustSDK.Room, @unchecked Sendable {
    private struct NoInfo: Error {}

    nonisolated(unsafe) var infoReads = 0

    override func displayName() -> String? {
        "Room name"
    }

    override func avatarUrl() -> String? {
        nil
    }

    @MainActor
    override func roomInfo() async throws -> MatrixRustSDK.RoomInfo {
        infoReads += 1
        throw NoInfo()
    }
}

private final class FakeVerificationController: SessionVerificationController, @unchecked Sendable {
    override func setDelegate(delegate _: SessionVerificationControllerDelegate?) {}
}

private final class HookedSyncServiceBuilder: SyncServiceBuilder, @unchecked Sendable {
    nonisolated(unsafe) var waits: WaitLog!

    override func withOfflineMode() -> SyncServiceBuilder {
        let builder = HookedSyncServiceBuilder(unsafeFromHandle: super.withOfflineMode().uniffiCloneHandle())
        builder.waits = waits
        return builder
    }

    override func finish() async throws -> SyncService {
        await waits.wait("finish")
        let service = try await HookedSyncService(unsafeFromHandle: super.finish().uniffiCloneHandle())
        service.waits = waits
        return service
    }
}

private final class HookedSyncService: SyncService, @unchecked Sendable {
    nonisolated(unsafe) var waits: WaitLog!

    override func roomListService() -> RoomListService {
        let service = HookedRoomListService(unsafeFromHandle: super.roomListService().uniffiCloneHandle())
        service.waits = waits
        return service
    }

    /// No request: the log is the result.
    override func start() async {
        await waits.wait("start")
    }

    override func stop() async {
        await waits.wait("stop")
    }
}

private final class HookedRoomListService: RoomListService, @unchecked Sendable {
    nonisolated(unsafe) var waits: WaitLog!

    override func allRooms() async throws -> RoomList {
        await waits.wait("allRooms")
        return try await super.allRooms()
    }

    override func setRoomSubscriptions(roomIds _: [String]) async throws {
        await waits.wait("setRoomSubscriptions")
    }
}
