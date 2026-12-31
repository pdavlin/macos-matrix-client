import Core
@testable import MactrixiOS
import Models
import SwiftUI
import Tokens
import UIKit
import XCTest

/// MATRIX-341: the cards of fetched previews under a message, in the same
/// card as the bundled ones: with an image, with an icon only, and with a
/// title only.
///
/// The row is the iOS `TimelineRowContent` that a cell draws, on its non-SDK
/// path. The links come from the body, through the row's height
/// fingerprint, and the cards from the app's store, which the test fills
/// with no read. The pictures are flat sRGB bitmaps in the decoded-image
/// cache, so a resample of the box draws the same pixels.
@MainActor
final class FetchedLinkPreviewSnapshotTests: SnapshotTestCase {
    private static let videoURL = "https://video.example.com/watch?v=fixture"
    private static let shopURL = "https://www.shop.example.org/item/42"
    private static let notesURL = "https://notes.example.net/2026/12/31"

    private let directory = FileManager.default.temporaryDirectory.appending(component: "FetchedLinkPreviewSnapshotTests")

    override func setUp() async throws {
        try await super.setUp()
        let store = FetchedLinkPreviewStore.shared
        store.configure(directory: directory, fetcher: nil)
        try store.remember(
            FetchedLinkPreview(
                title: "How the harbor lights are made",
                image: FetchedLinkPreview.Picture(fileName: "harbor.jpg", width: 1200, height: 600),
                icon: nil
            ),
            for: XCTUnwrap(URL(string: Self.videoURL))
        )
        try store.remember(
            FetchedLinkPreview(
                title: "A small brass lamp for a reading desk",
                image: nil,
                icon: FetchedLinkPreview.Picture(fileName: "shop.png", width: 128, height: 128)
            ),
            for: XCTUnwrap(URL(string: Self.shopURL))
        )
        try store.remember(
            FetchedLinkPreview(title: "Notes from the last day of the year", image: nil, icon: nil),
            for: XCTUnwrap(URL(string: Self.notesURL))
        )
        let images = directory.appending(component: "Images")
        MatrixClient.setCachedImage(
            Self.flat(red: 0.55, green: 0.75, blue: 0.95, side: 400),
            forKey: TimelineLinkPreviews.imageCacheKey(images.appending(component: "harbor.jpg").path(percentEncoded: false))
        )
        MatrixClient.setCachedImage(
            Self.flat(red: 0.85, green: 0.30, blue: 0.20, side: 32),
            forKey: TimelineLinkPreviews.imageCacheKey(images.appending(component: "shop.png").path(percentEncoded: false))
        )
    }

    override func tearDown() async throws {
        FetchedLinkPreviewStore.shared.configure(directory: nil, fetcher: nil)
        try await super.tearDown()
    }

    func testFetchedCardWithImageLight() {
        assertPicture(of: row("Have a look: \(Self.videoURL)"), .light)
    }

    func testFetchedCardWithImageDark() {
        assertPicture(of: row("Have a look: \(Self.videoURL)"), .dark)
    }

    func testFetchedCardWithIconOnly() {
        assertPicture(of: row("For the desk: \(Self.shopURL)"), .light)
    }

    func testFetchedCardWithTitleOnly() {
        assertPicture(of: row("Notes: \(Self.notesURL)"), .light)
    }

    // MARK: - Views

    private func row(_ body: String) -> some View {
        TimelineRowContent(
            row: FetchedLinkEvent(body: body).row,
            showsSenderHeader: true,
            context: TimelineRowContext(
                timeline: nil,
                imageLoader: nil,
                ownUserId: "@me:example.org",
                showsReadReceipts: false,
                typography: TimelineTypography(base: 15),
                retryPagination: {}
            )
        )
        .frame(width: 390)
        .background(Color(.systemBackground))
    }

    /// One sRGB color in a bitmap at 2x, drawn one time.
    private static func flat(red: CGFloat, green: CGFloat, blue: CGFloat, side: Int) -> UIImage {
        guard
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            preconditionFailure("Could not make an sRGB bitmap")
        }
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        guard let image = context.makeImage() else {
            preconditionFailure("Could not make an image from the sRGB bitmap")
        }
        return UIImage(cgImage: image, scale: 2, orientation: .up)
    }
}

/// A message with a fixed sender, time and body, and no bundled card.
private struct FetchedLinkEvent: TimelineTextEvent {
    let body: String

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
            uniqueId: "$fetchedlinkpreview",
            event: self,
            kind: .text,
            heightFingerprint: TimelineRowHeightFingerprint(
                body: MessageBodyGeometry(variant: "text", text: body),
                senderName: "Ben",
                reactions: ReactionStripGeometry(pills: [], hasReadReceipts: false)
            )
        )
    }
}
