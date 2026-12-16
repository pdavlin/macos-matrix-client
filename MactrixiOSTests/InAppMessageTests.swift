@testable import MactrixiOS
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-298: what the screens report to their scene (`InAppMessageScene`),
/// in the order that the system calls them, and where the banner draws. The
/// rule itself is in `ForegroundPushRuleTests` (Models).
@MainActor
final class InAppMessageTests: InAppMessageTestCase {
    // MARK: The screens

    func testTheScreensOnIPhoneReportThemselves() throws {
        try checkTheScreens(usesStack: true)
    }

    func testTheScreensOnIPadReportThemselves() throws {
        try checkTheScreens(usesStack: false)
    }

    private func checkTheScreens(usesStack: Bool) throws {
        let (state, scene) = (ShellState(), InAppMessageScene())
        try host(usesStack: usesStack, state: state, scene: scene)
        XCTAssertEqual(scene.screen, .chatList)

        state.openRequest = RoomOpenRequest(roomID: "!dm1")
        wait(for: .chat(.room("!dm1")), in: scene)

        state.thread = .chip(rootEventId: "$root")
        wait(for: .thread(roomId: "!dm1", rootEventId: "$root"), in: scene)
        state.thread = nil
        wait(for: .chat(.room("!dm1")), in: scene)

        state.showsSettings = true
        wait(for: .settings, in: scene)
        state.showsSettings = false
        wait(for: .chat(.room("!dm1")), in: scene)

        // A tap on a banner over the chat opens the other chat.
        state.openRequest = RoomOpenRequest(roomID: "!dm2")
        wait(for: .chat(.room("!dm2")), in: scene)
    }

    /// A tap on a banner over a thread opens another chat.
    func testAnotherChatOpensFromAThreadOnIPhone() throws {
        let (state, scene) = (ShellState(), InAppMessageScene())
        try host(usesStack: true, state: state, scene: scene)
        state.openRequest = RoomOpenRequest(roomID: "!dm1")
        wait(for: .chat(.room("!dm1")), in: scene)
        state.thread = .chip(rootEventId: "$root")
        wait(for: .thread(roomId: "!dm1", rootEventId: "$root"), in: scene)

        state.openRequest = RoomOpenRequest(roomID: "!dm2")
        wait(for: .chat(.room("!dm2")), in: scene)
    }

    /// The media viewer keeps the chat's rule, and a tap on the banner over
    /// it closes it and opens the other chat.
    func testAnotherChatOpensFromTheMediaViewer() throws {
        let (state, scene) = (ShellState(), InAppMessageScene())
        try host(usesStack: true, state: state, scene: scene)
        state.openRequest = RoomOpenRequest(roomID: "!dm1")
        wait(for: .chat(.room("!dm1")), in: scene)

        state.viewerItem = MediaViewerItem(url: URL(filePath: "/none.png"), kind: .image, title: "none", fileHandle: nil)
        XCTAssertTrue(waitUntil { self.window?.rootViewController?.presentedViewController != nil }, "the viewer did not open")
        XCTAssertEqual(scene.screen, .chat(.room("!dm1")))
        XCTAssertTrue(waitUntil { scene.places == [.mediaViewer] && scene.isInFront }, "the viewer is not on top")
        scene.show(Self.message())
        XCTAssertNotNil(scene.message(at: .mediaViewer))

        state.viewerItem = nil
        state.openRequest = RoomOpenRequest(roomID: "!dm2")
        wait(for: .chat(.room("!dm2")), in: scene)
        XCTAssertTrue(waitUntil { self.window?.rootViewController?.presentedViewController == nil }, "the viewer did not close")
    }

    /// A narrow iPad window shows the split view as a stack. Back to the
    /// list clears the selection.
    func testBackToTheListInANarrowIPadWindow() throws {
        let (state, scene) = (ShellState(), InAppMessageScene())
        try host(usesStack: false, isNarrow: true, state: state, scene: scene)
        state.openRequest = RoomOpenRequest(roomID: "!dm1")
        wait(for: .chat(.room("!dm1")), in: scene)

        let stack = try XCTUnwrap(Self.pushedStack(in: window?.rootViewController))
        stack.popViewController(animated: false)
        wait(for: .chatList, in: scene)
    }

    /// A back swipe from a thread that the user cancels, then a message in
    /// the main chat, which the thread covers. The test makes the
    /// appearance calls of that swipe itself.
    func testACancelledBackSwipeFromAThreadKeepsTheThread() throws {
        let (state, scene) = (ShellState(), InAppMessageScene())
        try host(usesStack: true, state: state, scene: scene)
        state.openRequest = RoomOpenRequest(roomID: "!dm1")
        wait(for: .chat(.room("!dm1")), in: scene)
        state.thread = .chip(rootEventId: "$root")
        wait(for: .thread(roomId: "!dm1", rootEventId: "$root"), in: scene)

        let screens = try XCTUnwrap(Self.pushedStack(in: window?.rootViewController)).viewControllers
        let (chat, thread) = (screens[screens.count - 2], screens[screens.count - 1])
        thread.beginAppearanceTransition(false, animated: true)
        chat.beginAppearanceTransition(true, animated: true)
        spin(0.3)
        thread.beginAppearanceTransition(true, animated: true)
        chat.beginAppearanceTransition(false, animated: true)
        spin(0.3)
        thread.endAppearanceTransition()
        chat.endAppearanceTransition()

        wait(for: .thread(roomId: "!dm1", rootEventId: "$root"), in: scene)
        let message = Self.message(roomID: "!dm1")
        XCTAssertFalse(scene.shows(message.target, document: MergedChatDocument()))
        scene.show(message)
        XCTAssertNotNil(scene.message)
    }

    // MARK: The chat list

    func testTheListShowsTheBannerForAChatItDoesNotHave() throws {
        let (state, scene) = (ShellState(), InAppMessageScene())
        try host(usesStack: true, state: state, scene: scene)
        XCTAssertTrue(waitUntil { scene.isInFront })
        let document = MergedChatDocument()
        let target = NotificationTarget(roomId: "!dm1")
        XCTAssertTrue(scene.shows(target, document: document))

        // Another filter.
        state.rooms = SampleRoomListItem.all.filter { $0.id != "!dm1" }
        XCTAssertTrue(waitUntil { !scene.shows(target, document: document) })
        scene.show(Self.message(roomID: "!dm1"))
        XCTAssertNotNil(scene.message(at: .screen(.chatList)))
    }

    /// An open search field is a presented controller, but the list shows.
    func testTheListShowsTheBannerOverSearchResults() throws {
        let (state, scene) = (ShellState(), InAppMessageScene())
        try host(usesStack: true, state: state, scene: scene)
        let target = NotificationTarget(roomId: "!dm1")
        XCTAssertTrue(waitUntil { scene.shows(target, document: MergedChatDocument()) })

        let search = try XCTUnwrap(Self.searchController(in: window?.rootViewController))
        search.isActive = true
        search.searchBar.searchTextField.insertText("dm")
        XCTAssertTrue(waitUntil { state.query == "dm" }, "the search did not start")
        XCTAssertTrue(waitUntil { !scene.shows(target, document: MergedChatDocument()) })
        XCTAssertTrue(waitUntil { scene.isInFront }, "the search field covers the list")
        scene.show(Self.message(roomID: "!dm1"))
        XCTAssertNotNil(scene.message(at: .screen(.chatList)))
    }

    func testTheDrawerShowsTheBanner() throws {
        let (state, scene) = (ShellState(), InAppMessageScene())
        state.showsDrawer = true
        try host(usesStack: true, state: state, scene: scene)
        XCTAssertTrue(waitUntil { scene.isInFront })
        XCTAssertFalse(scene.shows(NotificationTarget(roomId: "!dm1"), document: MergedChatDocument()))
        scene.show(Self.message(roomID: "!dm1"))
        XCTAssertNotNil(scene.message(at: .drawer))
        // A tap opens the chat and closes the drawer.
        state.openRequest = RoomOpenRequest(roomID: "!dm1")
        wait(for: .chat(.room("!dm1")), in: scene)
        XCTAssertNil(scene.message)
        XCTAssertFalse(scene.isWaiting)
    }

    /// The iPad sidebar is the list. Hidden, with no chat open, the banner
    /// is over the empty side.
    func testTheHiddenSidebarOnIPadShowsTheBanner() throws {
        let (state, scene) = (ShellState(), InAppMessageScene())
        try host(usesStack: false, state: state, scene: scene)
        let split = try XCTUnwrap(Self.splitView(in: window?.rootViewController))
        split.preferredDisplayMode = .oneBesideSecondary
        let target = NotificationTarget(roomId: "!dm1")
        XCTAssertTrue(waitUntil { scene.shows(target, document: MergedChatDocument()) }, "the sidebar does not count")

        split.preferredDisplayMode = .secondaryOnly
        XCTAssertTrue(waitUntil { !scene.shows(target, document: MergedChatDocument()) }, "the hidden sidebar counts")
        scene.show(Self.message(roomID: "!dm1"))
        XCTAssertNotNil(scene.message(at: .emptyDetail))
        _ = state
    }

    /// The tap is not decided while the room list loads again, the user
    /// stays in the chat and writes, and the list then runs. The chat stays
    /// open, for a known room and an unknown one.
    func testAnUndecidedTapLeavesTheOpenChatAlone() throws {
        let (state, scene) = try hostAChat()
        for route in [NotificationOpenRoute.open(.room("!dm2"), focus: nil), .roomList] {
            scene.open(Self.message(roomID: "!dm2"))
            XCTAssertEqual(decideTheTap(.wait, in: scene, state: state), .wait)
            spin(0.3)
            XCTAssertNil(decideTheTap(route, in: scene, state: state))
            wait(for: .chat(.room("!dm1")), in: scene)
            XCTAssertNil(scene.opened.pending)
        }
    }

    /// The tap waits on the list for its room, and the user opens search.
    func testSearchOpenedAfterTheTapEndsItsWait() throws {
        let (state, scene) = try hostAChat()
        scene.open(Self.message(roomID: "!new"))
        XCTAssertEqual(decideTheTap(.roomList, in: scene, state: state), .roomList)
        wait(for: .chatList, in: scene)
        XCTAssertNotNil(scene.opened.roomWaitID)

        let search = try XCTUnwrap(Self.searchController(in: window?.rootViewController))
        // As a tap on the field: SwiftUI does not report `isActive`.
        search.searchBar.searchTextField.becomeFirstResponder()
        XCTAssertTrue(waitUntil {
            self.decideTheTap(.roomList, in: scene, state: state)
            return scene.opened.pending == nil
        }, "the tap still waits")
    }

    /// What `SignedInRoomNavigation` does when something that the tap waits
    /// for changes.
    @discardableResult
    private func decideTheTap(
        _ route: NotificationOpenRoute,
        in scene: InAppMessageScene,
        state: ShellState
    ) -> NotificationOpenRoute? {
        let taken = scene.takeTap { _ in route }
        switch taken {
        case let .open(chat, _): state.openRequest = RoomOpenRequest(roomID: chat.itemId)
        case .roomList: state.openRequest = RoomOpenRequest(roomID: nil)
        case .wait, nil: break
        }
        return taken
    }

    /// A tap on the banner of a room that the account does not know yet.
    func testARequestWithNoRoomShowsTheList() throws {
        let (state, scene) = try hostAChat()
        state.openRequest = RoomOpenRequest(roomID: nil)
        wait(for: .chatList, in: scene)
    }
}
