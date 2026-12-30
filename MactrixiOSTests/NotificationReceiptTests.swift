@testable import Core
@testable import MactrixiOS
import MatrixRustSDK
import Models
import XCTest

/// MATRIX-255, MATRIX-326: the receipts of Mark as Read on a notification,
/// through the live layer and the fake SDK objects. Round sends main and
/// threaded receipts only, never unthreaded ones.
@MainActor
final class NotificationReceiptTests: XCTestCase {
    private let rooms = ["!a:example.org", "!b:example.org"]

    /// MATRIX-326: the chat's receipt goes through a room timeline that
    /// hides the events of threads, so the SDK sends a main-thread receipt.
    /// Round does not call `Room.markAsRead`, whose receipt is unthreaded.
    func testMarkAsReadSendsTheReceiptThroughARoomTimeline() async throws {
        let log = FakeSDKLog()
        let room = FakeSDKRoom(rooms[0], log, isMarkedUnread: true)
        let client = try await FakeSDKClient.makeClient([room], log: log)

        let failed = await client.markAsRead(roomIds: [rooms[0]])

        XCTAssertEqual(failed, [])
        XCTAssertEqual(log.calls, ["read \(rooms[0])", "flag \(rooms[0]) false"])
        XCTAssertEqual(log.timelineFocuses, [.live(hideThreadedEvents: true)])
        XCTAssertEqual(log.readReceiptFocuses, [.live(hideThreadedEvents: true)])
    }

    /// The store does not have the pushed event, and the push does not say
    /// its thread: the receipt of the chat is on an older event, so the
    /// pushed event gets its own main receipt, and the marked-unread flag
    /// goes.
    func testAnEventThatIsNotInTheStoreGetsAMainReceipt() async throws {
        let log = FakeSDKLog()
        let room = FakeSDKRoom(rooms[0], log, isMarkedUnread: true)
        room.storedEvents = ["$old": nil]
        let client = try await FakeSDKClient.makeClient([room], log: log)

        await client.markAsRead(roomIds: [rooms[0]])
        await client.markNotifiedEventAsRead("$pushed", inRoom: rooms[0], threadRoot: nil)

        XCTAssertEqual(log.calls, ["read \(rooms[0])", "flag \(rooms[0]) false", "receipt \(rooms[0]) main $pushed"])
    }

    /// MATRIX-336: the lookup of a push with no thread root builds a
    /// timeline that shows the events of threads. The SDK would send an
    /// unthreaded receipt through it, so no receipt goes through it: the
    /// only `.read` is the chat's, through the room timeline.
    func testTheLookupTimelineSendsNoReceipt() async throws {
        for stored: [String: String?] in [[:], ["$pushed": nil], ["$pushed": "$root"]] {
            let log = FakeSDKLog()
            let room = FakeSDKRoom(rooms[0], log)
            room.storedEvents = stored
            let client = try await FakeSDKClient.makeClient([room], log: log)

            await client.markAsRead(roomIds: [rooms[0]])
            await client.markNotifiedEventAsRead("$pushed", inRoom: rooms[0], threadRoot: nil)

            XCTAssertEqual(log.timelineFocuses, [.live(hideThreadedEvents: true), .live(hideThreadedEvents: false)], "\(stored)")
            XCTAssertEqual(log.readReceiptFocuses, [.live(hideThreadedEvents: true)], "\(stored)")
            XCTAssertFalse(log.calls.contains { $0.contains("unthreaded") }, "\(stored): \(log.calls)")
        }
    }

    /// The store has the event and it is in the main timeline: the chat's
    /// receipt is on it or on a newer one, and it does not move back.
    func testAMainEventInTheStoreGetsNoSecondReceipt() async throws {
        let log = FakeSDKLog()
        let room = FakeSDKRoom(rooms[0], log)
        room.storedEvents = ["$pushed": nil, "$newer": nil]
        let client = try await FakeSDKClient.makeClient([room], log: log)

        await client.markAsRead(roomIds: [rooms[0]])
        await client.markNotifiedEventAsRead("$pushed", inRoom: rooms[0], threadRoot: nil)

        XCTAssertEqual(log.calls, ["read \(rooms[0])"])
    }

    /// MATRIX-326: the push says the thread. The chat's main receipt does
    /// not read a thread reply, so the reply gets a threaded receipt, also
    /// when the store has it.
    func testAThreadEventGetsAThreadedReceipt() async throws {
        for stored in [false, true] {
            let log = FakeSDKLog()
            let room = FakeSDKRoom(rooms[0], log)
            room.storedEvents = stored ? ["$reply": "$root"] : [:]
            let client = try await FakeSDKClient.makeClient([room], log: log)

            await client.markAsRead(roomIds: [rooms[0]])
            await client.markNotifiedEventAsRead("$reply", inRoom: rooms[0], threadRoot: "$root")

            XCTAssertEqual(
                log.calls,
                ["read \(rooms[0])", "receipt \(rooms[0]) \(ReceiptThread.thread(threadRootEventId: "$root")) $reply"],
                "stored: \(stored)"
            )
            XCTAssertEqual(log.timelineFocuses, [.live(hideThreadedEvents: true)], "a known root needs no lookup")
        }
    }

    /// MATRIX-326: a push that the extension did not resolve has no thread
    /// root. The stored event has it.
    func testTheStoredEventGivesTheThreadRoot() async throws {
        let log = FakeSDKLog()
        let room = FakeSDKRoom(rooms[0], log)
        room.storedEvents = ["$reply": "$root"]
        let client = try await FakeSDKClient.makeClient([room], log: log)

        await client.markNotifiedEventAsRead("$reply", inRoom: rooms[0], threadRoot: nil)

        XCTAssertEqual(log.calls, ["receipt \(rooms[0]) \(ReceiptThread.thread(threadRootEventId: "$root")) $reply"])
    }

    /// The whole live path of a merged chat: each member room is read, and
    /// the pushed event gets its receipt in its own room.
    func testAMergedChatReadsEachRoomAndThePushedEventInItsRoom() async throws {
        let log = FakeSDKLog()
        let first = FakeSDKRoom(rooms[0], log)
        let second = FakeSDKRoom(rooms[1], log)
        let client = try await FakeSDKClient.makeClient([first, second], log: log)
        let merges = MergedChatDocument(merges: [MergedChat(id: "merge", name: "Merged", rooms: rooms)])

        await NotificationActionRouter.perform(
            .markAsRead,
            on: NotificationTarget(roomId: rooms[1], eventId: "$pushed"),
            merges: merges,
            now: .now,
            performer: LiveNotificationActions(client: client),
            platform: .iOS
        )

        XCTAssertEqual(log.calls, ["read \(rooms[0])", "read \(rooms[1])", "receipt \(rooms[1]) main $pushed"])
    }

    /// MATRIX-326: on the Mac, Mark as Read on a message in a thread also
    /// sends the threaded receipt on it. A main-timeline message gets no
    /// second receipt.
    func testTheMacReadsANotifiedThreadEvent() async throws {
        let log = FakeSDKLog()
        let room = FakeSDKRoom(rooms[0], log)
        room.storedEvents = ["$reply": "$root", "$main": nil]
        let client = try await FakeSDKClient.makeClient([room], log: log)
        let actions = LiveNotificationActions(client: client)

        for target in [
            NotificationTarget(roomId: rooms[0], eventId: "$reply", threadRoot: "$root"),
            NotificationTarget(roomId: rooms[0], eventId: "$main"),
        ] {
            await NotificationActionRouter.perform(
                .markAsRead, on: target, merges: MergedChatDocument(), now: .now, performer: actions, platform: .macOS
            )
        }

        XCTAssertEqual(log.calls, [
            "read \(rooms[0])",
            "receipt \(rooms[0]) \(ReceiptThread.thread(threadRootEventId: "$root")) $reply",
            "read \(rooms[0])",
        ])
    }
}
