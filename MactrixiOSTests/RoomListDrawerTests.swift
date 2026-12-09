@testable import MactrixiOS
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-277: the rail drawer on the iPhone room list, and the rail menu
/// on iPad.
///
/// The shell is hosted in a window, as `RoomNavigationTests` does. The
/// drawer panel reports its frame, and the shell reports the edge swipe
/// recognizer when SwiftUI makes it. These checks run on every simulator, where the image
/// snapshots (`RoomListDrawerSnapshotTests`) run on one runtime only.
@MainActor
final class RoomListDrawerTests: XCTestCase {
    private typealias Item = SampleRoomListItem

    private final class FrameBox {
        var frame: CGRect?
    }

    private var window: UIWindow?
    /// The drawer's edge swipe recognizer, as the shell reports it when
    /// SwiftUI makes it for the hosted window.
    private var edgePan: UIScreenEdgePanGestureRecognizer?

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

    /// MATRIX-279: with a status bar and a home indicator, the rows stay in
    /// the safe area. Only the glass goes under the status bar.
    func testTheDrawerRowsStayInTheSafeArea() throws {
        let box = FrameBox()
        let controller = try host(
            drawer: ChatListRailDrawer(isOpen: true),
            box: box,
            safeArea: UIEdgeInsets(top: 59, left: 0, bottom: 34, right: 0)
        )

        XCTAssertTrue(waitUntil { self.firstDrawerRowFrame != nil }, "the drawer rows did not lay out")
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.3))
        let insets = controller.view.safeAreaInsets
        XCTAssertGreaterThanOrEqual(insets.top, 59, "the host has no top safe area")
        let row = try XCTUnwrap(firstDrawerRowFrame)
        let list = try XCTUnwrap(drawerList.map { $0.convert($0.bounds, to: nil) })
        let panel = try XCTUnwrap(box.frame)

        XCTAssertGreaterThanOrEqual(row.minY, insets.top, "the first row is under the status bar: \(row)")
        XCTAssertGreaterThanOrEqual(list.minY, insets.top, "the drawer list is under the status bar: \(list)")
        XCTAssertLessThanOrEqual(list.maxY, 844 - insets.bottom, "the drawer list is under the home indicator: \(list)")
        XCTAssertEqual(panel.minY, RoomListDrawerOverlay.margin, accuracy: 0.5, "the glass does not reach the top")
    }

    // MARK: Edge swipe and the Back gesture

    func testTheEdgeSwipeIsOnAtTheRootOfTheStack() throws {
        try host(drawer: ChatListRailDrawer())

        XCTAssertTrue(waitUntil { self.edgePan != nil }, "SwiftUI did not make the edge swipe")
        XCTAssertTrue(waitUntil { self.edgePan?.isEnabled == true }, "the edge swipe is off at the root")
        XCTAssertEqual(edgePan?.edges, .left)
    }

    /// With a room open, the edge swipe is the system Back gesture.
    func testTheEdgeSwipeIsOffWithARoomOpen() throws {
        try host(drawer: ChatListRailDrawer(), openedRoomID: "!dm1")

        XCTAssertTrue(waitUntil { self.edgePan != nil }, "SwiftUI did not make the edge swipe")
        XCTAssertEqual(edgePan?.isEnabled, false)
    }

    func testTheEdgeSwipeIsOffWhileTheDrawerIsOpen() throws {
        try host(drawer: ChatListRailDrawer(isOpen: true))

        XCTAssertTrue(waitUntil { self.edgePan != nil }, "SwiftUI did not make the edge swipe")
        XCTAssertEqual(edgePan?.isEnabled, false)
    }

    /// No rail: no drawer, and the edge swipe is off.
    func testAShellWithNoRailHasNoEdgeSwipe() throws {
        let box = FrameBox()
        try host(drawer: ChatListRailDrawer(), hasRail: false, box: box)

        XCTAssertTrue(waitUntil { self.edgePan != nil }, "SwiftUI did not make the edge swipe")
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

    @discardableResult
    private func host(
        drawer: ChatListRailDrawer,
        openedRoomID: String? = nil,
        hasRail: Bool = true,
        box: FrameBox? = nil,
        safeArea: UIEdgeInsets = .zero
    ) throws -> UIViewController {
        let reportFrame: (CGRect) -> Void = { box?.frame = $0 }
        let reportEdgePan: (UIScreenEdgePanGestureRecognizer) -> Void = { [weak self] in self?.edgePan = $0 }
        let shell = RoomNavigationShell(
            rooms: Item.all,
            isLoading: false,
            imageLoader: nil,
            usesStack: true,
            openedRoomID: openedRoomID,
            filter: .constant(.inbox),
            rail: hasRail ? RoomListRail.sample(selection: .inbox) : nil,
            drawer: drawer,
            reportDrawerFrame: reportFrame,
            reportEdgePan: reportEdgePan
        ) { _ in
            Text("Room")
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        let controller = UIHostingController(rootView: shell)
        // The simulator's own insets, if any, add to these.
        controller.additionalSafeAreaInsets = safeArea
        window.rootViewController = controller
        window.makeKeyAndVisible()
        self.window = window
        addTeardownBlock { @MainActor in
            window.isHidden = true
        }
        return controller
    }

    /// The drawer's list in the window: the list narrower than the screen,
    /// where the room list behind it is as wide as the screen.
    private var drawerList: UICollectionView? {
        window.flatMap { Self.collectionViews(in: $0) }?.first { view in
            let frame = view.convert(view.bounds, to: nil)
            return frame.width > 0 && frame.width < 389
        }
    }

    /// The first drawer row (the Inbox) in window coordinates.
    private var firstDrawerRowFrame: CGRect? {
        guard let list = drawerList, let cell = list.cellForItem(at: IndexPath(item: 0, section: 0)) else { return nil }
        return cell.convert(cell.bounds, to: nil)
    }

    private static func collectionViews(in view: UIView) -> [UICollectionView] {
        let own = (view as? UICollectionView).map { [$0] } ?? []
        return own + view.subviews.flatMap { collectionViews(in: $0) }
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
