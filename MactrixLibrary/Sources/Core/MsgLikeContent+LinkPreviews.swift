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
    ///
    /// iOS only until the Mac draws the cards (MATRIX-339): the Mac would pay
    /// the JSON read for nothing.
    ///
    /// Cheap for most rows: a message with no "http" in its body, a local
    /// echo and any other kind return at once. A message with a link reads
    /// the JSON once for each version (`LinkPreviewCardCache`).
    func linkPreviewCards(event: MatrixRustSDK.EventTimelineItem) -> [Models.LinkPreviewCard] {
        #if os(iOS)
            guard case let .message(content: content) = kind, let key = content.linkPreviewCacheKey(event: event) else {
                return []
            }
            return LinkPreviewCardCache.shared.cards(for: key) {
                let info = event.lazyProvider.debugInfo()
                return LinkPreviewParser.cards(originalJSON: info.originalJson, latestEditJSON: info.latestEditJson)
            }
        #else
            return []
        #endif
    }
}

public extension MatrixRustSDK.MessageContent {
    /// The cache key of this version of a remote text, notice or emote
    /// message whose body may hold a link, or nil.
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
        return LinkPreviewCardCache.Key(eventId: eventId, isEdited: isEdited, body: body, formattedBody: html)
    }
}

public extension Models.LinkPreviewImage {
    /// The SDK media source of the image: `fromUrl` for an MXC URI, and
    /// `fromJson` with `{"file": <EncryptedFile>}` for an encrypted file
    /// (Ruma's `MediaSource` reads a "file" or a "url" key). Throws when the
    /// SDK refuses the URI or the file.
    func mediaSource() throws -> MatrixRustSDK.MediaSource {
        switch source {
        case let .plain(mxc):
            try MatrixRustSDK.MediaSource.fromUrl(url: mxc)
        case let .encrypted(_, mediaSourceJSON):
            try MatrixRustSDK.MediaSource.fromJson(json: mediaSourceJSON)
        }
    }

    /// True for an encrypted file: the homeserver cannot make a thumbnail of
    /// it, so the app downloads the file.
    var isEncrypted: Bool {
        if case .encrypted = source { return true }
        return false
    }
}
