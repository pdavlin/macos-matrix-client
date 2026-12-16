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

    /// The record has two writers, so iOS writes it only while sync runs.
    func testFavouriteInLowPriorityNeedsSync() async throws {
        let room = FakeSDKRoom("!low", log, isLowPriority: true)
        let client = try await makeClient([room, FakeSDKRoom("!a", log)], canWrite: { false })
        try muteForLowPriority("!low")

        let failed = await perform(.favourite, ["!low", "!a"], on: client)

        XCTAssertEqual(failed, ["!low"])
        XCTAssertEqual(log.calls, ["favourite !a true"])
        XCTAssertTrue(hasEntry("!low"))
    }

    /// Another device added an entry after the first write came back: the
    /// second write keeps it.
    func testASecondWriteKeepsTheEntryOfAnotherDevice() async throws {
        let client = try await makeClient(["!one", "!two"].map { FakeSDKRoom($0, log, isLowPriority: true) })
        try muteForLowPriority("!one")
        try muteForLowPriority("!two")
        _ = await perform(.favourite, ["!one"], on: client)
        _ = try await client.lowPriorityMute?.hasEntry(roomId: "!one")
        try muteForLowPriority("!mac")

        let failed = await perform(.favourite, ["!two"], on: client)

        XCTAssertEqual(failed, [])
        XCTAssertTrue(hasEntry("!mac"))
        XCTAssertFalse(hasEntry("!two"))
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
        await RoomListChatService.live(client).perform(RoomListActionRequest(action: action, roomIDs: roomIDs))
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
        canWrite: @escaping @MainActor () -> Bool = { true }
    ) async throws -> MatrixClient {
        try await FakeSDKClient.makeClient(rooms, log: log, canWrite: canWrite)
    }

    private var record: LowPriorityMuteRecord {
        LowPriorityMuteRecord.read(log.accountData[LowPriorityMuteRecord.eventType])
    }

    private func hasEntry(_ roomID: String) -> Bool {
        record.rooms[roomID] != nil
    }

    /// The mute that the Mac sets on a chat in Low Priority.
    private func muteForLowPriority(_ roomID: String) throws {
        var record = record
        record.rooms[roomID] = LowPriorityMuteRecord.Entry(previousMode: .all)
        log.accountData[LowPriorityMuteRecord.eventType] = try record.jsonString()
        log.modes[roomID] = .mute
    }
}
