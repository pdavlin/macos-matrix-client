import Core
@testable import MactrixiOS
import Models
import SwiftUI
import Tokens
import UIKit
import XCTest

/// MATRIX-338: the link preview cards under a message, in light and dark: a
/// card with an image, with no image, with a long title, with an encrypted
/// image of no known size, two cards, and a card at the largest timeline
/// text size.
///
/// The row is the iOS `TimelineRowContent` that a cell draws, on its non-SDK
/// path (an SDK item cannot be built in a test). Both paths draw the cards
/// from the row's height fingerprint with the same view. The images are in
/// the decoded-image cache before the row draws, as for a recycled cell.
@MainActor
final class LinkPreviewSnapshotTests: SnapshotTestCase {
    private static let videoURL = URL(string: "https://video.example.com/watch?v=abc") ?? URL(filePath: "/")
    private static let newsURL = URL(string: "https://news.example.com/story") ?? URL(filePath: "/")
    private static let guideURL = URL(string: "https://www.example.org/guide") ?? URL(filePath: "/")

    private static let video = LinkPreviewCard(
        url: videoURL,
        siteName: "Example Video",
        title: "How the harbor lights are made",
        summary: "A short film about the glass works by the sea, and the people who keep the old furnaces going.",
        image: LinkPreviewImage(source: .plain(mxc: "mxc://example.org/snapshot-harbor"), width: 1280, height: 720)
    )

    private static let news = LinkPreviewCard(
        url: newsURL,
        siteName: "Example News",
        title: "The city opens its new library on the river",
        summary: "Four floors, a roof garden and a reading room that stays open late.",
        image: nil
    )

    private static let longTitle = LinkPreviewCard(
        url: newsURL,
        siteName: "Example News",
        title: "The city council votes to open the new library on the river every day of the year, "
            + "with a reading room that stays open late and a roof garden for the summer",
        summary: "Four floors, a roof garden and a reading room that stays open late. The building took six years, "
            + "two architects and one long argument about the color of the doors. It opens on Monday.",
        image: nil
    )

    private static let encrypted = LinkPreviewCard(
        url: guideURL,
        siteName: nil,
        title: "A field guide to tide pools",
        summary: nil,
        image: LinkPreviewImage(
            source: .encrypted(mxc: "mxc://example.org/snapshot-tidepool", mediaSourceJSON: "{}"),
            width: nil,
            height: nil
        )
    )

    override func setUp() async throws {
        try await super.setUp()
        MatrixClient.setCachedImage(Self.picture(size: CGSize(width: 640, height: 360)), forKey: imageKey(Self.video))
        MatrixClient.setCachedImage(Self.picture(size: CGSize(width: 300, height: 300)), forKey: imageKey(Self.encrypted))
    }

    // MARK: Cards

    func testCardWithImageLight() {
        assertPicture(of: row([Self.video]), .light)
    }

    func testCardWithImageDark() {
        assertPicture(of: row([Self.video]), .dark)
    }

    func testCardWithNoImageLight() {
        assertPicture(of: row([Self.news]), .light)
    }

    func testCardWithNoImageDark() {
        assertPicture(of: row([Self.news]), .dark)
    }

    /// The title stops at two lines and the description at three.
    func testCardWithLongTitle() {
        assertPicture(of: row([Self.longTitle]), .light)
    }

    /// No size in the event: the box takes the fixed height, the image is
    /// cropped, and the site line is the host.
    func testCardWithEncryptedImage() {
        assertPicture(of: row([Self.encrypted]), .light)
    }

    func testTwoCardsLight() {
        assertPicture(of: row([Self.news, Self.encrypted]), .light)
    }

    func testTwoCardsDark() {
        assertPicture(of: row([Self.news, Self.encrypted]), .dark)
    }

    /// The card's text follows the timeline text size, as the body does.
    func testCardAtLargestTextSize() {
        let typography = TimelineTypography(base: CGFloat(TypographyToken.maxBaseFontSize))
        assertPicture(of: row([Self.video], typography: typography), .light)
    }

    // MARK: - Views

    private func imageKey(_ card: LinkPreviewCard) -> NSString {
        TimelineLinkPreviews.imageCacheKey(card.image?.key ?? "")
    }

    private func row(_ cards: [LinkPreviewCard], typography: TimelineTypography = TimelineTypography(base: 15)) -> some View {
        let event = LinkPreviewEvent(body: cards.map(\.url.absoluteString).joined(separator: " "), cards: cards)
        return TimelineRowContent(
            row: event.row,
            showsSenderHeader: true,
            context: TimelineRowContext(
                timeline: nil,
                imageLoader: nil,
                ownUserId: "@me:example.org",
                showsReadReceipts: false,
                typography: typography,
                retryPagination: {}
            )
        )
        .frame(width: 390)
        .background(Color(.systemBackground))
    }

    /// A sky over a sea, at `size` pixels.
    private static func picture(size: CGSize) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.systemIndigo.setFill()
            context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height * 0.6))
            UIColor.systemTeal.setFill()
            context.fill(CGRect(x: 0, y: size.height * 0.6, width: size.width, height: size.height * 0.4))
            UIColor.systemYellow.setFill()
            let sun = size.width * 0.2
            context.cgContext.fillEllipse(in: CGRect(x: size.width * 0.4, y: size.height * 0.3, width: sun, height: sun))
        }
    }
}

/// A message with fixed sender, time, body and cards.
private struct LinkPreviewEvent: TimelineTextEvent {
    let body: String
    let cards: [LinkPreviewCard]

    var formattedBody: String? { nil }
    var media: TimelineMedia? { nil }
    var quotedReply: ComposerReply? { nil }
    var reactionPills: [TimelineReactionPill] { [] }

    var isRemote: Bool { true }
    var sender: String { "@ben:example.org" }
    var senderProfileDetails: ProfileDetails { .ready(displayName: "Ben", displayNameAmbiguous: false, avatarUrl: nil) }
    var isOwn: Bool { false }
    var isEditable: Bool { false }
    var date: Date {
        let components = DateComponents(year: 2026, month: 12, day: 31, hour: 9, minute: 15)
        return Calendar.current.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    var sendState: LocalSendState? { nil }
    var localCreatedAt: UInt64? { nil }
    var userReadReceipts: [String: Receipt] { [:] }
    var canBeRepliedTo: Bool { true }
    var userId: String { "@ben:example.org" }
    var displayName: String? { "Ben" }
    var avatarUrl: String? { nil }

    var row: TimelineRow {
        .message(
            uniqueId: "$linkpreview",
            event: self,
            kind: .text,
            heightFingerprint: TimelineRowHeightFingerprint(
                body: MessageBodyGeometry(variant: "text", text: body),
                senderName: "Ben",
                reactions: ReactionStripGeometry(pills: [], hasReadReceipts: false),
                linkPreviews: cards
            )
        )
    }
}
