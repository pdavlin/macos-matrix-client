import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// What a page gave for a link preview (MATRIX-341): its title, its image
/// or its icon. `FetchedLinkPreviewStore` keeps it when it has a title or an
/// image; any other answer is "no metadata".
public struct FetchedLinkMetadata: Equatable, Sendable {
    public let title: String?
    /// The page's image, downsampled (`LinkPreviewPicture.downsampled`).
    public let image: LinkPreviewPicture?
    /// The page's icon, for a page with no image.
    public let icon: LinkPreviewPicture?

    public init(title: String?, image: LinkPreviewPicture?, icon: LinkPreviewPicture?) {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.title = trimmed?.isEmpty == false ? trimmed : nil
        self.image = image
        self.icon = image == nil ? icon : nil
    }

    /// True when a card can show it: a title or an image.
    public var hasPreview: Bool {
        title != nil || image != nil
    }
}

/// Reads the metadata of a web page for a link preview card (MATRIX-341).
/// `Core` gives the LinkPresentation reader. Tests give a fake, so no test
/// makes a request.
public protocol LinkMetadataFetching: Sendable {
    /// The page's metadata. A page with nothing for a card gives a value
    /// with no title and no image.
    ///
    /// - Throws: any error for a read that failed: no network, a timeout,
    ///   a page that did not load. The store keeps a failure 10 minutes.
    @MainActor func metadata(for url: URL) async throws -> FetchedLinkMetadata
}

/// An encoded image of a fetched link preview, downsampled for the disk
/// cache (MATRIX-341).
public struct LinkPreviewPicture: Equatable, Sendable {
    /// The longest side of a saved image, in pixels. A card is at most 400
    /// points wide, which this covers at 3x.
    public static let maxImagePixelSize = 1200
    /// The longest side of a saved icon, in pixels.
    public static let maxIconPixelSize = 128

    public let data: Data
    /// "jpg", or "png" for an image with alpha.
    public let fileExtension: String
    public let pixelWidth: Int
    public let pixelHeight: Int

    public init(data: Data, fileExtension: String, pixelWidth: Int, pixelHeight: Int) {
        self.data = data
        self.fileExtension = fileExtension
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    /// `data` decoded, turned upright, made at most `maxPixelSize` pixels on
    /// its longest side (a smaller image keeps its size), and encoded again:
    /// a JPEG, or a PNG when the image has alpha. ImageIO only, so it runs
    /// off the main actor. Nil for data that is not an image.
    public static func downsampled(_ data: Data, maxPixelSize: Int) -> LinkPreviewPicture? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options),
              image.width > 0, image.height > 0
        else { return nil }
        let hasAlpha = ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
        let type: UTType = hasAlpha ? .png : .jpeg
        let encoded = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(encoded, type.identifier as CFString, 1, nil) else { return nil }
        let properties = hasAlpha ? nil : [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary
        CGImageDestinationAddImage(destination, image, properties)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return LinkPreviewPicture(
            data: encoded as Data,
            fileExtension: hasAlpha ? "png" : "jpg",
            pixelWidth: image.width,
            pixelHeight: image.height
        )
    }
}
