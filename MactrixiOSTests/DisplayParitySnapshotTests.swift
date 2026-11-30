@testable import MactrixiOS
import Models
import SnapshotTesting
import SwiftUI
import Tokens
import UI
import UIKit
import XCTest

/// MATRIX-254: the four Mac display rules on the iOS row, in light and dark.
///
/// - Jumbo emoji: a message of only emoji draws large (MATRIX-137,
///   MATRIX-162).
/// - Spotify titles: a Spotify link that shows its URL shows
///   `Artist · Song` (MATRIX-191).
/// - The own image of the chat's service: an own message draws the user's
///   Slack image of the workspace (MATRIX-165).
/// - The bookmark mark before the time (MATRIX-208).
///
/// The rows are the iOS `TimelineRowContent` that a cell draws, on its
/// non-SDK path (an SDK item cannot be built in a test). Both paths draw
/// through the same shared views and read the same row context.
///
/// The references hold for one simulator runtime and device
/// (`SnapshotRuntime`, in `ThreadSnapshotTests.swift`). Another runtime, as
/// on CI, skips these tests. To record again: delete
/// `__Snapshots__/DisplayParitySnapshotTests`, run the tests one time (they
/// record and fail), then run them again.
@MainActor
final class DisplayParitySnapshotTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(SnapshotRuntime.matchesReferences, SnapshotRuntime.skipReason)
    }

    // MARK: Jumbo emoji

    func testJumboEmojiLight() {
        assertSnapshot(of: DisplayParityRows.row(DisplayParityEvent(body: "👍🎉🚀")), as: image(.light), named: "light")
    }

    func testJumboEmojiDark() {
        assertSnapshot(of: DisplayParityRows.row(DisplayParityEvent(body: "👍🎉🚀")), as: image(.dark), named: "dark")
    }

    /// Text beside the emoji keeps the body size.
    func testEmojiWithTextIsBodySize() {
        assertSnapshot(of: DisplayParityRows.row(DisplayParityEvent(body: "ship it 🚀")), as: image(.light), named: "light")
    }

    // MARK: Spotify title

    func testSpotifyTitleLight() throws {
        try assertSnapshot(of: spotifyBody(titled: true), as: image(.light), named: "light")
    }

    func testSpotifyTitleDark() throws {
        try assertSnapshot(of: spotifyBody(titled: true), as: image(.dark), named: "dark")
    }

    /// Before the title is known, the link shows its URL.
    func testSpotifyLinkWithoutTitle() throws {
        try assertSnapshot(of: spotifyBody(titled: false), as: image(.light), named: "light")
    }

    // MARK: Own image of the chat's service

    func testOwnServiceImageLight() {
        assertSnapshot(of: ownServiceRow(), as: image(.light), named: "light")
    }

    func testOwnServiceImageDark() {
        assertSnapshot(of: ownServiceRow(), as: image(.dark), named: "dark")
    }

    // MARK: Bookmark mark

    func testBookmarkMarkLight() {
        assertSnapshot(of: bookmarkedRow(), as: image(.light), named: "light")
    }

    func testBookmarkMarkDark() {
        assertSnapshot(of: bookmarkedRow(), as: image(.dark), named: "dark")
    }

    // MARK: - Views

    private func spotifyBody(titled: Bool) throws -> some View {
        let titles = MusicLinkTitleStore()
        if titled {
            try titles.remember(
                MusicLinkTitle(artist: "Rick Astley", name: "Never Gonna Give You Up"),
                for: XCTUnwrap(MusicLink.classify(DisplayParityRows.spotifyLink))
            )
        }
        return TimelineFormattedText(
            text: DisplayParityRows.spotifyLink,
            html: DisplayParityRows.spotifyHTML,
            imageLoader: nil,
            musicLinkTitles: titles
        )
        .environment(\.timelineTypography, TimelineTypography(base: 15))
        .font(.system(size: 15))
        .padding(8)
        .frame(width: 390, alignment: .leading)
        .background(Color(.systemBackground))
    }

    private func ownServiceRow() -> some View {
        DisplayParityRows.row(
            DisplayParityEvent(body: "On my way.", isOwn: true),
            ownServiceAvatarUrl: DisplayParityRows.serviceUrl
        )
    }

    private func bookmarkedRow() -> some View {
        DisplayParityRows.row(DisplayParityEvent(body: "The deploy is green again."), isBookmarked: true)
    }

    /// A fixed light or dark appearance, so the image does not follow the
    /// simulator's.
    private func image<Content: View>(_ style: UIUserInterfaceStyle) -> Snapshotting<Content, UIImage> {
        .image(layout: .sizeThatFits, traits: UITraitCollection(userInterfaceStyle: style))
    }
}

/// MATRIX-254: the row heights of the four display rules. These run on any
/// runtime, as on CI: a height compares with a height of the same run.
@MainActor
final class DisplayParityRowHeightTests: XCTestCase {
    /// A jumbo row is taller than the same row at body size.
    func testJumboRowIsTallerThanBodySizeRow() {
        let jumbo = height(of: DisplayParityRows.row(DisplayParityEvent(body: "👍🎉🚀")))
        let bodySize = height(of: DisplayParityRows.row(DisplayParityEvent(body: "ok 👍🎉🚀")))
        XCTAssertGreaterThan(jumbo, bodySize)
    }

    /// The service image has a fixed size: no row height changes.
    func testServiceImageKeepsRowHeight() {
        let event = DisplayParityEvent(body: "On my way.", isOwn: true)
        let withImage = height(of: DisplayParityRows.row(event, ownServiceAvatarUrl: DisplayParityRows.serviceUrl))
        let withInitials = height(of: DisplayParityRows.row(event))
        XCTAssertEqual(withImage, withInitials)
    }

    /// The mark is an overlay: no row height changes.
    func testBookmarkMarkKeepsRowHeight() {
        let event = DisplayParityEvent(body: "The deploy is green again.")
        XCTAssertEqual(
            height(of: DisplayParityRows.row(event, isBookmarked: true)),
            height(of: DisplayParityRows.row(event))
        )
    }

    private func height(of view: some View) -> CGFloat {
        UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: 390, height: CGFloat.greatestFiniteMagnitude)).height
    }
}

/// The rows the display parity tests draw.
enum DisplayParityRows {
    static let own = "@me:example.org"
    static let serviceUrl = "mxc://example.org/slack-me"
    static let trackId = "4cOdK2wGLETKBW3PvgPWqT"
    static let spotifyLink = "https://open.spotify.com/track/\(trackId)?si=0123456789abcdef"
    static let spotifyHTML = #"<p><a href="\#(spotifyLink)">\#(spotifyLink)</a></p>"#

    @MainActor
    static func row(
        _ event: DisplayParityEvent,
        ownServiceAvatarUrl: String? = nil,
        isBookmarked: Bool = false
    ) -> some View {
        var context = TimelineRowContext(
            timeline: nil,
            imageLoader: SolidImageLoader(urls: [serviceUrl]),
            ownUserId: own,
            showsReadReceipts: false,
            typography: TimelineTypography(base: 15),
            retryPagination: {}
        )
        context.ownServiceAvatarUrl = { ownServiceAvatarUrl }
        context.isBookmarked = { _ in isBookmarked }
        return TimelineRowContent(row: event.row, showsSenderHeader: true, context: context)
            .frame(width: 390)
            .background(Color(.systemBackground))
    }
}

/// Draws one solid purple image for each known URL, from its cache, so an
/// avatar draws without a network.
private struct SolidImageLoader: UI.ImageLoader {
    let urls: Set<String>

    func loadImage(matrixUrl: String, size _: CGSize?) async throws -> Image? {
        cachedImage(matrixUrl: matrixUrl)
    }

    func cachedImage(matrixUrl: String) -> Image? {
        guard urls.contains(matrixUrl) else { return nil }
        let side: CGFloat = 64
        let image = UIGraphicsImageRenderer(size: CGSize(width: side, height: side)).image { context in
            UIColor.systemPurple.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        }
        return Image(uiImage: image)
    }
}

/// A text message with a fixed sender and time.
struct DisplayParityEvent: TimelineTextEvent {
    let body: String
    var isOwn = false

    var formattedBody: String? { nil }
    var media: TimelineMedia? { nil }
    var quotedReply: ComposerReply? { nil }
    var reactionPills: [TimelineReactionPill] { [] }

    var isRemote: Bool { true }
    var sender: String { isOwn ? DisplayParityRows.own : "@ben:example.org" }
    var senderProfileDetails: ProfileDetails {
        .ready(displayName: isOwn ? "Me" : "Ben", displayNameAmbiguous: false, avatarUrl: nil)
    }

    var isEditable: Bool { false }
    var date: Date {
        let components = DateComponents(year: 2026, month: 11, day: 30, hour: 9, minute: 15)
        return Calendar.current.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    var sendState: LocalSendState? { nil }
    var localCreatedAt: UInt64? { nil }
    var userReadReceipts: [String: Receipt] { [:] }
    var canBeRepliedTo: Bool { true }
    var userId: String { sender }
    var displayName: String? { isOwn ? "Me" : "Ben" }
    var avatarUrl: String? { nil }

    var row: TimelineRow {
        .message(
            uniqueId: "$display-parity",
            event: self,
            kind: .text,
            heightFingerprint: TimelineRowHeightFingerprint(
                body: MessageBodyGeometry(variant: "text", text: body),
                senderName: displayName ?? sender,
                reactions: ReactionStripGeometry(pills: [], hasReadReceipts: false)
            )
        )
    }
}
