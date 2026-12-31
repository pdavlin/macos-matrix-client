import Core
import Foundation
import ImageIO
import MatrixRustSDK
import Models
import OSLog
import SwiftUI
import UI

/// The image of a link preview card on the Mac (MATRIX-339), from the
/// homeserver only, as on iOS (MATRIX-338). An MXC image comes as a
/// thumbnail at most `linkPreviewThumbnailSize` pixels on a side, and as the
/// file when the homeserver has no thumbnail for it. An encrypted image comes
/// as the file, which the SDK decrypts: the homeserver cannot make a
/// thumbnail of it. The image of a fetched preview (MATRIX-341) is a file
/// in the session caches, read with no request.
extension MatrixClient: @retroactive UI.LinkPreviewImageLoader {
    /// The size the thumbnail asks for. A card is at most
    /// `LinkPreviewToken.maxWidth` (400) points wide, which this covers at
    /// 2x, and Synapse's largest default thumbnail is 800 by 600.
    static let linkPreviewThumbnailSize: UInt64 = 800

    /// The key of a decoded card image in `imageCache`.
    private static func linkPreviewCacheKey(_ image: LinkPreviewImage) -> NSString {
        NSString(string: "\(image.key)#mac-link-preview")
    }

    public func cachedLinkPreviewImage(_ image: LinkPreviewImage) -> Image? {
        Self.imageCache.object(forKey: Self.linkPreviewCacheKey(image)).map { Image(nsImage: $0) }
    }

    public func loadLinkPreviewImage(_ image: LinkPreviewImage) async throws -> Image {
        let data = try await linkPreviewImageData(for: image)
        let cgImage = try await Task.detached(priority: .utility) {
            try Self.decodeLinkPreviewImage(data)
        }.value
        let nsImage = NSImage(cgImage: cgImage, size: CGSize(width: cgImage.width, height: cgImage.height))
        Self.setCachedImage(nsImage, forKey: Self.linkPreviewCacheKey(image))
        return Image(nsImage: nsImage)
    }

    /// The longest side, in pixels, of a decoded card image, as on iOS
    /// (`MediaThumbnailDecoder.maxPixelSize`). A card is at most 400 points
    /// wide, so this covers a 2x screen, and a large encrypted file (which
    /// the app loads whole) stays out of memory at full size.
    nonisolated static let linkPreviewMaxPixelSize = 1200

    /// Decodes `data` into an oriented image whose longest side is at most
    /// `linkPreviewMaxPixelSize` pixels. ImageIO only, as `toOrientedImage`
    /// (MATRIX-79): it downsamples while it decodes. Call it off the main
    /// actor.
    ///
    /// - Throws: `LinkPreviewImageLoadFailure.undecodable` for data that is
    ///   not an image.
    private nonisolated static func decodeLinkPreviewImage(_ data: Data) throws -> CGImage {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: linkPreviewMaxPixelSize,
        ] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
        else {
            throw LinkPreviewImageLoadFailure.undecodable
        }
        return image
    }

    /// The encoded image. A failure is a `LinkPreviewImageLoadFailure`, and
    /// a cancel of the SDK is a `CancellationError`, so the card logs and
    /// records nothing for it.
    private func linkPreviewImageData(for image: LinkPreviewImage) async throws -> Data {
        if let file = image.localFile {
            return try await LinkPreviewImage.readLocalFile(file)
        }
        let source = try image.mediaSource()
        let client = try liveClient()
        do {
            // MATRIX-330: a media load failure is an `app.error`.
            return try await AnalyticsRecorder.reportingMediaFailure {
                if image.isEncrypted {
                    return try await client.getMediaContent(mediaSource: source)
                }
                do {
                    return try await client.getMediaThumbnail(
                        mediaSource: source,
                        width: Self.linkPreviewThumbnailSize,
                        height: Self.linkPreviewThumbnailSize
                    )
                } catch {
                    if AnalyticsUploader.isCancel(error) { throw error }
                    Logger.matrixClient.debug("link preview thumbnail failed, loading the file: \(error)")
                    return try await client.getMediaContent(mediaSource: source)
                }
            }
        } catch {
            if AnalyticsUploader.isCancel(error) { throw CancellationError() }
            throw LinkPreviewImage.loadFailure(for: error)
        }
    }
}
