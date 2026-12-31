import AppKit
import Foundation
import Models
import SnapshotTesting
import SwiftUI
import Testing
import Tokens
@testable import UI

/// MATRIX-341: made-up previews of the kinds that LinkPresentation gives, as
/// the store makes them into cards.
@MainActor
private enum FetchedCards {
    static let videoURL = URL(string: "https://video.example.com/watch?v=fixture") ?? URL(filePath: "/")
    static let shopURL = URL(string: "https://www.shop.example.org/item/42") ?? URL(filePath: "/")
    static let notesURL = URL(string: "https://notes.example.net/2026/12/31") ?? URL(filePath: "/")

    static var image: LinkPreviewCard { cards()[0] }
    static var icon: LinkPreviewCard { cards()[1] }
    static var title: LinkPreviewCard { cards()[2] }

    /// The store's cards for the three links, in this order, from a folder
    /// of its own.
    static func cards() -> [LinkPreviewCard] {
        let store = FetchedLinkPreviewStore(defaults: UserDefaults(suiteName: "FetchedLinkPreviewSnapshotTests") ?? .standard)
        let directory = FileManager.default.temporaryDirectory.appending(component: "FetchedLinkPreviewSnapshotTests")
        store.configure(directory: directory, fetcher: nil)
        store.remember(
            FetchedLinkPreview(
                title: "How the harbor lights are made",
                image: FetchedLinkPreview.Picture(fileName: "harbor.jpg", width: 1200, height: 600),
                icon: nil
            ),
            for: videoURL
        )
        store.remember(
            FetchedLinkPreview(
                title: "A small brass lamp for a reading desk",
                image: nil,
                icon: FetchedLinkPreview.Picture(fileName: "shop.png", width: 128, height: 128)
            ),
            for: shopURL
        )
        store.remember(FetchedLinkPreview(title: "Notes from the last day of the year", image: nil, icon: nil), for: notesURL)
        return store.cards(adding: [videoURL, shopURL, notesURL], to: [])
    }
}

/// Gives fixed sRGB bitmaps from the cache: the image fills its box with no
/// scale (380 by 190 pt at 2x), and the icon fills its 16 pt square.
private struct FixedImageLoader: LinkPreviewImageLoader {
    func cachedLinkPreviewImage(_ image: LinkPreviewImage) -> Image? {
        let bitmap = image.key.hasSuffix(".png") ? Self.icon : Self.image
        return Image(decorative: bitmap, scale: 2).interpolation(.none)
    }

    func loadLinkPreviewImage(_: LinkPreviewImage) async throws -> Image {
        throw LinkPreviewImageLoadFailure.transient
    }

    static let image = bitmap(width: 760, height: 380) { context in
        context.setFillColor(red: 0.55, green: 0.75, blue: 0.95, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 760, height: 380))
        context.setFillColor(red: 0.10, green: 0.35, blue: 0.60, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 760, height: 150))
        context.setFillColor(red: 0.98, green: 0.80, blue: 0.30, alpha: 1)
        context.fill(CGRect(x: 500, y: 200, width: 100, height: 100))
    }

    static let icon = bitmap(width: 32, height: 32) { context in
        context.setFillColor(red: 0.85, green: 0.30, blue: 0.20, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 8, y: 8, width: 16, height: 16))
    }

    /// Drawn one time into an sRGB bitmap with no antialiasing, so the screen
    /// is not in the snapshot.
    private static func bitmap(width: Int, height: Int, draw: (CGContext) -> Void) -> CGImage {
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
        draw(context)
        guard let image = context.makeImage() else {
            preconditionFailure("Could not make an image from the sRGB bitmap")
        }
        return image
    }
}

/// MATRIX-341: the Mac cards of fetched previews look like the bundled
/// cards: with an image, with an icon only, and with a title only.
///
/// Snapshot references render at a fixed 2x through `.scaledImage` (S-26).
@MainActor
@Suite("Fetched link preview snapshots")
struct FetchedLinkPreviewSnapshotTests {
    private func stack(_ cards: [LinkPreviewCard], appearance: NSAppearance.Name) -> NSHostingController<AnyView> {
        let controller = NSHostingController(
            rootView: AnyView(
                VStack(alignment: .leading, spacing: 10) {
                    Text("Have a look: https://example.com")
                        .font(.system(size: CGFloat(TypographyToken.defaultBaseFontSize)))
                    LinkPreviewCardStack(cards: cards, imageLoader: FixedImageLoader(), failures: LinkPreviewFailedImages())
                }
                .frame(width: 520, alignment: .leading)
                .padding(8)
                .background(Color(NSColor.controlBackgroundColor))
            )
        )
        controller.view.appearance = NSAppearance(named: appearance)
        controller.view.frame.size = controller.view.fittingSize
        return controller
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func fetchedCardWithImageLight() {
        assertSnapshot(of: stack([FetchedCards.image], appearance: .aqua), as: .scaledImage(precision: 0.9995))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func fetchedCardWithImageDark() {
        assertSnapshot(of: stack([FetchedCards.image], appearance: .darkAqua), as: .scaledImage(precision: 0.9995))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func fetchedCardWithIconOnly() {
        assertSnapshot(of: stack([FetchedCards.icon], appearance: .aqua), as: .scaledImage(precision: 0.9995))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func fetchedCardWithTitleOnly() {
        assertSnapshot(of: stack([FetchedCards.title], appearance: .aqua), as: .scaledImage(precision: 0.9995))
    }
}

/// MATRIX-341: a fetched card's height is final when the preview arrives.
@MainActor
@Suite("Fetched link preview height", .serialized)
struct FetchedLinkPreviewHeightTests {
    private let measurer = OffscreenRowMeasurer()

    init() {
        _ = NSApplication.shared
    }

    private func height(_ card: LinkPreviewCard, loader: (any LinkPreviewImageLoader)?) -> CGFloat {
        let view = LinkPreviewCardStack(cards: [card], imageLoader: loader, failures: LinkPreviewFailedImages())
            .environment(\.timelineTypography, .default)
        return measurer.size(of: view, in: CGSize(width: CGFloat(520), height: CGFloat.greatestFiniteMagnitude)).height
    }

    @Test("A loaded image and a loaded icon give the same height as none")
    func arrivalsKeepTheHeight() {
        let image = FetchedCards.image
        let icon = FetchedCards.icon
        #expect(height(image, loader: nil) == height(image, loader: FixedImageLoader()))
        #expect(height(icon, loader: nil) == height(icon, loader: FixedImageLoader()))
    }

    @Test("The image box takes the saved image's shape")
    func theImageBoxTakesTheSavedShape() {
        let image = FetchedCards.image
        let withImage = height(image, loader: nil)
        let titleOnly = LinkPreviewCard(url: image.url, siteName: nil, title: image.title, summary: nil, image: nil)
        // 380 pt wide at 2:1, plus the space under the box.
        #expect(withImage - height(titleOnly, loader: nil) == 190 + 2 * LinkPreviewToken.spacing)
    }
}
