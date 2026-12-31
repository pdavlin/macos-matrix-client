#if os(macOS)
    import AppKit
    import Models
    import Observation
    import OSLog
    import SwiftUI
    import Tokens

    /// Loads the image of a link preview card on the Mac (MATRIX-339). The
    /// app's `MatrixClient` conforms: it loads from the homeserver only, and
    /// keeps the decoded image in its image cache. Main actor, as the client
    /// and the card are.
    @MainActor
    public protocol LinkPreviewImageLoader {
        /// The decoded image, if the cache has it. The card reads it when it
        /// is made, so a measured row and a recycled row show it at once.
        func cachedLinkPreviewImage(_ image: LinkPreviewImage) -> Image?

        /// Loads and decodes the image.
        ///
        /// - Throws: a `LinkPreviewImageLoadFailure` for a failure of the
        ///   load or of the decode, or a `CancellationError` for a cancel.
        func loadLinkPreviewImage(_ image: LinkPreviewImage) async throws -> Image
    }

    /// The link preview cards under a message body on the Mac (MATRIX-339),
    /// as on iOS (MATRIX-338): the previews that the sender bundled in the
    /// event, as Slack draws its unfurls, then the previews that the device
    /// read for the other links (MATRIX-341, `FetchedLinkPreviewStore`). The
    /// cards come from the row's height fingerprint and the store, so the
    /// offscreen measurement draws the same cards as the table row.
    ///
    /// The height of a card is a function of its card value, the width, the
    /// timeline text size and `LinkPreviewFailedImages`, never of the loaded
    /// pixels: the image box takes its size from the event before the image
    /// arrives. Only a permanent failure changes the height (the box goes),
    /// and the timeline measures the rows of that image again.
    public struct LinkPreviewCardStack: View {
        let cards: [LinkPreviewCard]
        let imageLoader: (any LinkPreviewImageLoader)?
        let failures: LinkPreviewFailedImages

        public init(
            cards: [LinkPreviewCard],
            imageLoader: (any LinkPreviewImageLoader)?,
            failures: LinkPreviewFailedImages = .shared
        ) {
            self.cards = cards
            self.imageLoader = imageLoader
            self.failures = failures
        }

        /// No cards draw nothing, so a row with no cards keeps its height.
        public var body: some View {
            if !cards.isEmpty {
                VStack(alignment: .leading, spacing: LinkPreviewToken.cardSpacing) {
                    ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                        LinkPreviewCardView(card: card, imageLoader: imageLoader, failures: failures)
                    }
                }
            }
        }
    }

    /// One card: an opaque rounded rectangle with an accent bar on its
    /// leading edge, the image on top, then the site, the title and the
    /// description. A click opens the link through the row's `openURL`, as a
    /// click on a body link does. A right-click opens the row's menu, which
    /// is on a view around the card.
    struct LinkPreviewCardView: View {
        let card: LinkPreviewCard
        let imageLoader: (any LinkPreviewImageLoader)?
        let failures: LinkPreviewFailedImages

        @Environment(\.openURL) private var openURL
        @Environment(\.timelineTypography) private var typography

        var body: some View {
            Button {
                openURL(card.url)
            } label: {
                content
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help(card.url.absoluteString)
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
                    LinkPreviewImageBox(image: image, imageLoader: imageLoader, failures: failures)
                        // A row view that the table gives another row gets a
                        // new box, so its state does not keep the old image.
                        .id(image.key)
                        .padding(.bottom, LinkPreviewToken.spacing)
                }
                if let site = card.siteLabel {
                    HStack(spacing: LinkPreviewToken.iconSpacing) {
                        if let icon = card.icon {
                            LinkPreviewIconBox(icon: icon, imageLoader: imageLoader)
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
            // Timeline content is opaque (hard rule 2): the timeline's own
            // opaque color with a light tint of the text color, one step off
            // the timeline in light and in dark mode. No system color does
            // this on macOS 26: the window color is the same as the
            // timeline's.
            .background {
                Color(nsColor: .controlBackgroundColor)
                    .overlay(Color.primary.opacity(LinkPreviewToken.macFillTintOpacity))
            }
            .clipShape(RoundedRectangle(cornerRadius: LinkPreviewToken.cornerRadius))
            .contentShape(RoundedRectangle(cornerRadius: LinkPreviewToken.cornerRadius))
        }
    }

    /// The image box of a card: the size from `LinkPreviewImage.boxHeight`,
    /// filled by the image when it arrives, cropped.
    private struct LinkPreviewImageBox: View {
        let image: LinkPreviewImage
        let imageLoader: (any LinkPreviewImageLoader)?
        let failures: LinkPreviewFailedImages

        @State private var loaded: Image?

        init(image: LinkPreviewImage, imageLoader: (any LinkPreviewImageLoader)?, failures: LinkPreviewFailedImages) {
            self.image = image
            self.imageLoader = imageLoader
            self.failures = failures
            // A measured row, and a row view that comes back, show a decoded
            // image at once.
            _loaded = State(initialValue: imageLoader?.cachedLinkPreviewImage(image))
        }

        var body: some View {
            LinkPreviewImageLayout(image: image) {
                Rectangle()
                    .fill(Color(nsColor: .quaternaryLabelColor))
                    .overlay {
                        if let loaded {
                            loaded
                                .resizable()
                                .scaledToFill()
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: LinkPreviewToken.cornerRadius))
            }
            // Runs each time the box appears: a transient failure keeps the
            // box, and the row loads again when it next shows.
            .task(id: image.key, priority: .utility) {
                await load()
            }
        }

        private func load() async {
            guard loaded == nil, let imageLoader else { return }
            if let cached = imageLoader.cachedLinkPreviewImage(image) {
                loaded = cached
                return
            }
            do {
                loaded = try await imageLoader.loadLinkPreviewImage(image)
            } catch {
                if Task.isCancelled || error is CancellationError { return }
                Logger.viewCycle.error("failed to load link preview image: \(error)")
                failures.record(error, for: image.key)
            }
        }
    }

    /// The icon of a fetched card's site line (MATRIX-341): a square of
    /// `LinkPreviewToken.iconSize`, filled by the icon when it arrives. A
    /// failed load keeps the square, so the height never changes.
    private struct LinkPreviewIconBox: View {
        let icon: LinkPreviewImage
        let imageLoader: (any LinkPreviewImageLoader)?

        @State private var loaded: Image?

        init(icon: LinkPreviewImage, imageLoader: (any LinkPreviewImageLoader)?) {
            self.icon = icon
            self.imageLoader = imageLoader
            _loaded = State(initialValue: imageLoader?.cachedLinkPreviewImage(icon))
        }

        var body: some View {
            Rectangle()
                .fill(Color(nsColor: .quaternaryLabelColor))
                .overlay {
                    if let loaded {
                        loaded
                            .resizable()
                            .scaledToFill()
                    }
                }
                .frame(width: LinkPreviewToken.iconSize, height: LinkPreviewToken.iconSize)
                .clipShape(RoundedRectangle(cornerRadius: LinkPreviewToken.iconCornerRadius))
                .task(id: icon.key, priority: .utility) {
                    guard loaded == nil, let imageLoader else { return }
                    loaded = try? await imageLoader.loadLinkPreviewImage(icon)
                }
        }
    }

    /// Sizes its content to the card's inner width and the image's box
    /// height.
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

    /// The link preview images that failed to load for good on the Mac
    /// (MATRIX-339). A card draws no image box for them. The measurement and
    /// the table row read this one set, so they agree on the height; a new
    /// failure posts `didFail`, and the timeline measures the rows of that
    /// image again.
    ///
    /// Only a permanent `LinkPreviewImageLoadFailure` goes in: a refused
    /// source, `M_NOT_FOUND`, `M_FORBIDDEN`, `M_TOO_LARGE`, or data that is
    /// not an image. It lives as long as the process, so the height does not
    /// change twice. A transient failure (no network, a timeout, a server
    /// error) keeps the box and its placeholder.
    @MainActor @Observable
    public final class LinkPreviewFailedImages {
        public static let shared = LinkPreviewFailedImages()

        /// Posted on the main thread when an image fails for good.
        /// `userInfo[keyKey]` holds the image key (`LinkPreviewImage.key`).
        public nonisolated static let didFail = Notification.Name("MactrixMacLinkPreviewImageDidFail")
        public nonisolated static let keyKey = "key"

        public private(set) var failedKeys: Set<String> = []

        public init() {}

        public func hasFailed(_ key: String) -> Bool {
            failedKeys.contains(key)
        }

        /// Records a failed load of the image `key`: marks it failed if the
        /// failure is permanent, and does nothing for any other error.
        public func record(_ error: any Error, for key: String) {
            guard LinkPreviewImageLoadFailure.isPermanent(error) else { return }
            markFailed(key)
        }

        public func markFailed(_ key: String) {
            guard failedKeys.insert(key).inserted else { return }
            NotificationCenter.default.post(name: Self.didFail, object: self, userInfo: [Self.keyKey: key])
        }

        /// True when one of `cards` draws an image of `keys`: the row of the
        /// cards must be measured again.
        public nonisolated static func cards(_ cards: [LinkPreviewCard], showAnImageOf keys: Set<String>) -> Bool {
            cards.contains { card in
                card.image.map { keys.contains($0.key) } ?? false
            }
        }
    }
#endif
