import Models
import SwiftUI
import Tokens
import UI

/// The body of a text message, on the Mac and on iOS (MATRIX-254).
///
/// - An emoji-only body (`JumboEmoji.Kind.text`) draws large through
///   `JumboEmojiText` (MATRIX-137).
/// - An HTML body draws through `FormattedBodyText`, at the jumbo size for
///   `JumboEmoji.Kind.formatted` (MATRIX-162), with the music link marker
///   and the Spotify titles when `marksMusicLinks` is on (MATRIX-178,
///   MATRIX-191).
/// - Any other body draws as plain text.
/// - An HTML body with Slack attachments (`SlackAttachmentSplit`, MATRIX-340)
///   draws the body before them, then a card for each attachment. A body
///   that is only attachments draws only the cards.
///
/// The caller decides the jumbo kind with
/// `JumboEmoji.kind(body:formattedBody:geometry:)`, and the split with
/// `SlackAttachmentSplit.split(formattedBody:geometry:)`, from the row's
/// height fingerprint when it has one, so the measured row and the drawn row
/// agree.
///
/// Plain text is selectable on macOS. On iOS it is not: a long press opens
/// the message's context menu, which carries Copy.
public struct MessageTextBody: View {
    @Environment(\.timelineTypography) private var typography

    private let rawBody: String
    private let htmlBody: String?
    private let jumboEmoji: JumboEmoji.Kind?
    private let slackAttachments: SlackAttachmentSplit?
    private let imageLoader: (any ImageLoader)?
    private let onEmoticons: BodyEmoticonHandler?
    private let marksMusicLinks: Bool
    private let musicLinkTitles: MusicLinkTitleStore?

    /// - Parameters:
    ///   - rawBody: The plain body.
    ///   - htmlBody: The HTML formatted body, or nil when the message has
    ///     none or its format is not HTML.
    ///   - jumboEmoji: How an emoji-only body draws large, or nil for body
    ///     size.
    ///   - slackAttachments: The split of an HTML body into the body and its
    ///     Slack attachment cards, or nil for a body with none.
    ///   - imageLoader: Loads the custom emoticons of an HTML body.
    ///   - onEmoticons: Takes the custom emoticons of an HTML body when it
    ///     shows (MATRIX-161).
    ///   - marksMusicLinks: The music link marker switch
    ///     (`MusicLinkPreferences`).
    ///   - musicLinkTitles: The titles of the Spotify links. The app's store
    ///     by default.
    public init(
        rawBody: String,
        htmlBody: String?,
        jumboEmoji: JumboEmoji.Kind?,
        slackAttachments: SlackAttachmentSplit? = nil,
        imageLoader: (any ImageLoader)?,
        onEmoticons: BodyEmoticonHandler? = nil,
        marksMusicLinks: Bool,
        musicLinkTitles: MusicLinkTitleStore? = .shared
    ) {
        self.rawBody = rawBody
        self.htmlBody = htmlBody
        self.jumboEmoji = jumboEmoji
        self.slackAttachments = slackAttachments
        self.imageLoader = imageLoader
        self.onEmoticons = onEmoticons
        self.marksMusicLinks = marksMusicLinks
        self.musicLinkTitles = musicLinkTitles
    }

    public var body: some View {
        if jumboEmoji == .text {
            JumboEmojiText(rawBody.trimmingCharacters(in: .whitespacesAndNewlines))
        } else if let slackAttachments, htmlBody != nil {
            VStack(alignment: .leading, spacing: SlackAttachmentToken.bodySpacing) {
                if !slackAttachments.mainHTML.isEmpty {
                    formattedBody(slackAttachments.mainHTML)
                }
                SlackAttachmentCardStack(
                    cards: slackAttachments.cards,
                    imageLoader: imageLoader,
                    onEmoticons: onEmoticons,
                    marksMusicLinks: marksMusicLinks,
                    musicLinkTitles: musicLinkTitles
                )
            }
        } else if let htmlBody {
            formattedBody(htmlBody)
        } else {
            plainBody
        }
    }

    private func formattedBody(_ html: String) -> some View {
        FormattedBodyText(
            html: html,
            baseFontSize: typography.base,
            isJumbo: jumboEmoji == .formatted,
            imageLoader: imageLoader,
            onEmoticons: onEmoticons,
            marksMusicLinks: marksMusicLinks,
            musicLinkTitles: musicLinkTitles
        )
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var plainBody: some View {
        #if os(macOS)
            Text(rawBody)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        #else
            Text(rawBody)
                .fixedSize(horizontal: false, vertical: true)
        #endif
    }
}
