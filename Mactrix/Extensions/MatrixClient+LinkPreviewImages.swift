import Core
import Foundation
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
/// thumbnail of it.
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
        let nsImage: NSImage
        do {
            nsImage = try data.toOrientedImage()
        } catch {
            throw LinkPreviewImageLoadFailure.undecodable
        }
        Self.setCachedImage(nsImage, forKey: Self.linkPreviewCacheKey(image))
        return Image(nsImage: nsImage)
    }

    /// The encoded image. A failure is a `LinkPreviewImageLoadFailure`, and
    /// a cancel stays the cancel error.
    private func linkPreviewImageData(for image: LinkPreviewImage) async throws -> Data {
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
            if AnalyticsUploader.isCancel(error) { throw error }
            throw LinkPreviewImage.loadFailure(for: error)
        }
    }
}
