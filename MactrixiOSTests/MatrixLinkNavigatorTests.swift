import Core
@testable import MactrixiOS
import Models
import SwiftUI
import XCTest

/// MATRIX-257: a Matrix link in a message body opens in the iOS navigation.
/// The SDK parses the links; the account's answers are fixed here, so no
/// session is needed. These tests run on every runtime.
@MainActor
final class MatrixLinkNavigatorTests: XCTestCase {
    private static let roomId = "!dreamteam:davlin.io"

    private var outside: [URL] = []

    private func navigator(_ facts: MatrixLinkFacts) -> MatrixLinkNavigator {
        MatrixLinkNavigator(facts: { _ in facts }, openOutside: { [weak self] in self?.outside.append($0) })
    }

    private func open(_ string: String, on navigator: MatrixLinkNavigator) async throws {
        let url = try XCTUnwrap(URL(string: string))
        let link = try XCTUnwrap(MatrixLink(url: url))
        await navigator.open(link, url: url)
    }

    // MARK: - Routing

    func testJoinedRoomLinkOpensTheRoom() async throws {
        let navigator = navigator(MatrixLinkFacts(roomId: Self.roomId, isJoined: true))

        try await open("https://matrix.to/#/!dreamteam:davlin.io", on: navigator)

        XCTAssertEqual(navigator.roomRequest?.roomID, Self.roomId)
        XCTAssertNil(navigator.pendingFocus)
        XCTAssertTrue(outside.isEmpty)
    }

    func testEventLinkOpensTheRoomWithTheEvent() async throws {
        let navigator = navigator(MatrixLinkFacts(roomId: Self.roomId, isJoined: true))

        try await open("https://matrix.to/#/!dreamteam:davlin.io/$evt?via=davlin.io", on: navigator)

        XCTAssertEqual(navigator.roomRequest?.roomID, Self.roomId)
        XCTAssertEqual(navigator.takeFocus(inRoom: Self.roomId), MatrixLinkEventFocus(roomId: Self.roomId, eventId: "$evt"))
        XCTAssertNil(navigator.pendingFocus, "the room screen takes the focus once")
    }

    func testFocusWaitsForItsOwnRoom() async throws {
        let navigator = navigator(MatrixLinkFacts(roomId: Self.roomId, isJoined: true))

        try await open("matrix:roomid/dreamteam:davlin.io/e/evt", on: navigator)

        XCTAssertNil(navigator.takeFocus(inRoom: "!other:davlin.io"))
        XCTAssertNotNil(navigator.takeFocus(inRoom: Self.roomId))
    }

    func testEachLinkIsANewRequest() async throws {
        let navigator = navigator(MatrixLinkFacts(roomId: Self.roomId, isJoined: true))

        try await open("https://matrix.to/#/!dreamteam:davlin.io", on: navigator)
        let first = navigator.roomRequest
        try await open("https://matrix.to/#/!dreamteam:davlin.io", on: navigator)

        XCTAssertNotEqual(navigator.roomRequest, first)
    }

    func testUnjoinedRoomOpensOutside() async throws {
        let navigator = navigator(MatrixLinkFacts(roomId: Self.roomId, isJoined: false))

        try await open("https://matrix.to/#/!dreamteam:davlin.io", on: navigator)

        XCTAssertNil(navigator.roomRequest)
        XCTAssertEqual(outside, [URL(string: "https://matrix.to/#/!dreamteam:davlin.io")])
    }

    /// The app handles `matrix:`, so the URI goes out as matrix.to.
    func testUserWithoutADirectRoomOpensOutsideAsMatrixTo() async throws {
        let navigator = navigator(MatrixLinkFacts())

        try await open("matrix:u/seth:davlin.io", on: navigator)

        XCTAssertNil(navigator.roomRequest)
        XCTAssertEqual(outside.count, 1)
        XCTAssertEqual(outside.first?.host(), "matrix.to")
    }

    func testUnjoinedRoomIdUriOpensNothing() async throws {
        let navigator = navigator(MatrixLinkFacts(roomId: Self.roomId, isJoined: false))

        try await open("matrix:roomid/dreamteam:davlin.io", on: navigator)

        XCTAssertNil(navigator.roomRequest)
        XCTAssertTrue(outside.isEmpty)
    }

    func testUserWithADirectRoomOpensIt() async throws {
        let navigator = navigator(MatrixLinkFacts(directRoomId: "!dm:davlin.io"))

        try await open("https://matrix.to/#/@seth:davlin.io", on: navigator)

        XCTAssertEqual(navigator.roomRequest?.roomID, "!dm:davlin.io")
    }

    // MARK: - Navigation

    func testIPhonePushesANewRoom() {
        XCTAssertEqual(RoomLinkOpening.path(["!a"], opening: "!b"), ["!a", "!b"])
        XCTAssertEqual(RoomLinkOpening.path([], opening: "!b"), ["!b"])
    }

    func testIPhonePopsBackToARoomOnTheStack() {
        XCTAssertEqual(RoomLinkOpening.path(["!a", "!b", "!c"], opening: "!a"), ["!a"])
        XCTAssertEqual(RoomLinkOpening.path(["!a", "!b"], opening: "!b"), ["!a", "!b"])
    }

    func testMainTimelineEventScrollsTheRoomAndClosesAThread() {
        let steps = LinkEventFocusSteps(MatrixLinkEventFocus(roomId: Self.roomId, eventId: "$evt"))

        XCTAssertEqual(steps.roomEventId, "$evt")
        XCTAssertNil(steps.thread)
    }

    func testThreadReplyOpensTheThreadAtTheReply() {
        let steps = LinkEventFocusSteps(MatrixLinkEventFocus(roomId: Self.roomId, eventId: "$reply", threadRootId: "$root"))

        XCTAssertEqual(steps.roomEventId, "$root")
        XCTAssertEqual(steps.thread, .link(rootEventId: "$root", eventId: "$reply"))
        XCTAssertEqual(steps.thread?.focusedEventId, "$reply")
        XCTAssertEqual(steps.thread?.focusesComposer, false)
    }
}
