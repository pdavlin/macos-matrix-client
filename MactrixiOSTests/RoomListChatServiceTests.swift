@testable import Core
@testable import MactrixiOS
import MatrixRustSDK
import Models
import XCTest

/// MATRIX-305: the SDK calls of the chat list's actions, and the rooms that
/// each action reports as failed. The SDK client has no server; every call
/// that the actions make goes to a fake.
@MainActor
final class RoomListChatServiceTests: XCTestCase {
    private let log = FakeSDKLog()

    /// A flag that a test changes after a closure captured it: a captured
    /// `var` cannot change in Swift 6.
    private final class Flag {
        var value: Bool
        init(_ value: Bool) {
            self.value = value
        }
    }

    // MARK: Failed rooms

    func testEachActionCallsTheSDKAndReportsNoFailure() async throws {
        let client = try await makeClient([FakeSDKRoom("!a", log)])
        let calls: [(RoomListAction, [String])] = [
            (.markAsUnread, ["flag !a true"]),
            (.markAsRead, ["read !a", "flag !a false"]),
            (.mute, ["mute !a"]),
            (.unmute, ["unmute !a"]),
            (.favourite, ["favourite !a true"]),
            (.unfavourite, ["favourite !a false"]),
        ]
        for (action, expected) in calls {
            log.calls = []
            let failed = await perform(action, ["!a"], on: client)
            XCTAssertEqual(failed, [], "\(action)")
            XCTAssertEqual(log.calls, expected, "\(action)")
        }
    }

    /// One member of a merged chat fails: the other one still changes.
    func testAFailedMemberIsReportedAndTheOthersChange() async throws {
        let client = try await makeClient([FakeSDKRoom("!a", log), FakeSDKRoom("!b", log)])
        for action in [RoomListAction.markAsRead, .markAsUnread, .mute, .unmute, .favourite, .unfavourite] {
            log.calls = []
            log.failing = ["read !a", "flag !a", "mute !a", "unmute !a", "favourite !a"]
            let failed = await perform(action, ["!a", "!b"], on: client)
            XCTAssertEqual(failed, ["!a"], "\(action)")
            XCTAssertEqual(log.calls.count, 1, "\(action) \(log.calls)")
        }
    }

    /// A member that the account left, and Unmute of a Low Priority member,
    /// are skipped: there is nothing to try again.
    func testASkippedRoomIsNotAFailure() async throws {
        let client = try await makeClient([FakeSDKRoom("!a", log), FakeSDKRoom("!low", log, isLowPriority: true)])

        let failed = await perform(.unmute, ["!a", "!low", "!left"], on: client)

        XCTAssertEqual(failed, [])
        XCTAssertEqual(log.calls, ["unmute !a"])
    }

    /// A server that does not answer costs one timeout, and not one for each
    /// member.
    func testTheMembersOfAMergedChatChangeAtTheSameTime() async throws {
        let client = try await makeClient(["!a", "!b", "!c"].map { FakeSDKRoom($0, log) })
        for action in [RoomListAction.markAsRead, .markAsUnread, .favourite, .unfavourite] {
            log.mostAtOneTime = 0
            let failed = await perform(action, ["!a", "!b", "!c"], on: client)
            XCTAssertEqual(failed, [], "\(action)")
            XCTAssertEqual(log.mostAtOneTime, 3, "\(action)")
        }
    }

    /// A sign-out sets the SDK client to nil while a swipe can still run.
    func testAnActionAfterTheSignOutFails() async throws {
        let client = try await makeClient([FakeSDKRoom("!a", log)])
        client.client = nil
        for action in [RoomListAction.markAsRead, .markAsUnread, .mute, .unmute, .favourite, .unfavourite] {
            let failed = await perform(action, ["!a"], on: client)
            XCTAssertEqual(failed, ["!a"], "\(action)")
        }
        await client.clearUnreadFlag(roomIds: ["!a"])
        XCTAssertEqual(log.calls, [])
    }

    // MARK: The open chat

    /// The flag only, with no receipt, and only where it is set.
    func testAnOpenedChatLosesItsUnreadFlag() async throws {
        let client = try await makeClient([FakeSDKRoom("!a", log, isMarkedUnread: true), FakeSDKRoom("!b", log)])

        await client.clearUnreadFlag(roomIds: ["!b", "!left", "!a"])

        XCTAssertEqual(log.calls, ["flag !a false"])
    }

    /// A second window on the iPad can mark the open chat.
    func testAFlagSetOnThisDeviceAfterTheOpenStays() async throws {
        let client = try await makeClient([FakeSDKRoom("!a", log)])
        let openedAt = ContinuousClock.now
        _ = await perform(.markAsUnread, ["!a"], on: client)

        await client.clearUnreadFlag(roomIds: ["!a"], openedAt: openedAt)
        XCTAssertEqual(log.calls, ["flag !a true"])

        // The next open of the chat clears it.
        await client.clearUnreadFlag(roomIds: ["!a"])
        XCTAssertEqual(log.calls, ["flag !a true", "flag !a false"])
    }

    // MARK: Favorite in Low Priority

    /// The chat leaves Low Priority first, which gives back the mode from
    /// before its mute. A member that is not in Low Priority keeps its mute.
    func testFavouriteTakesTheChatOutOfLowPriority() async throws {
        let client = try await makeClient([FakeSDKRoom("!a", log), FakeSDKRoom("!low", log, isLowPriority: true)])
        try muteForLowPriority("!low")
        log.modes["!a"] = .mute

        let failed = await perform(.favourite, ["!a", "!low"], on: client)

        XCTAssertEqual(failed, [])
        XCTAssertEqual(log.calls.filter { $0.contains("!a") }, ["favourite !a true"])
        XCTAssertEqual(log.calls.filter { $0.contains("!low") }, ["lowPriority !low false", "all !low", "favourite !low true"])
        XCTAssertFalse(hasEntry("!low"))
    }

    /// The tag goes and the mode does not change: no favourite, and the next
    /// try completes the mode.
    func testFavouriteFailsWhenTheMuteStays() async throws {
        let room = FakeSDKRoom("!low", log, isLowPriority: true)
        let client = try await makeClient([room])
        try muteForLowPriority("!low")
        log.failing = ["all !low"]

        var failed = await perform(.favourite, ["!low"], on: client)

        XCTAssertEqual(failed, ["!low"])
        XCTAssertFalse(room.isFavourite)
        XCTAssertFalse(room.isLowPriority)
        XCTAssertTrue(hasEntry("!low"))

        log.failing = []
        failed = await perform(.favourite, ["!low"], on: client)

        XCTAssertEqual(failed, [])
        XCTAssertTrue(room.isFavourite)
        XCTAssertEqual(log.modes["!low"], .allMessages)
        XCTAssertFalse(hasEntry("!low"))
    }

    /// The tag does not go: the favourite tag must not take it away, because
    /// the mute would stay.
    func testFavouriteFailsWhenTheChatStaysInLowPriority() async throws {
        let room = FakeSDKRoom("!low", log, isLowPriority: true)
        let client = try await makeClient([room, FakeSDKRoom("!a", log)])
        try muteForLowPriority("!low")
        log.failing = ["lowPriority !low"]

        let failed = await perform(.favourite, ["!low", "!a"], on: client)

        XCTAssertEqual(failed, ["!low"])
        XCTAssertFalse(room.isFavourite)
        XCTAssertTrue(room.isLowPriority)
        XCTAssertEqual(log.calls, ["favourite !a true"])
    }

    /// While sync does not run, the store can have an old mode and record.
    func testFavouriteInLowPriorityNeedsSync() async throws {
        let room = FakeSDKRoom("!low", log, isLowPriority: true)
        let client = try await makeClient([room, FakeSDKRoom("!a", log)], syncRuns: { false })
        try muteForLowPriority("!low")

        let failed = await perform(.favourite, ["!low", "!a"], on: client)

        XCTAssertEqual(failed, ["!low"])
        XCTAssertEqual(log.calls, ["favourite !a true"])
        XCTAssertTrue(hasEntry("!low"))
    }

    /// Sync ran before, and the app returns from the background. The store
    /// still has the old entry, and the mute can be the user's own by now.
    func testFavouriteAfterTheBackgroundDoesNotUseTheOldRecord() async throws {
        let runs = Flag(true)
        let rooms = [FakeSDKRoom("!one", log, isLowPriority: true), FakeSDKRoom("!two", log, isLowPriority: true)]
        let client = try await makeClient(rooms, syncRuns: { runs.value })
        try muteForLowPriority("!one")
        try muteForLowPriority("!two")
        let first = await perform(.favourite, ["!one"], on: client)
        XCTAssertEqual(first, [])
        let calls = log.calls

        runs.value = false
        let second = await perform(.favourite, ["!two"], on: client)

        XCTAssertEqual(second, ["!two"])
        XCTAssertEqual(log.calls, calls)
        XCTAssertEqual(log.modes["!two"], .mute)
    }

    /// The gate of the app follows the room list as it is now.
    func testTheStoreIsCurrentOnlyWhileTheRoomListRuns() async throws {
        let client = try await makeClient([])
        client.applyRoomListState(.running)
        let running = await client.waitForCurrentStore(timeout: .zero)
        XCTAssertTrue(running)

        client.applyRoomListState(.terminated)
        let stopped = await client.waitForCurrentStore(timeout: .zero)
        XCTAssertFalse(stopped)
        let first = await client.waitForFirstSync(timeout: .zero)
        XCTAssertTrue(first)
    }

    /// The Mac added an entry between two writes of this device. Each device
    /// writes its own event, and no device writes the old one.
    func testTheWritesKeepTheEntryOfAnotherDevice() async throws {
        let client = try await makeClient(["!one", "!two"].map { FakeSDKRoom($0, log, isLowPriority: true) })
        try muteForLowPriority("!one")
        try muteForLowPriority("!two")
        let old = log.accountData[LowPriorityMuteRecord.eventType]
        _ = await perform(.favourite, ["!one"], on: client)
        log.accountData[LowPriorityMuteEvent.eventType(of: .mac)] =
            #"{"rooms":{"!mac":{"changed_at":5000,"previous_mode":"all"}},"version":1}"#

        let failed = await perform(.favourite, ["!two"], on: client)

        XCTAssertEqual(failed, [])
        XCTAssertTrue(hasEntry("!mac"))
        XCTAssertFalse(hasEntry("!one"))
        XCTAssertFalse(hasEntry("!two"))
        let own = LowPriorityMuteEvent.eventType(of: .current)
        XCTAssertEqual(log.accountDataWrites, [own, own])
        XCTAssertEqual(log.accountData[LowPriorityMuteRecord.eventType], old)
    }

    /// MATRIX-306: the chat left Low Priority and its entry is still there.
    /// The user mutes it. The mute is the user's own, so a later Favorite
    /// does not end it.
    func testAMuteByHandIsTheUsersOwn() async throws {
        let client = try await makeClient([FakeSDKRoom("!a", log)])
        try muteForLowPriority("!a")

        var failed = await perform(.mute, ["!a"], on: client)

        XCTAssertEqual(failed, [])
        XCTAssertFalse(hasEntry("!a"))
        failed = await perform(.favourite, ["!a"], on: client)
        XCTAssertEqual(failed, [])
        XCTAssertEqual(log.calls, ["mute !a", "favourite !a true"])
        XCTAssertEqual(log.modes["!a"], .mute)
    }

    // MARK: The pages of the pinned grid

    func testTheListLoadsPagesUntilItHoldsEveryFavourite() {
        let chats = states(UnreadChatState(roomId: "!a"), UnreadChatState(roomId: "!fav", isFavourite: true))

        XCTAssertTrue(paging(chats, loaded: ["!a"]).isFavouriteMissing)
        XCTAssertFalse(paging(chats, loaded: ["!a", "!fav"]).isFavouriteMissing)
        XCTAssertFalse(paging(chats, loaded: ["!a"]).isComplete)
        XCTAssertTrue(paging(chats, loaded: ["!a", "!fav"]).isComplete)
        // The tracker did not read the rooms yet.
        XCTAssertFalse(paging([:], loaded: ["!a"]).isComplete)
        // The first rows show before the pages load.
        XCTAssertFalse(paging(chats, loaded: []).isFavouriteMissing)
    }

    /// A page that adds no room changes nothing, so it asks for no other.
    func testAPageWithNoNewRoomEndsThePaging() {
        let chats = states(UnreadChatState(roomId: "!fav", isFavourite: true))

        XCTAssertEqual(paging(chats, loaded: ["!a"]), paging(chats, loaded: ["!b"]))
        XCTAssertNotEqual(paging(chats, loaded: ["!a"]), paging(chats, loaded: ["!a", "!b"]))
        XCTAssertNotEqual(paging(chats, loaded: ["!a"]), paging(chats, loaded: ["!a"], hasRun: false))
    }

    /// The SDK's list never holds these, so they must not load every page.
    func testAFavouriteThatTheListCannotShowLoadsNoPage() {
        let low = states(UnreadChatState(roomId: "!fav", isLowPriority: true, isFavourite: true))
        XCTAssertFalse(paging(low, loaded: ["!a"]).isFavouriteMissing)

        let chats = states(UnreadChatState(roomId: "!fav", isFavourite: true))
        XCTAssertFalse(paging(chats, loaded: ["!a"], narrowing: ["!a"]).isFavouriteMissing)
        XCTAssertTrue(paging(chats, loaded: ["!a"], narrowing: ["!a", "!fav"]).isFavouriteMissing)
        // Archived, snoozed, or in a label that the Inbox hides.
        XCTAssertFalse(paging(chats, loaded: ["!a"], hidden: ["!fav"]).isFavouriteMissing)
        for filter in ChatListFilter.iosChoices where filter != .inbox {
            XCTAssertFalse(paging(chats, loaded: ["!a"], filter: filter).isFavouriteMissing)
        }
    }

    /// The list holds the rooms of the old filter for a short time after the
    /// user goes back to the Inbox. The new rooms cancel the task.
    func testACancelledTaskLoadsNoPage() async {
        let missing = paging(states(UnreadChatState(roomId: "!fav", isFavourite: true)), loaded: ["!a"])
        var pages = 0
        let task = Task { await missing.loadPage(after: .seconds(60)) { pages += 1 } }
        task.cancel()
        await task.value
        XCTAssertEqual(pages, 0)

        await missing.loadPage(after: .zero) { pages += 1 }
        XCTAssertEqual(pages, 1)
    }

    // MARK: - Helpers

    private func perform(_ action: RoomListAction, _ roomIDs: [String], on client: MatrixClient) async -> [String] {
        await RoomListChatService.run(RoomListActionRequest(action: action, roomIDs: roomIDs), on: client)
    }

    private func states(_ states: UnreadChatState...) -> [String: UnreadChatState] {
        Dictionary(uniqueKeysWithValues: states.map { ($0.roomId, $0) })
    }

    private func paging(
        _ chats: [String: UnreadChatState],
        loaded: [String],
        filter: ChatListFilter = .inbox,
        narrowing: [String]? = nil,
        hidden: Set<String> = [],
        hasRun: Bool = true
    ) -> RoomListFavouritePaging {
        RoomListFavouritePaging(
            filter: filter,
            chats: chats,
            loadedRoomIDs: loaded,
            narrowing: narrowing,
            hidden: hidden,
            hasRun: hasRun
        )
    }

    private func makeClient(
        _ rooms: [FakeSDKRoom],
        syncRuns: @escaping @MainActor () -> Bool = { true }
    ) async throws -> MatrixClient {
        try await FakeSDKClient.makeClient(rooms, log: log, syncRuns: syncRuns)
    }

    private func hasEntry(_ roomID: String) -> Bool {
        log.lowPriorityMuteRecord?.rooms[roomID] != nil
    }

    /// The mute that a Mac from before MATRIX-306 set on a chat in Low
    /// Priority.
    private func muteForLowPriority(_ roomID: String) throws {
        try log.muteForLowPriority(roomID)
    }
}

// MARK: - Archive and Snooze (MATRIX-306)

extension RoomListChatServiceTests {
    /// A merged chat is one write, and Undo is one more.
    func testArchiveOfAMergedChatIsOneWrite() async throws {
        let client = try await makeClient([FakeSDKRoom("!a", log), FakeSDKRoom("!b", log)])
        let sdkClient = try XCTUnwrap(client.client)
        let inbox = InboxStateModel(client: sdkClient, device: .iphone) { MergedChatDocument() }
        client.inbox = inbox
        let service = RoomListChatService.live(client)

        let note = await service.perform(RoomListActionRequest(action: .inbox(.archive), roomIDs: ["!a", "!b"]), "Maya")

        XCTAssertEqual(note?.message, "Archived Maya")
        XCTAssertEqual(log.accountDataWrites, ["io.davlin.matrixclient.inbox_state.iphone"])
        XCTAssertEqual(inbox.hiddenRoomIds, ["!a", "!b"])

        let failure = try await service.undo(XCTUnwrap(note?.undo))
        XCTAssertNil(failure)
        XCTAssertEqual(log.accountDataWrites.count, 2)
        XCTAssertEqual(inbox.hiddenRoomIds, [])
    }

    func testAnArchiveBeforeTheStatesAreReadFails() async throws {
        let client = try await makeClient([FakeSDKRoom("!a", log)])
        let request = RoomListActionRequest(action: .inbox(.archive), roomIDs: ["!a"])
        let note = await RoomListChatService.live(client).perform(request, "Maya")
        XCTAssertEqual(note?.message, "Could not archive Maya")
        XCTAssertEqual(note?.isFailure, true)
    }

    /// Favorite must first end the Low Priority mute, and a newer Mac wrote
    /// the mute record.
    func testAFavouriteThatANewerEventStopsTellsWhy() async throws {
        let client = try await makeClient([FakeSDKRoom("!low", log, isLowPriority: true)])
        let type = LowPriorityMuteEvent.eventType(of: .mac)
        log.accountData[type] = #"{"rooms":{},"version":2}"#
        let request = RoomListActionRequest(action: .favourite, roomIDs: ["!low"])
        let service = RoomListChatService.live(client)

        let message = await service.perform(request, "Maya")?.message
        let device = DeviceKind.current == .iphone ? "iPhone" : "iPad"
        XCTAssertEqual(
            message,
            "Could not add Maya to Favorites. Your Mac has a newer version of Round. Update Round on this \(device)."
        )

        // Another cause: no reason.
        log.accountData[type] = nil
        log.failing = ["favourite !low"]
        let other = await service.perform(request, "Maya")?.message
        XCTAssertEqual(other, "Could not add Maya to Favorites")
    }
}
