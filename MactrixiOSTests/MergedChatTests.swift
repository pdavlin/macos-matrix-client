@testable import MactrixiOS
import Models
import SwiftUI
import Tokens
import UIKit
import XCTest

/// MATRIX-280: the iOS glue of the merged timeline. The chat IDs the shell
/// shows as a merged chat, the per-row context, the composer's text hook,
/// and the requests that carry a member room.
///
/// A `MergedLiveTimeline` needs SDK rooms, which a test cannot build, so
/// the merge and the send target are the shared models' own tests
/// (MactrixLibrary). These tests cover what iOS adds around them.
@MainActor
final class MergedChatTests: XCTestCase {
    private typealias Item = SampleRoomListItem

    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        try await super.tearDown()
    }

    // MARK: - Chat IDs

    private var mergedChats: RoomListMergedChats {
        RoomListMergedChats(
            selection: { MergedChatSelection.selection(forItemId: $0, document: Item.sethMerge) },
            detail: { _ in AnyView(EmptyView()) }
        )
    }

    func testMergedChatIdShowsTheMergedChat() {
        XCTAssertEqual(mergedChats.mergeId("merged-seth"), "merged-seth")
        XCTAssertEqual(mergedChats.chatShowing("merged-seth"), "merged-seth")
    }

    /// A search result or a Matrix link names a member room: it shows the
    /// merged chat, as on the Mac.
    func testMemberRoomShowsItsMergedChat() {
        XCTAssertEqual(mergedChats.mergeId("!seth-wa"), "merged-seth")
        XCTAssertEqual(mergedChats.chatShowing("!seth-signal"), "merged-seth")
    }

    func testPlainRoomShowsItself() {
        XCTAssertNil(mergedChats.mergeId("!dm1"))
        XCTAssertEqual(mergedChats.chatShowing("!dm1"), "!dm1")
    }

    // MARK: - Row context

    private func context(
        routing: TimelineMemberRouting?,
        opened: @escaping @MainActor (ThreadScreenRequest) -> Void
    ) -> TimelineRowContext {
        var context = TimelineRowContext(
            timeline: nil,
            imageLoader: nil,
            ownUserId: "@me:example.org",
            showsReadReceipts: false,
            typography: TimelineTypography(base: 15),
            retryPagination: {}
        )
        context.openThread = opened
        context.memberRouting = routing
        return context
    }

    /// A plain room's row keeps the container's context: its thread
    /// request names no member room.
    func testPlainRoomRowKeepsItsContext() {
        var requests: [ThreadScreenRequest] = []
        let row = context(routing: nil) { requests.append($0) }.forRow("$event")

        XCTAssertNil(row.memberRouting)
        row.openThread(.chip(rootEventId: "$root"))
        XCTAssertEqual(requests.map(\.roomId), [nil])
    }

    /// A merged chat's row asks the routing for its own member timeline.
    func testMergedRowAsksForItsMemberTimeline() {
        var askedRows: [String] = []
        let routing = TimelineMemberRouting(
            timelineOfRow: { rowId in
                askedRows.append(rowId)
                return nil
            },
            timelineOfRoom: { _ in nil },
            timelines: []
        )

        let row = context(routing: routing) { _ in }.forRow("item|!seth-wa|$event")

        XCTAssertEqual(askedRows, ["item|!seth-wa|$event"])
        XCTAssertNil(row.timeline)
        XCTAssertNil(row.ownServiceAvatarUrl())
        XCTAssertFalse(row.isBookmarked(.eventId(eventId: "$event")))
    }

    func testThreadRequestsOfTwoMemberRoomsDiffer() {
        var wa = ThreadScreenRequest.chip(rootEventId: "$root")
        wa.roomId = "!seth-wa"
        var signal = ThreadScreenRequest.chip(rootEventId: "$root")
        signal.roomId = "!seth-signal"

        XCTAssertNotEqual(wa, signal)
        XCTAssertEqual(wa, wa)
    }

    // MARK: - Composer text

    /// A target that counts typing notices.
    private final class TypingTarget: ComposerTarget {
        var reply: ComposerReply? { nil }
        var notices = 0

        func cancelReply() {}
        func send(body _: String) async throws {}
        func noteTyping() async {
            notices += 1
        }
    }

    /// A room's composer keeps its rule: a typing notice for text only.
    func testRoomComposerNotesTypingForTextOnly() async {
        let target = TypingTarget()

        await target.textDidChange(isEmpty: true)
        XCTAssertEqual(target.notices, 0)
        await target.textDidChange(isEmpty: false)
        XCTAssertEqual(target.notices, 1)
    }

    // MARK: - Navigation

    /// The shell opens a merged chat's ID, and a member room's ID, as the
    /// merged chat screen, not as a room.
    func testMergedChatIdOpensTheMergedScreenOnIPhone() throws {
        let opened = try host(usesStack: true, openedRoomID: "merged-seth")

        XCTAssertTrue(waitUntil { !opened.merged.isEmpty }, "the merged chat did not open")
        XCTAssertEqual(opened.merged, ["merged-seth"])
        XCTAssertTrue(opened.rooms.isEmpty)
    }

    func testMemberRoomIdOpensTheMergedScreenOnIPad() throws {
        let opened = try host(usesStack: false, openedRoomID: "!seth-wa")

        XCTAssertTrue(waitUntil { !opened.merged.isEmpty }, "the member room did not open its merged chat")
        XCTAssertEqual(opened.merged, ["merged-seth"])
        XCTAssertTrue(opened.rooms.isEmpty)
    }

    func testPlainRoomIdStillOpensTheRoom() throws {
        let opened = try host(usesStack: true, openedRoomID: "!dm1")

        XCTAssertTrue(waitUntil { !opened.rooms.isEmpty }, "the room did not open")
        XCTAssertEqual(opened.rooms, ["!dm1"])
        XCTAssertTrue(opened.merged.isEmpty)
    }

    /// The chats the shell asked a detail for, in order.
    private final class Opened {
        var rooms: [String] = []
        var merged: [String] = []
    }

    private func host(usesStack: Bool, openedRoomID: String) throws -> Opened {
        let opened = Opened()
        let rooms = Item.sethMembers + Item.all
        let shell = RoomNavigationShell(
            rooms: rooms,
            chats: Item.chats(rooms),
            isLoading: false,
            imageLoader: nil,
            usesStack: usesStack,
            openedRoomID: openedRoomID,
            mergedChats: RoomListMergedChats(
                selection: { MergedChatSelection.selection(forItemId: $0, document: Item.sethMerge) },
                detail: { mergeId in
                    AnyView(Text(mergeId).onAppear { opened.merged.append(mergeId) })
                }
            )
        ) { room in
            Text(room.title)
                .onAppear { opened.rooms.append(room.id) }
        }

        let controller = UIHostingController(rootView: shell)
        if !usesStack {
            controller.traitOverrides.horizontalSizeClass = .regular
        }
        let frame = usesStack ? CGRect(x: 0, y: 0, width: 390, height: 844) : CGRect(x: 0, y: 0, width: 1024, height: 768)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = frame
        window.rootViewController = controller
        window.makeKeyAndVisible()
        self.window = window
        return opened
    }

    /// Runs the main run loop until `condition` holds, or the timeout passes.
    private func waitUntil(timeout: TimeInterval = 10, until condition: () -> Bool) -> Bool {
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.05))
        }
        return condition()
    }
}
