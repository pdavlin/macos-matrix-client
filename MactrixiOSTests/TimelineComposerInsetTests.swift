@testable import MactrixiOS
import Models
import SwiftUI
import Tokens
import UIKit
import Utils
import XCTest

/// MATRIX-301: the composer floats over the timeline's newest end. The
/// collection view takes the covered height as its inset, and a change of the
/// inset keeps the viewport's distance from the newest end.
@MainActor
final class TimelineComposerInsetTests: XCTestCase {
    private static let viewport = CGSize(width: 390, height: 700)
    /// The composer with one line and the home indicator, then the keyboard.
    private static let composer: CGFloat = 102
    private static let keyboard: CGFloat = 404

    private var window: UIWindow?

    override func tearDown() async throws {
        window?.isHidden = true
        window = nil
        try await super.tearDown()
    }

    /// A timeline of `count` messages in a window, with the composer's inset.
    private func makeTimeline(
        count: Int = 60,
        inset: CGFloat = composer,
        size: CGSize = viewport,
        tallMessage: Int? = nil
    ) throws -> (TimelineCollectionController, InsetFeed) {
        let feed = InsetFeed(count: count, tallMessage: tallMessage)
        let controller = TimelineCollectionController(feed: feed, rowContext: .insetTests)
        // As the representable does it: the inset comes before the first
        // layout.
        controller.setBottomInset(inset)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        window.makeKeyAndVisible()
        self.window = window
        controller.collectionView.frame = CGRect(origin: .zero, size: size)
        root.view.addSubview(controller.collectionView)
        controller.collectionView.layoutIfNeeded()
        return (controller, feed)
    }

    /// Where the top edge of a row is above the covered part, in points.
    private func height(ofRow id: String, in controller: TimelineCollectionController) throws -> CGFloat {
        let row = try XCTUnwrap(controller.snapshot.indexOfItem(id))
        let minY = try XCTUnwrap(controller.layout.geometry.minY(ofRow: row))
        return minY - controller.originY - controller.collectionView.contentInset.top
    }

    private func scroll(_ controller: TimelineCollectionController, toDistance distance: CGFloat) {
        controller.collectionView.contentOffset = CGPoint(x: 0, y: controller.newestEndOriginY + distance)
        controller.collectionView.layoutIfNeeded()
    }

    // MARK: - The inset

    func testInsetIsTheCoveredHeightAndTheGap() {
        XCTAssertEqual(TimelineComposerInset.bottomInset(coveredHeight: 0), 0)
        XCTAssertEqual(TimelineComposerInset.bottomInset(coveredHeight: 94), 94 + TimelineComposerInset.gap)
    }

    func testATimelineOpensWithTheNewestRowAboveTheComposer() async throws {
        let (controller, feed) = try makeTimeline()
        try await settle(controller)

        XCTAssertEqual(controller.originY, -Self.composer, accuracy: 0.01)
        XCTAssertEqual(try height(ofRow: feed.newestId, in: controller), 0, accuracy: 0.01)
        XCTAssertTrue(feed.isAtBottom)
    }

    /// A chat with few messages rests on the composer too.
    func testAShortTimelineRestsAboveTheComposer() async throws {
        let (controller, feed) = try makeTimeline(count: 2)

        controller.setBottomInset(Self.keyboard)
        controller.setBottomInset(Self.composer)
        try await settle(controller)

        XCTAssertLessThan(controller.layout.geometry.contentHeight, Self.viewport.height)
        XCTAssertEqual(try height(ofRow: feed.newestId, in: controller), 0, accuracy: 0.01)
        XCTAssertTrue(feed.isAtBottom)
    }

    // MARK: - The newest end

    /// Each height the composer can take: more lines, a reply bar, the
    /// attachments, the keyboard, and back.
    func testATimelineAtTheNewestEndStaysThere() async throws {
        let (controller, feed) = try makeTimeline()

        for inset in [122.5, 168, 235, 290, Self.keyboard, 535, Self.composer, 12, Self.composer] {
            controller.setBottomInset(inset)
            controller.collectionView.layoutIfNeeded()
            XCTAssertEqual(try height(ofRow: feed.newestId, in: controller), 0, accuracy: 0.01, "inset \(inset)")
        }
        try await settle(controller)
        XCTAssertTrue(feed.isAtBottom)
    }

    func testAMessageThatArrivesAtTheNewestEndShowsAboveTheComposer() async throws {
        let (controller, feed) = try makeTimeline()
        controller.setBottomInset(Self.keyboard)

        feed.arrive()
        controller.update()
        try await settle(controller)

        XCTAssertEqual(try height(ofRow: feed.newestId, in: controller), 0, accuracy: 0.01)
        XCTAssertTrue(feed.isAtBottom)
    }

    // MARK: - Reading older messages

    func testTheReadingPositionHoldsThroughEachInset() async throws {
        let (controller, feed) = try makeTimeline()
        scroll(controller, toDistance: 900)
        let anchor = try XCTUnwrap(controller.currentScrollAnchor())
        let before = try height(ofRow: anchor.rowId, in: controller)

        for inset in [122.5, 168, 235, 290, Self.keyboard, 535, Self.composer] {
            controller.setBottomInset(inset)
            controller.collectionView.layoutIfNeeded()
            XCTAssertEqual(try height(ofRow: anchor.rowId, in: controller), before, accuracy: 0.01, "inset \(inset)")
        }
        try await settle(controller)
        XCTAssertFalse(feed.isAtBottom)
    }

    /// A short scroll up is not "at the bottom". With a threshold measured
    /// from the document origin, the composer's height would hide it.
    func testAShortScrollUpHoldsWhenAMessageArrives() async throws {
        let (controller, feed) = try makeTimeline()
        scroll(controller, toDistance: 60)
        let reading = feed.newestId
        let before = try height(ofRow: reading, in: controller)

        feed.arrive()
        controller.update()
        try await settle(controller)

        XCTAssertNotEqual(feed.newestId, reading)
        XCTAssertEqual(try height(ofRow: reading, in: controller), before, accuracy: 0.01)
        XCTAssertFalse(feed.isAtBottom)
    }

    func testAMessageThatArrivesWithTheKeyboardUpMovesNoOlderRow() throws {
        let (controller, feed) = try makeTimeline()
        scroll(controller, toDistance: 900)
        controller.setBottomInset(Self.keyboard)
        let anchor = try XCTUnwrap(controller.currentScrollAnchor())
        let before = try height(ofRow: anchor.rowId, in: controller)

        feed.arrive()
        controller.update()
        controller.setBottomInset(Self.composer)

        XCTAssertEqual(try height(ofRow: anchor.rowId, in: controller), before, accuracy: 0.01)
    }

    /// At the oldest end the rows cannot go further down than the top edge.
    func testTheOldestRowStaysAtTheTopEdge() throws {
        let (controller, _) = try makeTimeline()
        controller.setBottomInset(Self.keyboard)
        controller.collectionView.contentOffset.y = controller.oldestEndOriginY

        controller.setBottomInset(Self.composer)

        XCTAssertEqual(
            controller.originY + Self.viewport.height,
            controller.layout.geometry.contentHeight,
            accuracy: 0.01
        )
    }

    // MARK: - Rotation

    func testARotationKeepsTheNewestEndInBothOrders() async throws {
        for insetFirst in [true, false] {
            let (controller, feed) = try makeTimeline()
            let turn = { (size: CGSize, inset: CGFloat) in
                if insetFirst { controller.setBottomInset(inset) }
                controller.collectionView.frame.size = size
                controller.collectionView.layoutIfNeeded()
                if !insetFirst { controller.setBottomInset(inset) }
            }

            turn(CGSize(width: 750, height: 340), 89)
            try await settle(controller)
            XCTAssertEqual(try height(ofRow: feed.newestId, in: controller), 0, accuracy: 0.01, "inset first: \(insetFirst)")

            turn(Self.viewport, Self.composer)
            try await settle(controller)
            XCTAssertEqual(try height(ofRow: feed.newestId, in: controller), 0, accuracy: 0.01, "inset first: \(insetFirst)")
            XCTAssertTrue(feed.isAtBottom)
        }
    }

    /// The content at the composer's top edge stays there, also while the drain
    /// measures the rows that the rotation left, and the way back is exact.
    func testARotationKeepsTheContentAtTheComposerInBothOrders() async throws {
        for insetFirst in [true, false] {
            let (controller, _) = try makeTimeline()
            scroll(controller, toDistance: 900)
            try await checkARotation(of: controller, insetFirst: insetFirst, "inset first: \(insetFirst)")
        }
    }

    /// A message taller than the screen: its start is under the composer, its
    /// middle is at the composer's edge, or only its end is on the screen.
    func testARotationKeepsTheReadingPlaceInATallMessage() async throws {
        for share in [0.05, 0.5, 0.9] {
            let (controller, feed) = try makeTimeline(tallMessage: 12)
            let row = try XCTUnwrap(controller.snapshot.indexOfItem(feed.ids[12]))
            let height = controller.layout.geometry.heights[row]
            XCTAssertGreaterThan(height, Self.viewport.height)
            scroll(controller, toDistance: controller.layout.geometry.offsets[row] + share * height)

            try await checkARotation(of: controller, insetFirst: true, "share \(share)")
        }
    }

    private func checkARotation(of controller: TimelineCollectionController, insetFirst: Bool, _ message: String) async throws {
        // Read from the geometry, not from the container's own anchor.
        func edge() -> CGFloat {
            controller.originY + controller.collectionView.contentInset.top
        }
        let geometry = controller.layout.geometry
        let row = try XCTUnwrap(geometry.offsets.lastIndex { $0 <= edge() })
        let share = (edge() - geometry.offsets[row]) / geometry.heights[row]
        func drift() -> CGFloat {
            let geometry = controller.layout.geometry
            return geometry.offsets[row] + share * geometry.heights[row] - edge()
        }
        let distance = controller.distanceFromNewestEnd

        for (size, inset) in [(CGSize(width: 750, height: 340), 89), (Self.viewport, Self.composer)] {
            if insetFirst { controller.setBottomInset(inset) }
            controller.collectionView.frame.size = size
            controller.collectionView.layoutIfNeeded()
            if !insetFirst { controller.setBottomInset(inset) }
            XCTAssertEqual(drift(), 0, accuracy: 0.5, message)
            try await waitForDrain(controller)
            XCTAssertEqual(drift(), 0, accuracy: 0.5, message)
        }
        XCTAssertEqual(controller.distanceFromNewestEnd, distance, accuracy: 0.5, message)
    }

    private func waitForDrain(_ controller: TimelineCollectionController) async throws {
        let deadline = Date.now.addingTimeInterval(10)
        while controller.hasDrainWork, Date.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(controller.hasDrainWork)
        controller.collectionView.layoutIfNeeded()
    }

    // MARK: - Cost

    /// The keyboard animation sets the inset in each frame. That must not
    /// measure a row or walk the timeline again.
    func testAnInsetChangeRunsNoLayoutPass() throws {
        let (controller, _) = try makeTimeline(count: 400)
        scroll(controller, toDistance: 900)
        let probe = TimelineGateLayoutProbe()
        probe.source = controller
        controller.layout.heightSource = probe
        let misses = controller.heightCache.stats.misses

        for step in 0 ... 60 {
            controller.setBottomInset(Self.composer + CGFloat(step) * 5)
            controller.collectionView.layoutIfNeeded()
        }

        XCTAssertEqual(probe.passes, 0)
        XCTAssertEqual(probe.rowRereads, 0)
        XCTAssertEqual(controller.heightCache.stats.misses, misses)
    }

    // MARK: - Rows under the composer

    /// The rows go under the home indicator now. The system gives a cell
    /// there a safe area, and a cell that obeys it draws its text too high.
    func testARowDrawsTheSameInTheBottomSafeArea() async throws {
        let (controller, feed) = try makeTimeline()
        let root = try XCTUnwrap(window?.rootViewController)
        let id = feed.ids[8]
        var cellIsInTheSafeArea = true
        func image(atDistance distance: CGFloat) async throws -> UIImage {
            scroll(controller, toDistance: distance)
            try await settle(controller)
            let row = try XCTUnwrap(controller.snapshot.indexOfItem(id))
            let cell = try XCTUnwrap(controller.collectionView.cellForItem(at: IndexPath(item: row, section: 0)))
            let safe = root.view.safeAreaLayoutGuide.layoutFrame
            cellIsInTheSafeArea = safe.contains(cell.convert(cell.bounds, to: root.view))
            return UIGraphicsImageRenderer(bounds: cell.bounds).image { _ in
                cell.drawHierarchy(in: cell.bounds, afterScreenUpdates: true)
            }
        }
        let rowMinY = try XCTUnwrap(controller.layout.geometry.minY(ofRow: 8))

        // 300 pt up the screen, then at the bottom edge of the viewport.
        let free = try await image(atDistance: rowMinY + Self.composer - 300)
        XCTAssertTrue(cellIsInTheSafeArea)
        root.additionalSafeAreaInsets.bottom = root.view.bounds.height - Self.viewport.height + 60
        controller.collectionView.setNeedsLayout()
        let covered = try await image(atDistance: rowMinY + Self.composer - 4)

        XCTAssertFalse(cellIsInTheSafeArea, "the cell is not under the home indicator, so the test shows nothing")
        XCTAssertEqual(covered.size, free.size)
        XCTAssertEqual(covered.pngData(), free.pngData())
    }
}

// MARK: - Waits, scroll to bottom

/// The scroll to the newest end animates for 0.33 s, and a slow machine can
/// end it before a wait of 60 or 100 ms ends. So a test makes its change at
/// once after the request, while the flag shows the scroll, and then waits
/// for the end.
extension TimelineComposerInsetTests {
    /// Lets the main actor run in steps of 50 ms until `isDone` holds, the
    /// report after the update ran, and the timeline does not move for 5
    /// steps. Fails the test after 10 s.
    private func settle(
        _ controller: TimelineCollectionController,
        _ what: String = "The timeline",
        until isDone: () -> Bool = { true }
    ) async throws {
        func rest() -> [CGFloat] {
            [controller.originY, controller.collectionView.contentInset.top, controller.feed.isAtBottom ? 1 : 0]
        }
        let deadline = Date.now.addingTimeInterval(10)
        var last = rest()
        var still = 0
        while still < 5 {
            guard Date.now < deadline else {
                XCTFail("\(what) did not settle in 10 s")
                return
            }
            try await Task.sleep(for: .milliseconds(50))
            let now = rest()
            still = isDone() && !controller.scrollReportScheduled && now == last ? still + 1 : 0
            last = now
        }
    }

    /// Waits until the scroll to the newest end ended and the timeline rests.
    private func settleAfterTheScroll(_ controller: TimelineCollectionController) async throws {
        try await settle(controller, "The scroll to the newest end") { !controller.isScrollingToNewestEnd }
    }

    /// A send makes the field smaller while the timeline scrolls to the new
    /// message. The scroll must end at the new place, with no empty space.
    func testScrollToBottomEndsAboveAComposerThatChanged() async throws {
        let (controller, feed) = try makeTimeline(inset: 290)
        scroll(controller, toDistance: 900)

        feed.requestScrollToBottom()
        controller.update()
        XCTAssertTrue(controller.isScrollingToNewestEnd)
        controller.setBottomInset(Self.composer)
        try await settleAfterTheScroll(controller)

        XCTAssertEqual(controller.originY, -Self.composer, accuracy: 0.5)
        XCTAssertFalse(controller.isScrollingToNewestEnd)
        XCTAssertTrue(feed.isAtBottom)
    }

    /// A send: the field gets smaller while the timeline scrolls to the newest
    /// end, and then the local echo arrives. The new inset starts a new
    /// animation, and the timeline must still know that it scrolls, or the
    /// message stays behind the composer.
    func testAMessageThatArrivesAfterTheComposerChangedDuringTheScrollShowsAboveIt() async throws {
        let (controller, feed) = try makeTimeline(inset: 290)
        scroll(controller, toDistance: 900)

        feed.requestScrollToBottom()
        controller.update()
        controller.setBottomInset(Self.composer)
        XCTAssertTrue(controller.isScrollingToNewestEnd)
        feed.arrive()
        controller.update()
        try await settleAfterTheScroll(controller)

        XCTAssertEqual(try height(ofRow: feed.newestId, in: controller), 0, accuracy: 0.5)
        XCTAssertTrue(feed.isAtBottom)
    }

    /// The local echo of a send arrives while the timeline scrolls down.
    func testAMessageThatArrivesDuringTheScrollToBottomShowsAboveTheComposer() async throws {
        let (controller, feed) = try makeTimeline()
        scroll(controller, toDistance: 900)

        feed.requestScrollToBottom()
        controller.update()
        XCTAssertTrue(controller.isScrollingToNewestEnd)
        feed.arrive()
        controller.update()
        try await settleAfterTheScroll(controller)

        XCTAssertEqual(try height(ofRow: feed.newestId, in: controller), 0, accuracy: 0.5)
        XCTAssertTrue(feed.isAtBottom)
    }

    /// Something else can end the scroll to the newest end, such as an offset
    /// that the timeline sets with no animation, or a touch. Then the reader
    /// can go up, and the keyboard must not bring the newest end back.
    ///
    /// `setContentOffset(_:animated: false)` stops UIKit's animation. A
    /// write of `contentOffset` does not: the animation goes on to the newest
    /// end.
    func testAScrollToBottomThatStopsDoesNotPullTheReaderBack() async throws {
        let (controller, feed) = try makeTimeline()
        scroll(controller, toDistance: 1500)
        feed.requestScrollToBottom()
        controller.update()
        XCTAssertTrue(controller.isScrollingToNewestEnd)
        let stop = CGPoint(x: 0, y: controller.newestEndOriginY + 1200)
        controller.collectionView.setContentOffset(stop, animated: false)
        try await settle(controller)
        XCTAssertEqual(controller.distanceFromNewestEnd, 1200, accuracy: 0.01, "the scroll did not stop")

        scroll(controller, toDistance: 900)
        controller.setBottomInset(Self.keyboard)
        XCTAssertFalse(controller.isScrollingToNewestEnd, "the keyboard scrolls to the newest end")
        try await settleAfterTheScroll(controller)

        XCTAssertEqual(controller.distanceFromNewestEnd, 900, accuracy: 0.01)
    }
}

// MARK: - A drag

extension TimelineComposerInsetTests {
    /// The composer grows while a finger holds the timeline at the newest end,
    /// so the content stays under the finger. The end of the drag shows the
    /// newest row again.
    func testTheNewestRowComesBackAfterADragInWhichTheComposerGrew() async throws {
        let (controller, feed) = try makeTimeline()
        beginDrag(controller)
        scroll(controller, toDistance: 20)
        let offset = controller.originY

        controller.setBottomInset(168)
        controller.setBottomInset(290)
        XCTAssertEqual(controller.originY, offset, "the content stays under the finger")

        endDrag(controller)
        try await settleAfterTheScroll(controller)
        XCTAssertEqual(try height(ofRow: feed.newestId, in: controller), 0, accuracy: 0.01)
    }

    func testADragAwayFromTheNewestEndStaysWhereItEnds() async throws {
        let (controller, _) = try makeTimeline()
        beginDrag(controller)
        controller.setBottomInset(290)
        scroll(controller, toDistance: 600)
        let offset = controller.originY
        endDrag(controller)
        try await settleAfterTheScroll(controller)
        XCTAssertEqual(controller.originY, offset)

        // A reader who holds the timeline away from the newest end.
        beginDrag(controller)
        controller.setBottomInset(Self.keyboard)
        endDrag(controller)
        try await settleAfterTheScroll(controller)
        XCTAssertEqual(controller.originY, offset)
    }

    /// The finger: the state that UIKit reports, and its delegate calls.
    private func beginDrag(_ controller: TimelineCollectionController) {
        object_setClass(controller.collectionView, HeldCollectionView.self)
        controller.scrollViewWillBeginDragging(controller.collectionView)
    }

    private func endDrag(_ controller: TimelineCollectionController) {
        var target = controller.collectionView.contentOffset
        controller.scrollViewWillEndDragging(controller.collectionView, withVelocity: .zero, targetContentOffset: &target)
        object_setClass(controller.collectionView, TimelineCollectionView.self)
        controller.scrollViewDidEndDragging(controller.collectionView, willDecelerate: false)
    }
}

/// A collection view that says that a finger drags it.
private final class HeldCollectionView: TimelineCollectionView {
    override var isTracking: Bool { true }
    override var isDragging: Bool { true }
}
