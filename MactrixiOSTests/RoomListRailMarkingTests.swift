@testable import Core
@testable import MactrixiOS
import MatrixRustSDK
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-321: "Mark 12 Chats as Read" of a drawer row: the SDK calls, and
/// what the app tells about the end. `ChatListUnreadGroupTests` has the rule
/// for the chats.
@MainActor
final class RoomListRailMarkingTests: XCTestCase {
    private let log = FakeSDKLog()

    /// A client with one unread room for each ID, and the Inbox's chats.
    private func makeClient(_ roomIDs: [String]) async throws -> (MatrixClient, ChatListUnreadGroup) {
        let client = try await FakeSDKClient.makeClient(roomIDs.map { FakeSDKRoom($0, log) }, log: log)
        let states = Dictionary(uniqueKeysWithValues: roomIDs.map { ($0, UnreadChatState(roomId: $0, numUnreadMessages: 1)) })
        client.dockBadge.unreadChats.chats = states
        return (client, client.railUnreadGroup(of: .inbox, filter: .inbox))
    }

    func testEachChatIsReadAndOnlyAFewAtOneTime() async throws {
        let roomIDs = (1 ... 20).map { "!\($0)" }
        let (client, group) = try await makeClient(roomIDs)
        XCTAssertEqual(group.title, "Mark 20 Chats as Read")

        let failure = await client.markAsRead(group)

        XCTAssertNil(failure)
        XCTAssertEqual(Set(log.calls.filter { $0.hasPrefix("read") }), Set(roomIDs.map { "read \($0)" }))
        XCTAssertEqual(log.mostAtOneTime, MatrixClient.mostRoomsReadAtOneTime)
        // MATRIX-336: each receipt goes through a room timeline.
        XCTAssertEqual(log.readReceiptFocuses, Array(repeating: .live(hideThreadedEvents: true), count: roomIDs.count))
    }

    /// The others still change, and the note has the number.
    func testTheNoteTellsHowManyChatsFailed() async throws {
        let (client, group) = try await makeClient(["!a", "!b", "!c", "!d", "!e", "!f"])
        log.failing = ["read !a", "read !e"]

        let failure = await client.markAsRead(group)

        XCTAssertEqual(failure?.message, "Could not mark 2 chats as read")
        XCTAssertEqual(
            Set(log.calls.filter { $0.hasPrefix("read") }),
            ["read !b", "read !c", "read !d", "read !f"]
        )
        // MATRIX-336: a failed receipt also went through a room timeline.
        XCTAssertEqual(log.readReceiptFocuses, Array(repeating: .live(hideThreadedEvents: true), count: 6))
    }

    /// The plain path, with no check of new messages: a chat whose unread
    /// number went up after the long press is marked too, because the SDK
    /// reads up to the newest message. Each chat of the number changes.
    func testAChatWithANewMessageIsReadToo() async throws {
        let (client, group) = try await makeClient(["!a", "!b"])
        client.dockBadge.unreadChats.chats["!a"]?.numUnreadMessages = 2

        let failure = await client.markAsRead(group)

        XCTAssertNil(failure)
        XCTAssertEqual(Set(log.calls.filter { $0.hasPrefix("read") }), ["read !a", "read !b"])
        XCTAssertEqual(log.readReceiptFocuses, [.live(hideThreadedEvents: true), .live(hideThreadedEvents: true)])
    }

    /// The message and the haptic of the list's other actions.
    func testTheRunnerTellsTheEnd() async {
        let runner = RoomListActionRunner(wait: {})
        let group = ChatListUnreadGroup(items: [.room(ChatListEntry(
            row: ChatListRowModel(id: "!a", title: "Maya", unread: ChatListUnread(count: 1, isUnread: true))
        ))])

        await runner.markAsRead(group) { $0.failure(ofRooms: ["!a"]) }
        XCTAssertEqual(runner.outcome?.hasFailed, true)
        XCTAssertEqual(runner.failure?.notice.message, "Could not mark 1 chat as read")

        await runner.markAsRead(group) { _ in nil }
        XCTAssertEqual(runner.outcome?.hasFailed, false)
        XCTAssertNil(runner.failure)
    }

    // MARK: The drawer

    /// VoiceOver has the action of the long press one time on each row with
    /// unread chats. It marks the chats of that row and does not choose it.
    func testVoiceOverHasTheActionOfEachRow() throws {
        AccessibilityElements.setAutomation(true)
        defer { AccessibilityElements.setAutomation(false) }
        func group(_ choice: ChatListRailFilter) -> ChatListUnreadGroup {
            let count = switch choice {
            case .inbox: 3
            case .space("!acme"): 1
            case .label("work"): 2
            default: 0
            }
            return ChatListUnreadGroup(items: (0 ..< count).map { index in
                .room(ChatListEntry(row: ChatListRowModel(
                    id: "\(choice.storageValue) \(index)", title: "", unread: ChatListUnread(count: 1, isUnread: true)
                )))
            })
        }
        var marked: [ChatListUnreadGroup] = []
        var rail = RoomListRail.sample(selection: .inbox)
        rail.marking = RoomListRailMarking(
            unread: group,
            markAsRead: {
                marked.append($0)
                return nil
            },
            runner: RoomListActionRunner(wait: {})
        )
        let list = RoomListRailList(rail: rail, imageLoader: nil) { _ in XCTFail("The action chose the row") }
        let window = try host(list)

        var rows: [NSObject] = []
        XCTAssertTrue(waitUntil {
            rows = AccessibilityElements.objects(in: window).filter { $0.accessibilityTraits.contains(.button) }
            return rows.count == 5
        }, "\(rows.map(\.accessibilityLabel))")

        XCTAssertEqual(rows.map { $0.accessibilityCustomActions?.map(\.name) ?? [] }, [
            ["Mark 3 Chats as Read"], ["Mark 1 Chat as Read"], [], ["Mark 2 Chats as Read"], [],
        ])
        let action = try XCTUnwrap(rows[3].accessibilityCustomActions?.first)
        XCTAssertTrue(action.actionHandler?(action) ?? false)
        XCTAssertTrue(waitUntil { !marked.isEmpty })
        XCTAssertEqual(marked, [group(.label("work"))])
    }

    /// The drawer list draws again at each change of the unread chats. The
    /// chats of a row are counted only when its menu or VoiceOver asks.
    func testAChangeOfTheUnreadChatsCountsNoChats() throws {
        let changes = Changes()
        let window = try host(Screen(changes: changes))
        XCTAssertTrue(waitUntil { window.rootViewController?.view.subviews.isEmpty == false })
        for number in 1 ... 5 {
            changes.number = number
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.1))
        }

        XCTAssertEqual(changes.counted, 0)
    }

    private func host(_ view: some View) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 320, height: 844)
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in window.isHidden = true }
        return window
    }

    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.05))
        }
        return condition()
    }
}

/// A drawer list that draws again when `number` changes.
@Observable
private final class Changes {
    var number = 0
    @ObservationIgnored var counted = 0
}

private struct Screen: View {
    let changes: Changes

    var body: some View {
        var rail = RoomListRail.sample(selection: .inbox)
        rail.labelBadges = ["work": .count(changes.number)]
        rail.marking = RoomListRailMarking(
            unread: { [changes] _ in
                changes.counted += 1
                return ChatListUnreadGroup()
            },
            markAsRead: { _ in nil },
            runner: RoomListActionRunner(wait: {})
        )
        return RoomListRailList(rail: rail, imageLoader: nil) { _ in }
    }
}
