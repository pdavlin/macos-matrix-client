import AppKit
import Foundation
import Models
import SnapshotTesting
import SwiftUI
import Synchronization
import Testing
import Tokens
@testable import UI

/// MATRIX-339: made-up cards of the kinds a Slack bridge sends.
private enum Cards {
    static let video = LinkPreviewCard(
        url: URL(string: "https://video.example.com/watch?v=fixture") ?? URL(filePath: "/"),
        siteName: "Example Video",
        title: "How the harbor lights are made",
        summary: "A short film about the glass works by the sea.",
        image: LinkPreviewImage(source: .plain(mxc: "mxc://example.com/video"), width: 1280, height: 720)
    )

    static let news = LinkPreviewCard(
        url: URL(string: "https://news.example.com/story") ?? URL(filePath: "/"),
        siteName: "Example News",
        title: "The city opens its new library on the river",
        summary: "Four floors, a roof garden and a reading room that stays open late.",
        image: nil
    )

    static let guide = LinkPreviewCard(
        url: URL(string: "https://www.example.org/guide") ?? URL(filePath: "/"),
        siteName: nil,
        title: "A field guide to tide pools",
        summary: nil,
        image: LinkPreviewImage(source: .plain(mxc: "mxc://example.com/guide"), width: nil, height: nil)
    )

    static let longTitle = LinkPreviewCard(
        url: URL(string: "https://blog.example.com/2026/12/notes") ?? URL(filePath: "/"),
        siteName: "Example Blog",
        title: "Notes from a year of building a small boat in a garage, with every mistake and every fix that came after it, in order",
        summary: "The hull, the keel, the mast and the sail, and the long winter of sanding between them. "
            + "Also the tools that were worth the money, and the ones that were not, with a list at the end.",
        image: nil
    )
}

/// Gives a drawn image from the cache, so a snapshot shows the image with no
/// load. `cached: false` gives no image, as before a load.
private struct FakeLinkPreviewImageLoader: LinkPreviewImageLoader {
    var cached = true

    /// The image fills its box with no scale, and the crop moves it by whole
    /// points, so each pixel of the bitmap is one pixel of the 2x snapshot.
    /// A scaled image blends the pixels at each edge of the picture. On one
    /// Mac that blend changed by up to 3 of 255 from the references within an
    /// hour, with no change to the code. `.interpolation(.none)` keeps the
    /// edges hard if the box size changes.
    func cachedLinkPreviewImage(_: LinkPreviewImage) -> Image? {
        cached ? Image(decorative: Self.image, scale: Self.scale).interpolation(.none) : nil
    }

    func loadLinkPreviewImage(_: LinkPreviewImage) async throws -> Image {
        throw LinkPreviewImageLoadFailure.transient
    }

    /// The scale of the snapshots (`ScaledImageSnapshotting.referenceScale`).
    static let scale: CGFloat = 2

    /// The width of the image box: the card's maximum width less its padding
    /// and its accent bar, 380 pt.
    static let boxWidth = LinkPreviewToken.maxWidth - 2 * LinkPreviewToken.padding - LinkPreviewToken.accentBarWidth

    /// 380 by 214 pt: the two cards of the snapshots have a box of 380 by
    /// 200 pt (`imageMaxHeight`), so the box shows the image at its own size
    /// and crops 7 pt at the top and at the bottom.
    static let size = CGSize(width: boxWidth, height: LinkPreviewToken.imageMaxHeight + 14)

    /// A picture of a sky, a sea and a sun, drawn one time into an sRGB
    /// bitmap at 2x with no antialiasing. An `NSImage` with a drawing handler
    /// draws again at each use, at the scale and in the color space of the
    /// main screen, which puts the screen back in the snapshot.
    static let image: CGImage = {
        let width = Int(size.width * scale)
        let height = Int(size.height * scale)
        guard
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )
        else {
            preconditionFailure("Could not make an sRGB bitmap of \(width) by \(height) pixels")
        }
        context.setShouldAntialias(false)
        context.setFillColor(red: 0.55, green: 0.75, blue: 0.95, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.setFillColor(red: 0.10, green: 0.35, blue: 0.60, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: 172))
        context.setFillColor(red: 0.98, green: 0.80, blue: 0.30, alpha: 1)
        context.fillEllipse(in: CGRect(x: 494, y: 214, width: 100, height: 100))
        guard let image = context.makeImage() else {
            preconditionFailure("Could not make an image from the sRGB bitmap")
        }
        return image
    }()
}

/// MATRIX-339: the Mac link preview cards, under a message body as the
/// timeline draws them, in a column wider than the card's maximum width.
///
/// Snapshot references render at a fixed 2x through `.scaledImage` (S-26).
@MainActor
@Suite("Link preview card snapshots")
struct LinkPreviewCardSnapshotTests {
    /// Wider than `LinkPreviewToken.maxWidth`, so the snapshots show that a
    /// card does not stretch over the column.
    static let columnWidth: CGFloat = 520

    private func stack(
        _ cards: [LinkPreviewCard],
        appearance: NSAppearance.Name,
        failures: LinkPreviewFailedImages = LinkPreviewFailedImages()
    ) -> NSHostingController<AnyView> {
        let controller = NSHostingController(
            rootView: AnyView(
                VStack(alignment: .leading, spacing: 10) {
                    Text("Have a look: https://example.com")
                        .font(.system(size: CGFloat(TypographyToken.defaultBaseFontSize)))
                    LinkPreviewCardStack(cards: cards, imageLoader: FakeLinkPreviewImageLoader(), failures: failures)
                }
                .frame(width: Self.columnWidth, alignment: .leading)
                .padding(8)
                .background(Color(NSColor.controlBackgroundColor))
            )
        )
        controller.view.appearance = NSAppearance(named: appearance)
        controller.view.frame.size = controller.view.fittingSize
        return controller
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func cardWithImageLight() {
        assertSnapshot(of: stack([Cards.video], appearance: .aqua), as: .scaledImage(precision: 0.9995))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func cardWithImageDark() {
        assertSnapshot(of: stack([Cards.video], appearance: .darkAqua), as: .scaledImage(precision: 0.9995))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func cardWithNoImageLight() {
        assertSnapshot(of: stack([Cards.news], appearance: .aqua), as: .scaledImage(precision: 0.9995))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func cardWithNoImageDark() {
        assertSnapshot(of: stack([Cards.news], appearance: .darkAqua), as: .scaledImage(precision: 0.9995))
    }

    /// The title stops at two lines and the description at three.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func cardWithLongTitle() {
        assertSnapshot(of: stack([Cards.longTitle], appearance: .aqua), as: .scaledImage(precision: 0.9995))
    }

    /// Two cards, the second with an image of no known size: the box is the
    /// largest height, cropped.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func twoCardsLight() {
        assertSnapshot(of: stack([Cards.news, Cards.guide], appearance: .aqua), as: .scaledImage(precision: 0.9995))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func twoCardsDark() {
        assertSnapshot(of: stack([Cards.news, Cards.guide], appearance: .darkAqua), as: .scaledImage(precision: 0.9995))
    }
}

/// MATRIX-339: the card height on the Mac is a function of the card, the
/// width, the text size and the failed images, never of the loaded pixels.
@MainActor
@Suite("Link preview card height", .serialized)
struct LinkPreviewCardHeightTests {
    private let measurer = OffscreenRowMeasurer()

    init() {
        _ = NSApplication.shared
    }

    private func size(
        _ cards: [LinkPreviewCard],
        loader: FakeLinkPreviewImageLoader?,
        failures: LinkPreviewFailedImages = LinkPreviewFailedImages(),
        width: CGFloat = 520
    ) -> CGSize {
        let view = LinkPreviewCardStack(cards: cards, imageLoader: loader, failures: failures)
            .environment(\.timelineTypography, .default)
        return measurer.size(of: view, in: CGSize(width: width, height: .greatestFiniteMagnitude))
    }

    @Test("A cached image and a pending image give the same height")
    func imageArrivalKeepsHeight() {
        let pending = size([Cards.video], loader: FakeLinkPreviewImageLoader(cached: false))
        let loaded = size([Cards.video], loader: FakeLinkPreviewImageLoader(cached: true))
        let noLoader = size([Cards.video], loader: nil)
        #expect(pending.height == loaded.height)
        #expect(noLoader.height == loaded.height)
    }

    @Test("A failed image takes its box away")
    func failedImageRemovesBox() throws {
        let failures = LinkPreviewFailedImages()
        let withBox = size([Cards.video], loader: nil, failures: failures)
        let image = try #require(Cards.video.image)
        failures.markFailed(image.key)
        let withoutBox = size([Cards.video], loader: nil, failures: failures)
        let noImage = LinkPreviewCard(
            url: Cards.video.url,
            siteName: Cards.video.siteName,
            title: Cards.video.title,
            summary: Cards.video.summary,
            image: nil
        )
        #expect(withoutBox.height < withBox.height)
        #expect(withoutBox.height == size([noImage], loader: nil).height)
    }

    @Test("A card is no wider than its maximum width")
    func cardKeepsMaximumWidth() {
        #expect(size([Cards.video], loader: nil, width: 900).width <= LinkPreviewToken.maxWidth)
        #expect(size([Cards.news], loader: nil, width: 900).width <= LinkPreviewToken.maxWidth)
    }

    @Test("No cards measure as nothing")
    func noCardsHaveNoHeight() {
        #expect(size([], loader: nil).height == 0)
    }
}

/// MATRIX-339: the Mac's failed image set follows the MATRIX-338 rule.
@MainActor
@Suite("Link preview failed images")
struct LinkPreviewFailedImagesTests {
    @Test("Only a permanent failure marks the image, and posts once")
    func onlyPermanentFailuresMark() {
        let failures = LinkPreviewFailedImages()
        let posted = PostLog()
        let observer = NotificationCenter.default.addObserver(
            forName: LinkPreviewFailedImages.didFail,
            object: failures,
            queue: nil
        ) { notification in
            if let key = notification.userInfo?[LinkPreviewFailedImages.keyKey] as? String {
                posted.keys.withLock { $0.append(key) }
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        let transient: [any Error] = [
            LinkPreviewImageLoadFailure.transient,
            URLError(.notConnectedToInternet),
            URLError(.timedOut),
            CancellationError(),
        ]
        for (index, error) in transient.enumerated() {
            failures.record(error, for: "transient\(index)")
            #expect(!failures.hasFailed("transient\(index)"))
        }
        let permanent: [any Error] = [
            LinkPreviewImageLoadFailure.refusedSource,
            LinkPreviewImageLoadFailure.homeserverFailure(errcode: "M_NOT_FOUND"),
            LinkPreviewImageLoadFailure.homeserverFailure(errcode: "M_FORBIDDEN"),
            LinkPreviewImageLoadFailure.homeserverFailure(errcode: "M_TOO_LARGE"),
            LinkPreviewImageLoadFailure.undecodable,
        ]
        for (index, error) in permanent.enumerated() {
            failures.record(error, for: "permanent\(index)")
            #expect(failures.hasFailed("permanent\(index)"))
        }
        // A second failure of a marked image posts nothing.
        failures.record(LinkPreviewImageLoadFailure.undecodable, for: "permanent0")
        // A rate limit is transient.
        failures.record(LinkPreviewImageLoadFailure.homeserverFailure(errcode: "M_LIMIT_EXCEEDED"), for: "limited")
        #expect(!failures.hasFailed("limited"))

        #expect(posted.keys.withLock { $0 } == (0 ..< permanent.count).map { "permanent\($0)" })
    }

    @Test("A row is measured again only for the cards that show a failed image")
    func rowPredicate() throws {
        let keys: Set<String> = try [#require(Cards.video.image).key]
        #expect(LinkPreviewFailedImages.cards([Cards.news, Cards.video], showAnImageOf: keys))
        #expect(!LinkPreviewFailedImages.cards([Cards.news, Cards.guide], showAnImageOf: keys))
        #expect(!LinkPreviewFailedImages.cards([], showAnImageOf: keys))
    }
}

/// The keys of the posts of `didFail`, in order.
private final class PostLog: Sendable {
    let keys = Mutex<[String]>([])
}
