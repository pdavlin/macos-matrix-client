#if canImport(AppKit)
    import AppKit
#elseif canImport(UIKit)
    import UIKit
#endif
import Models
import SwiftUI
import Tokens
import UI

/// The Slack attachment cards under a message body, on the Mac and on iOS
/// (MATRIX-340). The cards come from `SlackAttachmentSplit`, which the row's
/// height fingerprint holds, so the measured row draws the same cards as the
/// drawn row.
///
/// A card has the look of the link preview card (MATRIX-338, MATRIX-339):
/// an opaque rounded box with an accent bar, at most
/// `LinkPreviewToken.maxWidth` wide. In it are the author line, the title,
/// the text, the fields in two columns, and the footer, small and secondary.
/// The pretext is over the box, as on Slack. The parts are the bridge's HTML
/// and draw through the body's formatter, so their links and mentions work
/// as in the body. The card is no button: a click or a tap on a link opens
/// the link through the row's `openURL`, and the row's menu is around it.
///
/// The height is a function of the cards, the width and the timeline text
/// size. The card has no image.
public struct SlackAttachmentCardStack: View {
    let cards: [SlackAttachmentCard]
    let text: SlackAttachmentText

    public init(
        cards: [SlackAttachmentCard],
        imageLoader: (any ImageLoader)?,
        onEmoticons: BodyEmoticonHandler? = nil,
        marksMusicLinks: Bool = false,
        musicLinkTitles: MusicLinkTitleStore? = .shared
    ) {
        self.cards = cards
        text = SlackAttachmentText(
            imageLoader: imageLoader,
            onEmoticons: onEmoticons,
            marksMusicLinks: marksMusicLinks,
            musicLinkTitles: musicLinkTitles
        )
    }

    public var body: some View {
        if !cards.isEmpty {
            VStack(alignment: .leading, spacing: LinkPreviewToken.cardSpacing) {
                ForEach(Array(cards.enumerated()), id: \.offset) { _, card in
                    SlackAttachmentCardView(card: card, text: text)
                }
            }
        }
    }
}

/// Draws the HTML parts of a card with the body's formatter.
struct SlackAttachmentText {
    let imageLoader: (any ImageLoader)?
    let onEmoticons: BodyEmoticonHandler?
    let marksMusicLinks: Bool
    let musicLinkTitles: MusicLinkTitleStore?

    /// Body text: the color of the body, with its links and emoticons.
    /// `isSecondary` draws it in the secondary color, for the footer; links
    /// keep their own color.
    @MainActor
    func body(_ html: String, size: CGFloat, isSecondary: Bool = false) -> some View {
        FormattedBodyText(
            html: html,
            baseFontSize: size,
            isSecondary: isSecondary,
            imageLoader: imageLoader,
            onEmoticons: onEmoticons,
            marksMusicLinks: marksMusicLinks,
            musicLinkTitles: musicLinkTitles
        )
        .fixedSize(horizontal: false, vertical: true)
    }

    /// A field title: plain text, small, semibold and secondary. It draws
    /// as the footer does, so the two have one color.
    @MainActor
    func title(_ title: String, size: CGFloat) -> some View {
        AttributedTextView(attributedString: NSAttributedString(string: title, attributes: [
            .font: Self.semiboldFont(size: size),
            .foregroundColor: NSAttributedString.secondaryTextColor,
        ]))
        .fixedSize(horizontal: false, vertical: true)
    }

    #if canImport(AppKit)
        static func semiboldFont(size: CGFloat) -> NSFont {
            .systemFont(ofSize: size, weight: .semibold)
        }
    #else
        static func semiboldFont(size: CGFloat) -> UIFont {
            .systemFont(ofSize: size, weight: .semibold)
        }
    #endif
}

/// One card, with its pretext over it.
struct SlackAttachmentCardView: View {
    let card: SlackAttachmentCard
    let text: SlackAttachmentText

    @Environment(\.timelineTypography) private var typography

    var body: some View {
        VStack(alignment: .leading, spacing: SlackAttachmentToken.pretextSpacing) {
            if let pretext = card.pretextHTML {
                text.body(pretext, size: typography.base)
            }
            box
        }
    }

    private var box: some View {
        VStack(alignment: .leading, spacing: LinkPreviewToken.spacing) {
            if let author = card.authorHTML {
                text.body(author, size: typography.footnote)
            }
            if let title = card.titleHTML {
                text.body(title, size: typography.base)
            }
            if let body = card.textHTML {
                text.body(body, size: typography.base)
            }
            if !card.fieldRows.isEmpty {
                VStack(alignment: .leading, spacing: SlackAttachmentToken.fieldRowSpacing) {
                    ForEach(Array(fieldRows.enumerated()), id: \.offset) { _, row in
                        SlackFieldRowLayout {
                            ForEach(Array(row.enumerated()), id: \.offset) { _, field in
                                SlackAttachmentFieldView(field: field, text: text)
                            }
                        }
                    }
                }
                .padding(.top, SlackAttachmentToken.fieldsTopSpacing)
            }
            if let footer = card.footerHTML {
                text.body(footer, size: typography.footnote, isSecondary: true)
            }
        }
        .multilineTextAlignment(.leading)
        .padding(LinkPreviewToken.padding)
        .padding(.leading, LinkPreviewToken.accentBarWidth)
        .frame(maxWidth: LinkPreviewToken.maxWidth, alignment: .leading)
        // A background, not an HStack member, as on the link preview card:
        // the bar takes the card's height.
        .background(alignment: .leading) {
            Rectangle()
                .fill(Color.accentColor.opacity(LinkPreviewToken.accentBarOpacity))
                .frame(width: LinkPreviewToken.accentBarWidth)
        }
        // Timeline content is opaque (hard rule 2): the fill of the link
        // preview card on each platform.
        .background { fill }
        .clipShape(RoundedRectangle(cornerRadius: LinkPreviewToken.cornerRadius))
    }

    /// The rows of fields to draw: the bridge's rows, or at a large text
    /// size one field in each row, so a short value does not wrap into a
    /// narrow column.
    private var fieldRows: [[SlackAttachmentCard.Field]] {
        guard typography.base >= SlackAttachmentToken.singleColumnBaseFontSize else { return card.fieldRows }
        return card.fieldRows.flatMap { row in row.map { [$0] } }
    }

    @ViewBuilder
    private var fill: some View {
        #if os(macOS)
            Color(nsColor: .controlBackgroundColor)
                .overlay(Color.primary.opacity(LinkPreviewToken.macFillTintOpacity))
        #else
            Color(.secondarySystemBackground)
        #endif
    }
}

/// A field: its title, small and secondary, over its value.
struct SlackAttachmentFieldView: View {
    let field: SlackAttachmentCard.Field
    let text: SlackAttachmentText

    @Environment(\.timelineTypography) private var typography

    var body: some View {
        VStack(alignment: .leading, spacing: SlackAttachmentToken.fieldTitleSpacing) {
            if !field.title.isEmpty {
                text.title(field.title, size: typography.footnote)
            }
            if !field.valueHTML.isEmpty {
                text.body(field.valueHTML, size: typography.base)
            }
        }
        // VoiceOver reads the title and the value as one element.
        .accessibilityElement(children: .combine)
    }
}

/// One row of fields: one field takes the whole width, two fields take a
/// column each of the same width, so the columns line up from row to row.
/// At a timeline text size of `SlackAttachmentToken.singleColumnBaseFontSize`
/// or more, each field takes a row of its own.
/// The row is as high as its highest field.
struct SlackFieldRowLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let width = width(proposal, subviews: subviews)
        let column = columnWidth(width, count: subviews.count)
        let height = subviews.map { $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height }.max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let column = columnWidth(bounds.width, count: subviews.count)
        for (index, subview) in subviews.enumerated() {
            subview.place(
                at: CGPoint(x: bounds.minX + CGFloat(index) * (column + SlackAttachmentToken.fieldColumnSpacing), y: bounds.minY),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: column, height: nil)
            )
        }
    }

    private func columnWidth(_ width: CGFloat, count: Int) -> CGFloat {
        guard count > 1 else { return width }
        let spacing = SlackAttachmentToken.fieldColumnSpacing * CGFloat(count - 1)
        return max(0, (width - spacing) / CGFloat(count))
    }

    /// The proposed width, or with none, the ideal width of the fields, at
    /// most the inner width of a card.
    private func width(_ proposal: ProposedViewSize, subviews: Subviews) -> CGFloat {
        if let width = proposal.width, width.isFinite {
            return width
        }
        let widest = subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let count = CGFloat(subviews.count)
        let ideal = widest * count + SlackAttachmentToken.fieldColumnSpacing * max(0, count - 1)
        let inner = LinkPreviewToken.maxWidth - 2 * LinkPreviewToken.padding - LinkPreviewToken.accentBarWidth
        return min(ideal, inner)
    }
}
