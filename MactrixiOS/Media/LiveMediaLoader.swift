import Core
import Foundation
import MatrixRustSDK
import Models
import OSLog

/// Fetches media for a live room (MATRIX-86) with the calls the Mac media
/// rows make: `getMediaContent` for previews, `getMediaFile` for the viewer.
@MainActor
struct LiveMediaLoader: TimelineMediaLoading {
    struct NoSourceError: LocalizedError {
        var errorDescription: String? {
            "The message has no media to fetch."
        }
    }

    let client: ClientProtocol

    func previewData(for media: TimelineMedia) async throws -> Data {
        guard let source = media.previewSource else { throw NoSourceError() }
        return try await AnalyticsRecorder.reportingMediaFailure {
            try await client.getMediaContent(mediaSource: source)
        }
    }

    /// The image of a link preview card (MATRIX-338), from the homeserver
    /// only. An MXC image comes as a thumbnail at most
    /// `linkPreviewThumbnailSize` pixels on a side, and as the file when the
    /// homeserver has no thumbnail for it. An encrypted image comes as the
    /// file, which the SDK decrypts: the homeserver cannot make a thumbnail
    /// of it. The image of a fetched preview (MATRIX-341) is a file in the
    /// session caches, read with no request.
    ///
    /// - Throws: a cancel as it is, else `LinkPreviewImageLoadFailure`.
    func linkPreviewImageData(for image: LinkPreviewImage) async throws -> Data {
        if let file = image.localFile {
            return try await LinkPreviewImage.readLocalFile(file)
        }
        let source = try image.mediaSource()
        do {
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
                    Logger.mediaIOS.debug("link preview thumbnail failed, loading the file: \(error)")
                    return try await client.getMediaContent(mediaSource: source)
                }
            }
        } catch {
            if AnalyticsUploader.isCancel(error) { throw error }
            throw LinkPreviewImage.loadFailure(for: error)
        }
    }

    /// The size the link preview thumbnail asks for. A card is at most
    /// `LinkPreviewToken.maxWidth` (400) points wide, which this covers at
    /// 2x, and Synapse's largest default thumbnail is 800 by 600.
    static let linkPreviewThumbnailSize: UInt64 = 800

    /// Downloads through the SDK's media cache into a temp file. The SDK's
    /// `MediaFileHandle` deletes the file when it drops, so the viewer item
    /// keeps the handle for as long as the viewer shows the file.
    func download(_ media: TimelineMedia) async throws -> MediaViewerItem {
        guard let source = media.source else { throw NoSourceError() }
        let handle = try await AnalyticsRecorder.reportingMediaFailure {
            try await client.getMediaFile(
                mediaSource: source,
                filename: media.filename,
                mimeType: media.mimeType ?? "",
                useCache: true,
                tempDir: NSTemporaryDirectory()
            )
        }
        let url = try URL(filePath: handle.path(), directoryHint: .notDirectory)
        Logger.mediaIOS.debug("downloaded media file \(url.lastPathComponent, privacy: .public)")
        return MediaViewerItem(url: url, kind: media.kind, title: media.filename, fileHandle: handle)
    }
}

extension Logger {
    static let mediaIOS = Logger(subsystem: "io.davlin.matrixclient.ios", category: "media")
}
