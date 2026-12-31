import Core
import MatrixRustSDK
import MessageFormatting
import Models
import SwiftUI
import Tokens
import UI

struct FormattedBodyView: View {
    /// The music link marker switch (MATRIX-178). The height measure builds
    /// this view too, so it reads the same value as the drawn row.
    @AppStorage(MusicLinkPreferences.storageKey) private var marksMusicLinks = MusicLinkPreferences.defaultValue

    let rawBody: String
    let htmlBody: String?
    /// How an emoji-only body draws large, or nil for body size (MATRIX-137,
    /// MATRIX-162). The row's height fingerprint decides it once, at map
    /// time, from the two bodies it compares, so a flip always re-measures
    /// the row.
    let jumboEmoji: Models.JumboEmoji.Kind?
    /// The body and its Slack attachment cards (MATRIX-340), from the row's
    /// height fingerprint when the caller has one, so the measured row and
    /// the drawn row draw the same cards.
    let slackAttachments: Models.SlackAttachmentSplit?
    /// Loads the custom emoticons of an HTML body (MATRIX-153).
    let imageLoader: (any UI.ImageLoader)?
    /// Takes the custom emoticons of an HTML body when it shows
    /// (MATRIX-161): the learned emoji of the chat's workspace. Equatable, so
    /// an update of the row with the same body skips the parse (MATRIX-182).
    let onEmoticons: BodyEmoticonHandler?

    /// - Parameter bodyGeometry: The body of the row's height fingerprint,
    ///   when the caller has one. It holds the jumbo decision. Without it,
    ///   the view decides here from the same two bodies.
    init(
        messageContent: some Core.MessageContent,
        bodyGeometry: Models.MessageBodyGeometry? = nil,
        imageLoader: (any UI.ImageLoader)?,
        onEmoticons: BodyEmoticonHandler? = nil
    ) {
        self.rawBody = messageContent.body
        self.imageLoader = imageLoader
        self.onEmoticons = onEmoticons

        if let formatted = messageContent.formatted, formatted.format == .html {
            self.htmlBody = formatted.body
        } else {
            self.htmlBody = nil
        }

        self.jumboEmoji = Models.JumboEmoji.kind(body: rawBody, formattedBody: htmlBody, geometry: bodyGeometry)
        self.slackAttachments = Models.SlackAttachmentSplit.split(formattedBody: htmlBody, geometry: bodyGeometry)
    }

    /// The shared body view, which the iOS row draws too (MATRIX-254).
    var body: some View {
        MessageTextBody(
            rawBody: rawBody,
            htmlBody: htmlBody,
            jumboEmoji: jumboEmoji,
            slackAttachments: slackAttachments,
            imageLoader: imageLoader,
            onEmoticons: onEmoticons,
            marksMusicLinks: marksMusicLinks
        )
    }
}
