import Foundation

/// A preview that the store keeps for a link (MATRIX-341): the title and
/// the files of the image and the icon, with their pixel sizes.
public struct FetchedLinkPreview: Codable, Equatable, Sendable {
    public struct Picture: Codable, Equatable, Sendable {
        /// The name of the file in the store's `Images` folder.
        public let fileName: String
        public let width: Int
        public let height: Int

        public init(fileName: String, width: Int, height: Int) {
            self.fileName = fileName
            self.width = width
            self.height = height
        }
    }

    public let title: String?
    public let image: Picture?
    /// Only for a preview with no image.
    public let icon: Picture?

    public init(title: String?, image: Picture?, icon: Picture?) {
        self.title = title
        self.image = image
        self.icon = image == nil ? icon : nil
    }

    var fileNames: [String] {
        [image?.fileName, icon?.fileName].compactMap(\.self)
    }

    /// The card of this preview for `url`, the body's link: the site line is
    /// its host, and there is no description (LinkPresentation gives none).
    func card(for url: URL, images: URL) -> LinkPreviewCard {
        func source(_ picture: Picture?) -> LinkPreviewImage? {
            picture.map { LinkPreviewImage(source: .file(images.appending(component: $0.fileName)), width: $0.width, height: $0.height) }
        }
        return LinkPreviewCard(url: url, siteName: nil, title: title, summary: nil, image: source(image), icon: source(icon))
    }
}

public extension TimelineRow {
    /// True if the cards of one of `keys` can change the height of this row
    /// (MATRIX-341): its fingerprint's fetchable links hold one of them. The
    /// Mac table and the iOS collection measure these rows again when the
    /// store posts `FetchedLinkPreviewStore.didChange`.
    func mayShowFetchedLinkPreview(ofAnyOf keys: Set<String>) -> Bool {
        guard let links = heightFingerprint?.fetchableLinks, !links.isEmpty else { return false }
        return links.contains { LinkPreviewLinks.key(for: $0).map(keys.contains) ?? false }
    }
}
