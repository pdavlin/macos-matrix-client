import Foundation
import MatrixRustSDK
import Models

// MARK: - Bundled link previews (MATRIX-338)

/// The SDK's message content has no field for the link previews that a
/// bridge bundles in the event (MSC4095, `com.beeper.linkpreviews`): Ruma
/// parses them, and the FFI does not pass them on. The SDK keeps the JSON of
/// each remote item, the decrypted event in an encrypted room, and gives it
/// through `LazyTimelineItemProvider.debugInfo()`. This reads that JSON. It
/// reads event data that the SDK already gave the app, and implements no
/// Matrix rule (contract §11, 2026-12-31).
public extension MatrixRustSDK.MsgLikeContent {
    /// The link preview cards of a text, notice or emote message, or none.
    /// iOS (MATRIX-338) and the Mac (MATRIX-339) draw them.
    ///
    /// Cheap for most rows: a message with no "http" in its body, a local
    /// echo and any other kind return at once. A message with a link reads
    /// its latest JSON for the cache key, and the full JSON once for each
    /// version (`LinkPreviewCardCache`).
    func linkPreviewCards(event: MatrixRustSDK.EventTimelineItem) -> [Models.LinkPreviewCard] {
        guard case let .message(content: content) = kind, let key = content.linkPreviewCacheKey(event: event) else {
            return []
        }
        return LinkPreviewCardCache.shared.cards(for: key) {
            let info = event.lazyProvider.debugInfo()
            return LinkPreviewParser.cards(originalJSON: info.originalJson, latestEditJSON: info.latestEditJson)
        }
    }
}

public extension MatrixRustSDK.MessageContent {
    /// The cache key of this version of a remote text, notice or emote
    /// message whose body may hold a link, or nil. One FFI call, only for
    /// such a message: `latestJson()`, which changes with each edit.
    func linkPreviewCacheKey(event: MatrixRustSDK.EventTimelineItem) -> LinkPreviewCardCache.Key? {
        guard event.isRemote, case let .eventId(eventId: eventId) = event.eventOrTransactionId else { return nil }
        let formatted: MatrixRustSDK.FormattedBody?
        switch msgType {
        case let .text(content: text):
            formatted = text.formatted
        case let .notice(content: notice):
            formatted = notice.formatted
        case let .emote(content: emote):
            formatted = emote.formatted
        case .image, .video, .audio, .file, .gallery, .location, .other:
            return nil
        }
        let html = formatted?.format == .html ? formatted?.body : nil
        guard LinkPreviewCardCache.mayHoldLink(body: body, formattedBody: html) else { return nil }
        return LinkPreviewCardCache.Key(eventId: eventId, latestJSON: event.lazyProvider.latestJson())
    }
}

public extension Models.LinkPreviewImage {
    /// The SDK media source of the image: `fromUrl` for an MXC URI, and
    /// `fromJson` with `{"file": <EncryptedFile>}` for an encrypted file
    /// (Ruma's `MediaSource` reads a "file" or a "url" key).
    ///
    /// - Throws: `LinkPreviewImageLoadFailure.refusedSource` when the SDK
    ///   refuses the URI or the file, and for a file on this device
    ///   (MATRIX-341), which is no media of the homeserver.
    func mediaSource() throws -> MatrixRustSDK.MediaSource {
        do {
            switch source {
            case let .plain(mxc):
                return try MatrixRustSDK.MediaSource.fromUrl(url: mxc)
            case let .encrypted(_, mediaSourceJSON):
                return try MatrixRustSDK.MediaSource.fromJson(json: mediaSourceJSON)
            case .file:
                throw LinkPreviewImageLoadFailure.refusedSource
            }
        } catch {
            throw LinkPreviewImageLoadFailure.refusedSource
        }
    }

    /// The failure for an error of the SDK's media download: the Matrix
    /// error code of an answer of the homeserver, else `transient`. A
    /// `ClientError.Generic` is a network error or an HTTP error with no
    /// Matrix error body.
    static func loadFailure(for error: any Error) -> LinkPreviewImageLoadFailure {
        if let failure = error as? LinkPreviewImageLoadFailure {
            return failure
        }
        if case let .MatrixApi(_, code, _, _) = error as? ClientError {
            return .homeserverFailure(errcode: code)
        }
        return .transient
    }

    /// True for an encrypted file: the homeserver cannot make a thumbnail of
    /// it, so the app downloads the file.
    var isEncrypted: Bool {
        if case .encrypted = source { return true }
        return false
    }

    /// The file of a fetched preview's image (MATRIX-341), or nil for an
    /// image of the homeserver.
    var localFile: URL? {
        if case let .file(url) = source { return url }
        return nil
    }

    /// The data of a fetched preview's image file, read off the main actor.
    ///
    /// - Throws: `LinkPreviewImageLoadFailure.undecodable` when the file is
    ///   gone or cannot be read: a new load does not fix it.
    static func readLocalFile(_ url: URL) async throws -> Data {
        do {
            return try Data(contentsOf: url, options: .mappedIfSafe)
        } catch {
            throw LinkPreviewImageLoadFailure.undecodable
        }
    }
}
