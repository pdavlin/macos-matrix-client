@testable import MactrixiOS
import UIKit
import XCTest

/// MATRIX-301: the scroll to the newest end when the timeline is not in a
/// window, such as under a screen that the user pushes over the room while
/// the send waits.
@MainActor
final class TimelineScrollOffTheWindowTests: XCTestCase {
    /// Off the window, UIKit moves at once and reports the end inside the
    /// call. No later report comes, so the flag must not stay on.
    func testAScrollToBottomOffTheWindowEndsAtOnce() {
        let feed = InsetFeed(count: 60)
        let controller = TimelineCollectionController(feed: feed, rowContext: .insetTests)
        controller.setBottomInset(102)
        controller.collectionView.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
        controller.collectionView.layoutIfNeeded()
        controller.collectionView.contentOffset.y = controller.newestEndOriginY + 900
        controller.collectionView.layoutIfNeeded()
        XCTAssertNil(controller.collectionView.window)

        feed.requestScrollToBottom()
        controller.update()

        XCTAssertFalse(controller.isScrollingToNewestEnd)
        XCTAssertEqual(controller.distanceFromNewestEnd, 0, accuracy: 0.01)
    }
}
