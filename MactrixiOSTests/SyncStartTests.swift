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
        XCTAssertEqual(waits.names.last, "start")
        // MATRIX-316: the server sends more than the last event.
        XCTAssertEqual(waits.roomListLimit, RoomListEvents.limit)
        XCTAssertGreaterThan(waits.names.count, 8, "\(waits.names)")

        try await client.reset()
        XCTAssertEqual(Array(waits.names.suffix(3)), ["start", "stop", "logout"])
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
                savedSession: { .saved },
                restore: { client },
                registerForPush: { _ in }
            )
            lifecycle.scene("scene", did: .entered(.active))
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
        let room = HookedRoom(noHandle: .init())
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

    /// MATRIX-309: a restored session has the own identity in the store, so
    /// the verification controller loads in the start, before sync runs. A
    /// request of the first sync then finds the delegate.
    func testAReadyVerificationControllerLoadsBeforeSyncRuns() async throws {
        let waits = WaitLog()
        let client = try await makeClient(waits)
        let hooked = try XCTUnwrap(client.client as? HookedClient)

        try await client.startSync()

        XCTAssertEqual(hooked.controllerLoads, 1)
        XCTAssertEqual(hooked.controller.delegates, 1)
        let load = try XCTUnwrap(waits.names.firstIndex(of: "verificationController"))
        let start = try XCTUnwrap(waits.names.lastIndex(of: "start"))
        XCTAssertLessThan(load, start, "\(waits.names)")
        try await client.reset()
    }

    /// MATRIX-309: just after a sign-in, the SDK does not have the own
    /// identity yet, and the verification controller fails with "Failed
    /// retrieving user identity". That made the start fail. Now the start
    /// tries one time and goes on. The controller loads after the SDK's
    /// encryption setup, with a new try after a failure.
    func testTheStartDoesNotWaitForAVerificationControllerThatFails() async throws {
        let client = try await makeClient(WaitLog())
        client.verificationControllerPauses = [.milliseconds(1)]
        let hooked = try XCTUnwrap(client.client as? HookedClient)
        hooked.controllerFailures = 2

        try await client.startSync()

        XCTAssertTrue(client.syncServiceStarted)
        XCTAssertFalse(client.syncStartFailed)
        XCTAssertEqual(hooked.controllerLoads, 1, "the next try waits for the encryption setup")
        XCTAssertEqual(hooked.controller.delegates, 0)
        hooked.encryptionSetup.continuation.finish()
        while hooked.controller.delegates == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(hooked.controllerLoads, 3)
        XCTAssertEqual(hooked.controller.delegates, 1)
        try await client.reset()
    }

    /// MATRIX-309: no load of the controller after a sign-out.
    func testASignOutStopsTheLoadOfTheVerificationController() async throws {
        let client = try await makeClient(WaitLog())
        let hooked = try XCTUnwrap(client.client as? HookedClient)
        hooked.controllerFailures = 1
        try await client.startSync()

        try await client.reset()
        hooked.encryptionSetup.continuation.finish()
        for _ in 0 ..< 100 {
            await Task.yield()
        }

        XCTAssertEqual(hooked.controllerLoads, 1)
        XCTAssertEqual(hooked.controller.delegates, 0)
    }

    /// MATRIX-309: two starts at one time share one start. Before, the
    /// second built a second sync service, and a sign-out stopped only the
    /// last one (sequence A of the review: a Retry and a sign-in sheet).
    func testTwoStartsAtOneTimeShareOne() async throws {
        let waits = WaitLog()
        let client = try await makeClient(waits)
        @MainActor final class Second {
            var start: Task<Void, Error>?
        }
        let second = Second()
        waits.end(at: 0) {
            second.start = Task { try await client.startSync() }
            for _ in 0 ..< 20 {
                await Task.yield()
            }
        }

        try await client.startSync()
        try await XCTUnwrap(second.start).value

        XCTAssertEqual(waits.names.filter { $0 == "finish" }.count, 1, "\(waits.names)")
        XCTAssertEqual(waits.names.filter { $0 == "start" }.count, 1, "\(waits.names)")
        XCTAssertTrue(client.syncServiceStarted)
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
        try await HookedClient.makeClient(waits)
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
        XCTAssertNil(client.lowPriorityMute, message, line: line)
        XCTAssertTrue(client.listenerTasks.isEmpty, message, line: line)
        XCTAssertFalse(client.syncServiceStarted, message, line: line)
        XCTAssertFalse(client.syncStartFailed, message, line: line)
        // No service starts after the sign-out, and one that started stops.
        XCTAssertNotEqual(waits.names.last, "start", message, line: line)
    }
}
