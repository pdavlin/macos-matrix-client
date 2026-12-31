import Core
import Models
import OSLog
import SwiftUI
import Tokens
import UIKit

/// The link preview cards under a message body (MATRIX-338): the previews
/// that the sender bundled in the event, as Slack draws its unfurls, then
/// the previews that the device read for the other links (MATRIX-341,
/// `FetchedLinkPreviewStore`). The cards come from the row's height
/// fingerprint and the store, so the offscreen measurement draws the same
/// cards as the cell. The row reads the fetched previews while it shows
/// (`showsFetchedLinkPreviews`).
///
/// The height of a card is a function of its card value and of
/// `LinkPreviewImageFailures`, never of the loaded pixels: the image box
/// takes its size from the event before the image arrives. Only a failed
/// load changes the height (the box goes), and the container measures the
/// rows of that image again (`TimelineCollectionLinkPreviews.swift`).
struct TimelineLinkPreviews: View {
    /// The bundled cards.
    let cards: [LinkPreviewCard]
    /// The links that get a fetched card (MATRIX-341).
    var fetchableLinks: [URL] = []
    let context: TimelineRowContext
    /// The failed images. Tests pass their own.
    var failures: LinkPreviewImageFailures = .shared
    /// The fetched previews (MATRIX-341).
    var store: FetchedLinkPreviewStore = .shared

    /// The key of a decoded card image in `MatrixClient.imageCache`.
    static func imageCacheKey(_ key: String) -> NSString {
        NSString(string: "\(key)#ios-link-preview")
    }

    /// No cards draw nothing, so a row with no cards keeps its spacing.
    var body: some View {
        let shown = store.cards(adding: fetchableLinks, to: cards)
        if !shown.isEmpty {
            VStack(alignment: .leading, spacing: LinkPreviewToken.cardSpacing) {
                ForEach(Array(shown.enumerated()), id: \.offset) { _, card in
                    TimelineLinkPreviewCard(card: card, loader: context.media, typography: context.typography, failures: failures)
                }
            }
        }
    }
}

/// One card: an opaque rounded rectangle with an accent bar on its leading
/// edge, the image on top, then the site, the title and the description. A
/// tap opens the link through the row's `openURL`, as a tap on a body link
/// does. A long press opens the row's menu.
struct TimelineLinkPreviewCard: View {
    let card: LinkPreviewCard
    let loader: (any TimelineMediaLoading)?
    let typography: TimelineTypography
    let failures: LinkPreviewImageFailures

    @Environment(\.openURL) private var openURL

    var body: some View {
        Button {
            openURL(card.url)
        } label: {
            content
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.accessibilityLabel)
        .accessibilityAddTraits(.isLink)
    }

    private var showsImage: Bool {
        guard let image = card.image else { return false }
        return !failures.hasFailed(image.key)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: LinkPreviewToken.spacing) {
            if showsImage, let image = card.image {
                LinkPreviewImageBox(image: image, loader: loader, failures: failures)
                    // A recycled cell with another image gets a new box, so
                    // its state does not keep the image of the former row.
                    .id(image.key)
                    .padding(.bottom, LinkPreviewToken.spacing)
            }
            if let site = card.siteLabel {
                HStack(spacing: LinkPreviewToken.iconSpacing) {
                    if let icon = card.icon {
                        LinkPreviewIconBox(icon: icon, loader: loader)
                            .id(icon.key)
                    }
                    Text(site)
                        .font(.system(size: typography.footnote))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            if let title = card.title {
                Text(title)
                    .font(.system(size: typography.base, weight: .semibold))
                    .lineLimit(LinkPreviewToken.titleLineLimit)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let summary = card.summary {
                Text(summary)
                    .font(.system(size: typography.footnote))
                    .lineLimit(LinkPreviewToken.descriptionLineLimit)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(LinkPreviewToken.padding)
        .padding(.leading, LinkPreviewToken.accentBarWidth)
        .frame(maxWidth: LinkPreviewToken.maxWidth, alignment: .leading)
        // A background, not an HStack member: the bar takes the card's
        // height, and a shape in an HStack would take all the height that
        // the measurement offers.
        .background(alignment: .leading) {
            Rectangle()
                .fill(Color.accentColor.opacity(LinkPreviewToken.accentBarOpacity))
                .frame(width: LinkPreviewToken.accentBarWidth)
        }
        .background(Color(.secondarySystemBackground))
        .clipShape(RoundedRectangle(cornerRadius: LinkPreviewToken.cornerRadius))
        .contentShape(RoundedRectangle(cornerRadius: LinkPreviewToken.cornerRadius))
    }
}

/// The image box of a card: the size from `LinkPreviewImage.boxHeight`,
/// filled by the image when it arrives, cropped.
private struct LinkPreviewImageBox: View {
    let image: LinkPreviewImage
    let loader: (any TimelineMediaLoading)?
    let failures: LinkPreviewImageFailures

    @State private var loaded: UIImage?

    init(image: LinkPreviewImage, loader: (any TimelineMediaLoading)?, failures: LinkPreviewImageFailures) {
        self.image = image
        self.loader = loader
        self.failures = failures
        // A recycled cell, and a measured row, show a decoded image at once.
        _loaded = State(initialValue: MatrixClient.imageCache.object(forKey: TimelineLinkPreviews.imageCacheKey(image.key)))
    }

    var body: some View {
        LinkPreviewImageLayout(image: image) {
            Rectangle()
                .fill(Color(.tertiarySystemFill))
                .overlay {
                    if let loaded {
                        Image(uiImage: loaded)
                            .resizable()
                            .scaledToFill()
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: LinkPreviewToken.cornerRadius))
        }
        .task(id: image.key, priority: .utility) {
            await load()
        }
    }

    private func load() async {
        guard loaded == nil, let loader else { return }
        let cacheKey = TimelineLinkPreviews.imageCacheKey(image.key)
        if let cached = MatrixClient.imageCache.object(forKey: cacheKey) {
            loaded = cached
            return
        }
        do {
            let data = try await loader.linkPreviewImageData(for: image)
            let decoded = try await MediaThumbnailDecoder.decode(data)
            MatrixClient.setCachedImage(decoded, forKey: cacheKey)
            loaded = decoded
        } catch {
            if error is CancellationError || AnalyticsUploader.isCancel(error) { return }
            Logger.mediaIOS.error("failed to load link preview image: \(error)")
            failures.record(error, for: image.key)
        }
    }
}

/// The icon of a fetched card's site line (MATRIX-341): a square of
/// `LinkPreviewToken.iconSize`, filled by the icon when it arrives. A failed
/// load keeps the square, so the height never changes.
private struct LinkPreviewIconBox: View {
    let icon: LinkPreviewImage
    let loader: (any TimelineMediaLoading)?

    @State private var loaded: UIImage?

    init(icon: LinkPreviewImage, loader: (any TimelineMediaLoading)?) {
        self.icon = icon
        self.loader = loader
        _loaded = State(initialValue: MatrixClient.imageCache.object(forKey: TimelineLinkPreviews.imageCacheKey(icon.key)))
    }

    var body: some View {
        Rectangle()
            .fill(Color(.tertiarySystemFill))
            .overlay {
                if let loaded {
                    Image(uiImage: loaded)
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(width: LinkPreviewToken.iconSize, height: LinkPreviewToken.iconSize)
            .clipShape(RoundedRectangle(cornerRadius: LinkPreviewToken.iconCornerRadius))
            .task(id: icon.key, priority: .utility) {
                guard loaded == nil, let loader else { return }
                let cacheKey = TimelineLinkPreviews.imageCacheKey(icon.key)
                guard let data = try? await loader.linkPreviewImageData(for: icon),
                      let decoded = try? await MediaThumbnailDecoder.decode(data)
                else { return }
                MatrixClient.setCachedImage(decoded, forKey: cacheKey)
                loaded = decoded
            }
    }
}

/// Sizes its content to the card's width and the image's box height.
private struct LinkPreviewImageLayout: Layout {
    let image: LinkPreviewImage

    func sizeThatFits(proposal: ProposedViewSize, subviews _: Subviews, cache _: inout ()) -> CGSize {
        let proposed = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? LinkPreviewToken.maxWidth
        let width = min(proposed, LinkPreviewToken.maxWidth)
        return CGSize(width: width, height: image.boxHeight(
            forWidth: width,
            minHeight: LinkPreviewToken.imageMinHeight,
            maxHeight: LinkPreviewToken.imageMaxHeight
        ))
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        for subview in subviews {
            subview.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }
}

/// The link preview images that failed to load for good (MATRIX-338). A card
/// draws no image box for them. The measurement and the cell read this one
/// set, so they agree on the height; a new failure posts `didFail`, and the
/// container measures the rows of that image again.
///
/// Only a permanent failure goes in (`LinkPreviewImageLoadFailure`, and data
/// that is not an image). It lives as long as the process, so the height
/// does not change twice. A transient failure (no network, a timeout, a
/// server error) keeps the box and its placeholder, and the cell loads again
/// when it next appears.
@MainActor @Observable
final class LinkPreviewImageFailures {
    static let shared = LinkPreviewImageFailures()

    /// Posted on the main thread when an image fails.
    /// `userInfo[keyKey]` holds the image key (`LinkPreviewImage.key`).
    nonisolated static let didFail = Notification.Name("MactrixLinkPreviewImageDidFail")
    nonisolated static let keyKey = "key"

    private(set) var failedKeys: Set<String> = []

    func hasFailed(_ key: String) -> Bool {
        failedKeys.contains(key)
    }

    /// Records a failed load of the image `key`: marks it failed if the
    /// failure is permanent, and does nothing else for a transient one.
    func record(_ error: any Error, for key: String) {
        let isPermanent = LinkPreviewImageLoadFailure.isPermanent(error) || error is MediaThumbnailDecoder.DecodeError
        guard isPermanent else { return }
        markFailed(key)
    }

    func markFailed(_ key: String) {
        guard failedKeys.insert(key).inserted else { return }
        NotificationCenter.default.post(name: Self.didFail, object: self, userInfo: [Self.keyKey: key])
    }
}
