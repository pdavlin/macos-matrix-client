import MessageFormatting
import Models
import SwiftUI
import UI

/// A text body, through the shared `MessageTextBody` that the Mac row draws
/// too (MATRIX-254): an emoji-only body large (MATRIX-137, MATRIX-162), the
/// HTML formatted body when the event has one, the raw body otherwise. The
/// Mac `FormattedBodyView` rule: formatted is used when its format is HTML
/// (MATRIX-86).
///
/// Text is not selectable: a long press opens the message's context menu,
/// which carries Copy. The formatted view keeps its own selection, so its
/// links stay tappable.
///
/// Music links carry the marker and the song.link target, and a Spotify link
/// that shows its URL shows `Artist · Name` (MATRIX-178, MATRIX-191), with
/// the Mac's default: on. iOS has no switch for it, so the stored value is
/// the default unless a later iOS setting writes it.
struct TimelineFormattedText: View {
    let text: String
    let html: String?
    /// The body of the row's height fingerprint, which holds the jumbo
    /// decision. Nil decides from `text` and `html`.
    var bodyGeometry: MessageBodyGeometry?
    /// Loads the custom emoticons of an HTML body (MATRIX-153).
    let imageLoader: (any UI.ImageLoader)?
    /// The titles of the Spotify links (MATRIX-191). Tests pass their own.
    var musicLinkTitles: MusicLinkTitleStore? = .shared

    @AppStorage(MusicLinkPreferences.storageKey) private var marksMusicLinks = MusicLinkPreferences.defaultValue

    var body: some View {
        MessageTextBody(
            rawBody: text,
            htmlBody: html,
            jumboEmoji: JumboEmoji.kind(body: text, formattedBody: html, geometry: bodyGeometry),
            // MATRIX-340: the Slack attachment cards of the fingerprint.
            slackAttachments: SlackAttachmentSplit.split(formattedBody: html, geometry: bodyGeometry),
            imageLoader: imageLoader,
            marksMusicLinks: marksMusicLinks,
            musicLinkTitles: musicLinkTitles
        )
    }
}
