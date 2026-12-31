@testable import MactrixiOS
import Models
import Tokens
import UIKit
import XCTest

/// MATRIX-85: the iOS container's row bookkeeping, driven by a scripted feed.
/// No window: the drain runs unpaced and nothing here depends on geometry.
@MainActor
final class TimelineCollectionControllerTests: XCTestCase {
    private final class ScriptedFeed: TimelineFeed {
        var displayRows: [TimelineRow] = []
        var pending: [TimelineRowChange] = []
        var typingNames: [String] = []
        var isPaginating = false
        var paginationFailure: String?
        var isAtBottom = true
        var unseenArrivals = 0
        var scrollToBottomRequests = 0
        var focusRequestId: String? { nil }

        func drainRowChanges() -> [TimelineRowChange] {
            defer { pending.removeAll() }
            return pending
        }

        func touchObservedState() {}
        func itemIndexOfFocusRequest() -> Int? {
            nil
        }

        func setAtBottom(_ atBottom: Bool) {
            isAtBottom = atBottom
        }

        func requestScrollToBottom() {
            scrollToBottomRequests += 1
        }

        func fetchOlderMessages() async {}
        func retryPagination() {}
    }

    private var minute: TimeInterval = 0

    private func message(from sender: String, body: String = "Hello") -> TimelineRow {
        minute += 60
        return TimelineFixtureEvent(
            sender: sender,
            name: sender,
            date: Date(timeIntervalSince1970: minute),
            body: body,
            reactionPills: []
        ).row
    }

    private func makeController(_ feed: ScriptedFeed) -> TimelineCollectionController {
        TimelineCollectionController(
            feed: feed,
            rowContext: TimelineRowContext(
                timeline: nil,
                imageLoader: nil,
                ownUserId: "@me:fixture",
                showsReadReceipts: false,
                typography: .default,
                retryPagination: {}
            )
        )
    }

    func testInitialRowsGroupBySender() {
        let feed = ScriptedFeed()
        // Newest first: two from Ada, then one from Bob.
        feed.displayRows = [message(from: "@ada"), message(from: "@ada"), message(from: "@bob")]

        let controller = makeController(feed)

        XCTAssertEqual(controller.rows.count, 3)
        XCTAssertFalse(controller.senderHeaders.contains(controller.rows[0].uniqueId))
        XCTAssertTrue(controller.senderHeaders.contains(controller.rows[1].uniqueId))
        XCTAssertTrue(controller.senderHeaders.contains(controller.rows[2].uniqueId))
        XCTAssertEqual(controller.snapshot.itemIdentifiers, controller.rows.map(\.uniqueId))
    }

    func testNewestEndInsertJoinsTheSenderRun() {
        let feed = ScriptedFeed()
        feed.displayRows = [message(from: "@ada")]
        let controller = makeController(feed)

        let arrival = message(from: "@ada")
        feed.pending = [TimelineRowChange(change: .insert(index: 0, count: 1), rows: [arrival])]
        controller.update()

        XCTAssertEqual(controller.rows.first?.uniqueId, arrival.uniqueId)
        XCTAssertFalse(controller.senderHeaders.contains(arrival.uniqueId))
        XCTAssertEqual(controller.snapshot.itemIdentifiers, controller.rows.map(\.uniqueId))
    }

    func testRemovingTheOlderNeighborOpensANewRun() {
        let feed = ScriptedFeed()
        let newest = message(from: "@ada")
        feed.displayRows = [newest, message(from: "@bob"), message(from: "@ada")]
        let controller = makeController(feed)
        XCTAssertTrue(controller.senderHeaders.contains(newest.uniqueId))

        feed.pending = [TimelineRowChange(change: .remove(index: 1, count: 1), rows: [])]
        controller.update()

        XCTAssertEqual(controller.rows.count, 2)
        XCTAssertFalse(controller.senderHeaders.contains(newest.uniqueId))
    }

    func testDecorationRowsSitAtTheirEnds() {
        let feed = ScriptedFeed()
        feed.displayRows = [message(from: "@ada"), message(from: "@bob")]
        let controller = makeController(feed)

        feed.typingNames = ["Bob"]
        feed.isPaginating = true
        controller.update()

        XCTAssertEqual(controller.leadingDecorationCount, 1)
        XCTAssertEqual(controller.trailingDecorationCount, 1)
        XCTAssertEqual(controller.rows.count, 4)
        XCTAssertEqual(controller.snapshot.itemIdentifiers, controller.rows.map(\.uniqueId))

        // An older batch lands before the pagination row, not after it.
        feed.isPaginating = false
        let older = message(from: "@cleo")
        feed.pending = [TimelineRowChange(change: .insert(index: 2, count: 1), rows: [older])]
        controller.update()

        XCTAssertEqual(controller.trailingDecorationCount, 0)
        XCTAssertEqual(controller.rows.last?.uniqueId, older.uniqueId)
        XCTAssertEqual(controller.snapshot.itemIdentifiers, controller.rows.map(\.uniqueId))
    }

    func testContentUpdateQueuesForTheDrain() {
        let feed = ScriptedFeed()
        let row = message(from: "@ada", body: "Before")
        feed.displayRows = [row]
        let controller = makeController(feed)

        guard case let .message(_, event, _, _) = row, let fixture = event as? TimelineFixtureEvent else {
            return XCTFail("fixture row expected")
        }
        let edited = fixture.with(body: "After").row
        feed.pending = [TimelineRowChange(change: .update(index: 0), rows: [edited])]
        controller.update()

        XCTAssertEqual(controller.pendingRowUpdates.count, 1)
    }

    func testDuplicateInsertRebuildsInsteadOfTrapping() {
        let feed = ScriptedFeed()
        let row = message(from: "@ada")
        feed.displayRows = [row]
        let controller = makeController(feed)

        // The feed reports an insert of a row the container already holds.
        feed.pending = [TimelineRowChange(change: .insert(index: 0, count: 1), rows: [row])]
        controller.update()

        XCTAssertEqual(controller.rows.map(\.uniqueId), [row.uniqueId])
        XCTAssertEqual(controller.snapshot.itemIdentifiers, [row.uniqueId])
    }

    /// MATRIX-132: a reset rebuilds from the final display order, which
    /// already holds the rest of the batch. Replaying the later remove would
    /// drop a row the feed still has.
    func testResetEndsTheBatch() {
        let feed = ScriptedFeed()
        let newest = message(from: "@ada")
        let oldest = message(from: "@bob")
        feed.displayRows = [newest, oldest]
        let controller = makeController(feed)

        // The final display order, after the remove the batch carries.
        feed.displayRows = [oldest]
        feed.pending = [
            TimelineRowChange(change: .reset, rows: []),
            TimelineRowChange(change: .remove(index: 0, count: 1), rows: []),
        ]
        controller.update()

        XCTAssertTrue(controller.batchDidResync)
        XCTAssertEqual(controller.rows.map(\.uniqueId), [oldest.uniqueId])
        XCTAssertEqual(controller.snapshot.itemIdentifiers, [oldest.uniqueId])
    }

    /// MATRIX-132: the initial load and a reset keep the newest copy of a
    /// repeated identity, so the snapshot never sees a duplicate.
    func testRepeatedIdentityIsDroppedOnLoadAndReset() {
        let feed = ScriptedFeed()
        let repeated = message(from: "@ada")
        let other = message(from: "@bob")
        feed.displayRows = [repeated, other, repeated]
        let controller = makeController(feed)

        XCTAssertEqual(controller.rows.map(\.uniqueId), [repeated.uniqueId, other.uniqueId])
        XCTAssertEqual(controller.snapshot.itemIdentifiers, controller.rows.map(\.uniqueId))

        feed.displayRows = [other, repeated, other]
        feed.pending = [TimelineRowChange(change: .reset, rows: [])]
        controller.update()

        XCTAssertEqual(controller.rows.map(\.uniqueId), [other.uniqueId, repeated.uniqueId])
        XCTAssertEqual(controller.snapshot.itemIdentifiers, controller.rows.map(\.uniqueId))
    }

    // MARK: Link preview images (MATRIX-338)

    private func linkPreviewRow(imageKey: String) -> TimelineRow {
        minute += 60
        var event = TimelineFixtureEvent(
            sender: "@ada",
            name: "@ada",
            date: Date(timeIntervalSince1970: minute),
            body: "https://video.example.com/watch",
            reactionPills: []
        )
        event.linkPreviews = [
            LinkPreviewCard(
                url: URL(string: "https://video.example.com/watch") ?? URL(filePath: "/"),
                siteName: "Example Video",
                title: "A title",
                summary: nil,
                image: LinkPreviewImage(source: .plain(mxc: imageKey), width: 1280, height: 720)
            ),
        ]
        return event.row
    }

    /// The measure reads the failed images: the image box goes, so the row
    /// is shorter.
    func testAFailedImageMakesTheRowShorter() {
        let key = "mxc://example.org/\(UUID().uuidString)"
        let row = linkPreviewRow(imageKey: key)
        let controller = makeController(ScriptedFeed())
        let withImage = controller.measureRowHeight(row, width: 390)
        LinkPreviewImageFailures.shared.markFailed(key)
        let withoutImage = controller.measureRowHeight(row, width: 390)
        XCTAssertLessThan(withoutImage, withImage - 100)
    }

    /// A failure re-measures the rows of that image only.
    func testAFailedImageRemeasuresItsRows() {
        let key = "mxc://example.org/\(UUID().uuidString)"
        let feed = ScriptedFeed()
        let card = linkPreviewRow(imageKey: key)
        let other = linkPreviewRow(imageKey: "mxc://example.org/other")
        let plain = message(from: "@bob")
        feed.displayRows = [plain, card, other]
        let controller = makeController(feed)

        controller.handleLinkPreviewImageFailure(Notification(
            name: LinkPreviewImageFailures.didFail,
            userInfo: [LinkPreviewImageFailures.keyKey: key]
        ))
        XCTAssertEqual(controller.pendingLinkPreviewImageKeys, [key])
        controller.remeasureRowsForLinkPreviewImages()

        XCTAssertTrue(controller.pendingLinkPreviewImageKeys.isEmpty)
        XCTAssertEqual(controller.rowRevisions[card.uniqueId], 1)
        XCTAssertNil(controller.rowRevisions[other.uniqueId])
        XCTAssertNil(controller.rowRevisions[plain.uniqueId])
    }

    /// Only a permanent failure takes the image box away (and posts
    /// `didFail`): a refused source, a definitive Matrix error, data that is
    /// not an image. A transient one keeps the box for the next load.
    func testOnlyAPermanentFailureMarksTheImage() {
        let failures = LinkPreviewImageFailures()
        // One post for each permanent failure, and no more.
        let posted = expectation(forNotification: LinkPreviewImageFailures.didFail, object: failures)
        posted.expectedFulfillmentCount = 4
        posted.assertForOverFulfill = true

        let transient: [any Error] = [LinkPreviewImageLoadFailure.transient, URLError(.notConnectedToInternet), URLError(.timedOut)]
        for (index, error) in transient.enumerated() {
            failures.record(error, for: "transient\(index)")
            XCTAssertFalse(failures.hasFailed("transient\(index)"), "\(error)")
        }
        let permanent: [any Error] = [
            LinkPreviewImageLoadFailure.refusedSource,
            LinkPreviewImageLoadFailure.homeserver(errcode: "M_NOT_FOUND"),
            LinkPreviewImageLoadFailure.undecodable,
            MediaThumbnailDecoder.DecodeError(),
        ]
        for (index, error) in permanent.enumerated() {
            failures.record(error, for: "permanent\(index)")
            XCTAssertTrue(failures.hasFailed("permanent\(index)"), "\(error)")
        }
        wait(for: [posted], timeout: 1)
    }
}

/// Apart from the class body, which is at its length limit.
extension TimelineCollectionControllerTests {
    // MARK: Fetched link previews (MATRIX-341)

    /// The measure reads the store: a cached preview is in the first layout,
    /// and its image box takes the saved image's shape.
    func testAFetchedPreviewMakesTheRowTaller() throws {
        let store = FetchedLinkPreviewStore.shared
        store.configure(directory: FileManager.default.temporaryDirectory.appending(component: UUID().uuidString), fetcher: nil)
        defer { store.configure(directory: nil, fetcher: nil) }
        let url = "https://news.example.com/\(UUID().uuidString)"
        let row = message(from: "@ada", body: "Read \(url)")
        let controller = makeController(ScriptedFeed())
        let plain = controller.measureRowHeight(row, width: 390)
        try store.remember(
            FetchedLinkPreview(title: "A title", image: FetchedLinkPreview.Picture(fileName: "a.jpg", width: 1200, height: 600), icon: nil),
            for: XCTUnwrap(URL(string: url))
        )
        let withCard = controller.measureRowHeight(row, width: 390)
        XCTAssertGreaterThan(withCard, plain + 100)
    }

    /// A preview that arrives re-measures the rows of its link only.
    func testAFetchedPreviewRemeasuresItsRows() throws {
        let feed = ScriptedFeed()
        let linked = message(from: "@ada", body: "Read https://news.example.com/story")
        let other = message(from: "@bob", body: "Read https://news.example.com/other")
        let plain = message(from: "@cy")
        feed.displayRows = [plain, linked, other]
        let controller = makeController(feed)

        let key = try XCTUnwrap(LinkPreviewLinks.key(for: XCTUnwrap(URL(string: "https://NEWS.example.com/story#top"))))
        controller.remeasureRowsForFetchedLinkPreviews([key])

        XCTAssertEqual(controller.rowRevisions[linked.uniqueId], 1)
        XCTAssertNil(controller.rowRevisions[other.uniqueId])
        XCTAssertNil(controller.rowRevisions[plain.uniqueId])
    }
}
