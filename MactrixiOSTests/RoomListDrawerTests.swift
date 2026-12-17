@testable import MactrixiOS
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-277: the rail drawer on the iPhone room list, and the rail menu
/// on iPad.
///
/// The shell is hosted in a window, as `RoomNavigationTests` does. The
/// drawer panel reports its frame. SwiftUI makes the edge swipe recognizer
/// on the first touch, so the edge swipe tests check its enable rule
/// (`RoomListDrawerEdgePan.isEnabled`), the rule the shell applies. These
/// checks run on every simulator, where the image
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

    /// MATRIX-315: the icons, the badges, and the headers have the same
    /// distance from the panel's edges on every iOS version. On iOS 27.3 the
    /// list's default put the badges on the trailing edge.
    func testTheDrawerRowsKeepTheirDistanceFromThePanelEdges() throws {
        let box = FrameBox()
        try host(drawer: ChatListRailDrawer(isOpen: true), box: box)
        // The first space: an icon at the start, a count at the end.
        let row = IndexPath(item: 0, section: 1)
        XCTAssertTrue(waitUntil { self.drawnFrame(ofRow: row) != nil }, "the drawer rows did not lay out")
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.3))

        let panel = try XCTUnwrap(box.frame)
        let content = try XCTUnwrap(drawnFrame(ofRow: row))
        let header = try XCTUnwrap(drawnFrame(ofHeader: 1))
        XCTAssertEqual(content.minX - panel.minX, 16, accuracy: 1, "the icon: \(content) in \(panel)")
        XCTAssertEqual(panel.maxX - content.maxX, 16, accuracy: 1, "the badge: \(content) in \(panel)")
        XCTAssertEqual(header.minX - panel.minX, 16, accuracy: 1, "the header: \(header) in \(panel)")
    }

    /// MATRIX-318: the closed drawer shows no shadow, and no part of the panel
    /// on the screen is translucent, with or without a leading safe area (the
    /// landscape notch side).
    func testThePanelIsOpaqueWhenItReachesTheScreenEdge() {
        for inset in [0.0, 59] {
            let width = 320.0
            let slide = { RoomListDrawerSlide(progress: $0, width: width, leadingInset: inset) }
            XCTAssertEqual(slide(0).opacity, 0, "the closed drawer has a shadow")
            XCTAssertEqual(slide(1).offset, 0)

            for step in 1 ... 1000 {
                let panel = slide(Double(step) / 1000)
                let trailingEdge = inset + width + panel.offset
                if trailingEdge > 0 {
                    XCTAssertEqual(panel.opacity, 1, "translucent at \(trailingEdge) pt with an inset of \(inset) pt")
                }
            }
        }
    }

    // MARK: Edge swipe and the Back gesture

    func testTheEdgeSwipeIsOnAtTheRootOfTheStack() {
        XCTAssertTrue(edgeSwipeIsEnabled())
    }

    /// With a room open, the edge swipe is the system Back gesture.
    func testTheEdgeSwipeIsOffWithARoomOpen() {
        XCTAssertFalse(edgeSwipeIsEnabled(isAtRoot: false))
    }

    func testTheEdgeSwipeIsOffWhileTheDrawerIsOpen() {
        XCTAssertFalse(edgeSwipeIsEnabled(isDrawerOpen: true))
    }

    /// The search field takes the screen, so the edge swipe is off.
    func testTheEdgeSwipeIsOffWhileSearching() {
        XCTAssertFalse(edgeSwipeIsEnabled(isSearchPresented: true))
    }

    /// No rail: no drawer, and the edge swipe is off.
    func testAShellWithNoRailHasNoEdgeSwipe() throws {
        XCTAssertFalse(edgeSwipeIsEnabled(hasRail: false))

        let box = FrameBox()
        try host(drawer: ChatListRailDrawer(), hasRail: false, box: box)
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.5))
        XCTAssertNil(box.frame, "a shell with no rail drew a drawer")
    }

    private func edgeSwipeIsEnabled(
        hasRail: Bool = true,
        isAtRoot: Bool = true,
        isSearchPresented: Bool = false,
        isDrawerOpen: Bool = false
    ) -> Bool {
        RoomListDrawerEdgePan.isEnabled(
            hasRail: hasRail,
            isAtRoot: isAtRoot,
            isSearchPresented: isSearchPresented,
            isDrawerOpen: isDrawerOpen
        )
    }

    // MARK: Choices

    func testTheChoicesFollowTheMacRailOrderWithItsBadges() {
        let choices = RoomListRail.sample(selection: .inbox).choices

        XCTAssertEqual(
            choices.map(\.filter),
            [.inbox, .space("!acme"), .space("!family"), .label("work"), .label("friends")]
        )
        XCTAssertEqual(choices.map(\.badge), [.none, .count(2), .dot, .count(3), .none])
        XCTAssertEqual(choices.map(\.systemImage), ["tray", "square.grid.2x2", "square.grid.2x2", "briefcase", "tag"])
    }

    // MARK: - Hosting

    @discardableResult
    private func host(
        drawer: ChatListRailDrawer,
        hasRail: Bool = true,
        box: FrameBox? = nil,
        safeArea: UIEdgeInsets = .zero
    ) throws -> UIViewController {
        let reportFrame: (CGRect) -> Void = { box?.frame = $0 }
        let shell = RoomNavigationShell(
            rooms: Item.all,
            isLoading: false,
            imageLoader: nil,
            usesStack: true,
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

    /// What a drawer row draws, in window coordinates. The cell itself is as
    /// wide as the list.
    private func drawnFrame(ofRow path: IndexPath) -> CGRect? {
        (drawerList?.cellForItem(at: path)?.contentView.layer).flatMap(Self.drawnFrame)
    }

    private func drawnFrame(ofHeader section: Int) -> CGRect? {
        let path = IndexPath(item: 0, section: section)
        let header = drawerList?.supplementaryView(forElementKind: UICollectionView.elementKindSectionHeader, at: path)
        return (header as? UICollectionViewCell).flatMap { Self.drawnFrame(of: $0.contentView.layer) }
    }

    /// The area of the layers with no sublayers: the icon, the text, and the
    /// badge.
    private static func drawnFrame(of layer: CALayer) -> CGRect? {
        guard let sublayers = layer.sublayers, !sublayers.isEmpty else {
            return layer.bounds.isEmpty ? nil : layer.convert(layer.bounds, to: nil)
        }
        return sublayers.compactMap { drawnFrame(of: $0) }.reduce(nil) { $0?.union($1) ?? $1 }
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
        case .space("!acme"): "Acme"
        case .space: "Family"
        case let .label(id): labels.first { $0.id == id }?.name
        }
        return RoomListRail(
            spaces: [
                ChatListRailSpace(id: "!acme", name: "Acme", badge: .count(2)),
                ChatListRailSpace(id: "!family", name: "Family", badge: .dot),
            ],
            labels: labels,
            labelBadges: ["work": .count(3)],
            selection: .constant(selection),
            name: name
        )
    }
}
