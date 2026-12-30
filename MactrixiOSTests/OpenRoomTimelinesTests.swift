@testable import Core
@testable import MactrixiOS
import MatrixRustSDK
import XCTest

/// MATRIX-326: Mark as Read sends its receipt through the open room
/// timeline of a room, else through a new send-only one.
@MainActor
final class OpenRoomTimelinesTests: XCTestCase {
    private let roomID = "!a:example.org"

    override func setUp() async throws {
        OpenRoomTimelines.removeAll()
    }

    override func tearDown() async throws {
        OpenRoomTimelines.removeAll()
    }

    /// The open room timeline gets the receipt: no new timeline is built.
    func testARegisteredRoomTimelineIsReused() async throws {
        let log = FakeSDKLog()
        let room = FakeSDKRoom(roomID, log)
        let client = try await FakeSDKClient.makeClient([room], log: log)
        let open = FakeSDKTimeline(roomID: "open", log: log, focus: .live(hideThreadedEvents: true))
        OpenRoomTimelines.register(open, roomId: roomID, isThread: false)

        await client.markAsRead(roomIds: [roomID])

        XCTAssertEqual(log.calls, ["read open"])
        XCTAssertEqual(log.timelineFocuses, [])
        XCTAssertEqual(log.readReceiptFocuses, [.live(hideThreadedEvents: true)])
    }

    /// A thread timeline sends threaded receipts: it is never the entry, and
    /// it does not replace the room timeline.
    func testAThreadTimelineIsNeverReturned() async throws {
        let log = FakeSDKLog()
        let room = FakeSDKRoom(roomID, log)
        let client = try await FakeSDKClient.makeClient([room], log: log)
        let thread = FakeSDKTimeline(roomID: "thread", log: log, focus: .thread(rootEventId: "$root"))
        OpenRoomTimelines.register(thread, roomId: roomID, isThread: true)
        XCTAssertNil(OpenRoomTimelines.mainTimeline(ofRoom: roomID))

        await client.markAsRead(roomIds: [roomID])

        XCTAssertEqual(log.calls, ["read \(roomID)"])
        XCTAssertEqual(log.timelineFocuses, [.live(hideThreadedEvents: true)])
        XCTAssertEqual(log.readReceiptFocuses, [.live(hideThreadedEvents: true)], "not the thread timeline")

        let open = FakeSDKTimeline(roomID: "open", log: log, focus: .live(hideThreadedEvents: true))
        OpenRoomTimelines.register(open, roomId: roomID, isThread: false)
        OpenRoomTimelines.register(thread, roomId: roomID, isThread: true)
        XCTAssertTrue(OpenRoomTimelines.mainTimeline(ofRoom: roomID) === open)
    }

    /// The view closed and its timeline went: a new send-only timeline
    /// gets the receipt.
    func testAReleasedEntryFallsBackToANewTimeline() async throws {
        let log = FakeSDKLog()
        let room = FakeSDKRoom(roomID, log)
        let client = try await FakeSDKClient.makeClient([room], log: log)
        weak var released: FakeSDKTimeline?
        do {
            let open = FakeSDKTimeline(roomID: "open", log: log, focus: .live(hideThreadedEvents: true))
            released = open
            OpenRoomTimelines.register(open, roomId: roomID, isThread: false)
        }
        XCTAssertNil(released)
        XCTAssertNil(OpenRoomTimelines.mainTimeline(ofRoom: roomID))

        await client.markAsRead(roomIds: [roomID])

        XCTAssertEqual(log.calls, ["read \(roomID)"])
        XCTAssertEqual(log.timelineFocuses, [.live(hideThreadedEvents: true)])
    }

    /// A sign-out empties the table, so a timeline of the old client is not
    /// used again.
    func testTheSignOutForgetsTheOpenTimelines() async throws {
        let client = try await HookedClient.makeClient(WaitLog())
        let open = FakeSDKTimeline(roomID: "open", log: FakeSDKLog(), focus: .live(hideThreadedEvents: true))
        OpenRoomTimelines.register(open, roomId: roomID, isThread: false)
        XCTAssertTrue(OpenRoomTimelines.mainTimeline(ofRoom: roomID) === open)

        try await client.reset()

        XCTAssertNil(OpenRoomTimelines.mainTimeline(ofRoom: roomID))
        withExtendedLifetime(open) {}
    }
}
