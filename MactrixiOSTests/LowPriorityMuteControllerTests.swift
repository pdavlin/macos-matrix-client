@testable import Core
@testable import MactrixiOS
import MatrixRustSDK
import Models
import XCTest

/// MATRIX-306: the Mac's reconcile of the Low Priority mute, with the records
/// of the other devices. The controller has no code of one platform, so this
/// bundle, which has the fakes of the SDK, tests it as a Mac.
@MainActor
final class LowPriorityMuteControllerTests: XCTestCase {
    private let log = FakeSDKLog()
    private let tracker = UnreadChatsTracker()
    private let macEvent = LowPriorityMuteEvent.eventType(of: .mac)

    /// A flag that a test changes after a closure captured it: a captured
    /// `var` cannot change in Swift 6.
    private final class Flag {
        var value: Bool
        init(_ value: Bool) {
            self.value = value
        }
    }

    /// The old event has the entries, and no new event exists: no room
    /// changes and the Mac writes nothing.
    func testTheFirstLaunchWritesNothing() async throws {
        let rooms = [FakeSDKRoom("!low", log, isLowPriority: true), FakeSDKRoom("!byHand", log, isLowPriority: true)]
        try log.muteForLowPriority("!low")
        log.modes["!byHand"] = .mute
        let mac = try await makeMac(rooms)

        mac.startReconciling(tracker)
        mac.reconcileAll()
        await finish(mac)

        XCTAssertEqual(log.calls, [])
        XCTAssertEqual(log.accountDataWrites, [])
        let hasEntry = try await mac.hasEntry(roomId: "!low")
        XCTAssertTrue(hasEntry)
    }

    /// A chat goes in and out of Low Priority: one write each, and its own
    /// changes cause no more.
    func testEachChangeIsOneWrite() async throws {
        let room = FakeSDKRoom("!a", log, isLowPriority: true)
        log.modes["!a"] = .allMessages
        let mac = try await makeMac([room])

        await reconcile(mac, [room])
        XCTAssertEqual(log.calls, ["mute !a"])
        XCTAssertEqual(log.accountDataWrites, [macEvent])

        room.isLowPriority = false
        for _ in 0 ..< 3 {
            await reconcile(mac, [room])
        }
        XCTAssertEqual(log.calls, ["mute !a", "all !a"])
        XCTAssertEqual(log.accountDataWrites, [macEvent, macEvent])
        XCTAssertNil(log.accountData[LowPriorityMuteRecord.eventType])
    }

    /// The phone removed the entry, and then the user muted the chat by hand.
    func testTheMacKeepsAMuteThatTheUserSetOnThePhone() async throws {
        let room = FakeSDKRoom("!a", log)
        try log.muteForLowPriority("!a")
        log.accountData[LowPriorityMuteEvent.eventType(of: .iphone)] = #"{"rooms":{"!a":{"changed_at":5000}},"version":1}"#
        let mac = try await makeMac([room])

        await reconcile(mac, [room])

        XCTAssertEqual(log.calls, [])
        XCTAssertEqual(log.modes["!a"], .mute)
    }

    /// At the launch the store is old: it has the entry that the phone
    /// removed. The reconcile waits for the first sync.
    func testTheReconcileDoesNotUseAnOldStore() async throws {
        let room = FakeSDKRoom("!a", log)
        try log.muteForLowPriority("!a")
        let iphoneEvent = LowPriorityMuteEvent.eventType(of: .iphone)
        let mac = try await makeMac([room]) { [log] in
            log.accountData[iphoneEvent] = #"{"rooms":{"!a":{"changed_at":5000}},"version":1}"#
            return true
        }

        await reconcile(mac, [room])

        XCTAssertEqual(log.calls, [])
    }

    /// With no sync nothing changes, also after the first check of the
    /// launch. The next sync does the check.
    func testTheReconcileWaitsForTheNextSync() async throws {
        let room = FakeSDKRoom("!a", log)
        try log.muteForLowPriority("!a")
        let runs = Flag(false)
        let mac = try await makeMac([room]) { runs.value }
        mac.startReconciling(tracker)
        mac.reconcileAll()
        await finish(mac)

        XCTAssertEqual(log.calls, [])
        XCTAssertEqual(log.accountDataWrites, [])

        runs.value = true
        mac.reconcileAll()
        await finish(mac)
        XCTAssertEqual(log.calls, ["all !a"])
        XCTAssertEqual(log.accountDataWrites, [macEvent])
    }

    /// An unreadable event is not an empty one: the Mac does not write, and
    /// the user can still mute.
    func testAnUnreadableEventStopsTheReconcileAndNotTheMuteByHand() async throws {
        let room = FakeSDKRoom("!a", log, isLowPriority: true)
        log.accountData[LowPriorityMuteEvent.eventType(of: .ipad)] = "not json"
        let mac = try await makeMac([room])

        await reconcile(mac, [room])

        XCTAssertEqual(log.calls, [])
        XCTAssertEqual(log.accountDataWrites, [])
        let canMute = await mac.forgetEntry(roomId: "!a").value
        XCTAssertTrue(canMute)
    }

    // MARK: Two devices that end one mute

    /// The other device removed the mute first, so the server refuses the
    /// second removal. Sync then brings the mode: no failure.
    func testAMuteThatTheOtherDeviceEndedIsNoFailure() async throws {
        let room = FakeSDKRoom("!a", log, isLowPriority: true)
        try log.muteForLowPriority("!a")
        log.failing = ["all !a"]
        var waits = 0
        let mac = try await makeMac([room], waitForSync: { [log] in
            waits += 1
            if waits == 2 { log.modes["!a"] = .allMessages }
        })

        let failed = await mac.setLowPriority(false, roomIds: ["!a"]).value

        XCTAssertEqual(failed, [])
        XCTAssertEqual(waits, 2)
        XCTAssertEqual(log.lowPriorityMuteRecord?.rooms.isEmpty, true)
    }

    func testAMuteThatStaysIsAFailure() async throws {
        let room = FakeSDKRoom("!a", log, isLowPriority: true)
        try log.muteForLowPriority("!a")
        log.failing = ["all !a"]
        let mac = try await makeMac([room])

        let failed = await mac.setLowPriority(false, roomIds: ["!a"]).value

        XCTAssertEqual(failed, ["!a"])
        XCTAssertEqual(log.lowPriorityMuteRecord?.rooms.keys.first, "!a")
    }

    // MARK: - Helpers

    private func makeMac(
        _ rooms: [FakeSDKRoom],
        waitForCurrentStore: @escaping @MainActor () async -> Bool = { true },
        waitForSync: @escaping @MainActor () async -> Void = {}
    ) async throws -> LowPriorityMuteController {
        tracker.chats = states(rooms)
        let client = try await FakeSDKClient.makeClient(rooms, log: log)
        return try LowPriorityMuteController(
            client: XCTUnwrap(client.client),
            device: .mac,
            waitForCurrentStore: waitForCurrentStore,
            waitForSync: waitForSync
        )
    }

    /// The tracker reports the rooms, and the jobs of the reconcile end.
    private func reconcile(_ mac: LowPriorityMuteController, _ rooms: [FakeSDKRoom]) async {
        tracker.chats = states(rooms)
        mac.startReconciling(tracker)
        await finish(mac)
    }

    /// Runs after every earlier job.
    private func finish(_ mac: LowPriorityMuteController) async {
        _ = await mac.setLowPriority(false, roomIds: []).value
    }

    private func states(_ rooms: [FakeSDKRoom]) -> [String: UnreadChatState] {
        Dictionary(uniqueKeysWithValues: rooms.map { room in
            let isMuted = log.modes[room.roomID] == .mute
            return (room.roomID, UnreadChatState(roomId: room.roomID, isMuted: isMuted, isLowPriority: room.isLowPriority))
        })
    }
}
