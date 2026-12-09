@testable import MactrixiOS
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-277: the rail drawer on the iPhone room list, and the rail menu
/// on iPad.
///
/// The shell is hosted in a window, as `RoomNavigationTests` does. The
/// drawer panel reports its frame, and the edge swipe is found by its
/// recognizer's name. These checks run on every simulator, where the image
/// snapshots (`RoomListDrawerSnapshotTests`) run on one runtime only.
@MainActor
final class RoomListDrawerTests: XCTestCase {
    private typealias Item = SampleRoomListItem

    private final class FrameBox {
        var frame: CGRect?
    }

    private var window: UIWindow?

    // MARK: Drawer frames

    func testTheOpenDrawerSitsAtTheLeadingEdge() throws {
        let box = FrameBox()
        try host(drawer: ChatListRailDrawer(isOpen: true), box: box)

        XCTAssertTrue(waitUntil { box.frame != nil }, "the drawer panel did not lay out")
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.3))
        let panel = try XCTUnwrap(box.frame)
        let drawerWidth = CGFloat(ChatListRailDrawer.width(forScreenWidth: 390))

        XCTAssertEqual(panel.minX, RoomListDrawerOverlay.margin, accuracy: 0.5)
        XCTAssertEqual(panel.maxX, drawerWidth, accuracy: 0.5)
        XCTAssertLessThan(panel.maxX, 390, "the drawer covers the whole screen")
    }

    func testTheClosedDrawerIsOffTheScreen() throws {
        let box = FrameBox()
        try host(drawer: ChatListRailDrawer(), box: box)

        XCTAssertTrue(waitUntil { box.frame != nil }, "the drawer panel did not lay out")
        let panel = try XCTUnwrap(box.frame)

        XCTAssertLessThanOrEqual(panel.maxX, 0.5, "a part of the closed drawer shows: \(panel)")
    }

    // MARK: Edge swipe and the Back gesture

    func testTheEdgeSwipeIsOnAtTheRootOfTheStack() throws {
        try host(drawer: ChatListRailDrawer())

        XCTAssertTrue(waitUntil { self.edgePan != nil }, "the edge swipe is not in the window")
        XCTAssertEqual(edgePan?.isEnabled, true)
        XCTAssertEqual(edgePan?.edges, .left)
    }

    /// With a room open, the edge swipe is the system Back gesture.
    func testTheEdgeSwipeIsOffWithARoomOpen() throws {
        try host(drawer: ChatListRailDrawer(), openedRoomID: "!dm1")

        XCTAssertTrue(waitUntil { self.edgePan != nil }, "the edge swipe is not in the window")
        XCTAssertEqual(edgePan?.isEnabled, false)
    }

    func testTheEdgeSwipeIsOffWhileTheDrawerIsOpen() throws {
        try host(drawer: ChatListRailDrawer(isOpen: true))

        XCTAssertTrue(waitUntil { self.edgePan != nil }, "the edge swipe is not in the window")
        XCTAssertEqual(edgePan?.isEnabled, false)
    }

    /// No rail: no drawer, and the edge swipe is off.
    func testAShellWithNoRailHasNoEdgeSwipe() throws {
        let box = FrameBox()
        try host(drawer: ChatListRailDrawer(), hasRail: false, box: box)

        XCTAssertTrue(waitUntil { self.edgePan != nil }, "the edge swipe is not in the window")
        XCTAssertEqual(edgePan?.isEnabled, false)
        XCTAssertNil(box.frame, "a shell with no rail drew a drawer")
    }

    // MARK: Choices

    func testTheChoicesFollowTheMacRailOrderWithItsBadges() {
        let choices = RoomListRail.sample(selection: .inbox).choices

        XCTAssertEqual(
            choices.map(\.filter),
            [.inbox, .space("!devobsessed"), .space("!family"), .label("work"), .label("friends")]
        )
        XCTAssertEqual(choices.map(\.badge), [.none, .count(2), .dot, .count(3), .none])
        XCTAssertEqual(choices.map(\.systemImage), ["tray", "square.grid.2x2", "square.grid.2x2", "briefcase", "tag"])
    }

    // MARK: - Hosting

    private func host(
        drawer: ChatListRailDrawer,
        openedRoomID: String? = nil,
        hasRail: Bool = true,
        box: FrameBox? = nil
    ) throws {
        let reportFrame: (CGRect) -> Void = { box?.frame = $0 }
        let shell = RoomNavigationShell(
            rooms: Item.all,
            isLoading: false,
            imageLoader: nil,
            usesStack: true,
            openedRoomID: openedRoomID,
            filter: .constant(.inbox),
            rail: hasRail ? RoomListRail.sample(selection: .inbox) : nil,
            drawer: drawer,
            reportDrawerFrame: reportFrame
        ) { _ in
            Text("Room")
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        window.rootViewController = UIHostingController(rootView: shell)
        window.makeKeyAndVisible()
        self.window = window
        addTeardownBlock { @MainActor in
            window.isHidden = true
        }
    }

    /// The drawer's edge swipe recognizer in the window, by its name.
    private var edgePan: UIScreenEdgePanGestureRecognizer? {
        window.flatMap { Self.recognizer(named: RoomListDrawerEdgePan.name, in: $0) }
    }

    private static func recognizer(named name: String, in view: UIView) -> UIScreenEdgePanGestureRecognizer? {
        if let found = view.gestureRecognizers?.first(where: { $0.name == name }) as? UIScreenEdgePanGestureRecognizer {
            return found
        }
        for subview in view.subviews {
            if let found = recognizer(named: name, in: subview) {
                return found
            }
        }
        return nil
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

extension RoomListRail {
    /// Two spaces and two labels, as the Mac rail preview has them: a space
    /// with a count and one with a dot, a label with a count and a muted
    /// label.
    static func sample(selection: ChatListRailFilter) -> RoomListRail {
        let labels = [
            ChatLabel(id: "work", name: "Work", colorIndex: 6, icon: "briefcase"),
            ChatLabel(id: "friends", name: "Friends", colorIndex: 0, isMuted: true),
        ]
        let name: String? = switch selection {
        case .inbox: nil
        case .space("!devobsessed"): "DevObsessed"
        case .space: "Family"
        case let .label(id): labels.first { $0.id == id }?.name
        }
        return RoomListRail(
            spaces: [
                ChatListRailSpace(id: "!devobsessed", name: "DevObsessed", badge: .count(2)),
                ChatListRailSpace(id: "!family", name: "Family", badge: .dot),
            ],
            labels: labels,
            labelBadges: ["work": .count(3)],
            selection: .constant(selection),
            name: name
        )
    }
}
