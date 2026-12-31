import Foundation
@testable import Models
import Testing

/// MATRIX-338: the link preview cards are a height input of a row. A
/// regroup and a loaded reply quote keep them, and other cards re-measure.
struct LinkPreviewFingerprintTests {
    private static let card = LinkPreviewCard(
        url: URL(string: "https://news.example.com/story") ?? URL(filePath: "/"),
        siteName: "Example News",
        title: "A title",
        summary: nil,
        image: nil
    )

    private func row(_ cards: [LinkPreviewCard]) -> TimelineRow {
        .message(
            uniqueId: "$row",
            event: MockEventTimelineItem(),
            kind: .text,
            heightFingerprint: TimelineRowHeightFingerprint(
                body: MessageBodyGeometry(variant: "text", text: "https://news.example.com/story"),
                replyQuote: .placeholder,
                senderName: "Ben",
                reactions: ReactionStripGeometry(pills: [], hasReadReceipts: false),
                linkPreviews: cards
            )
        )
    }

    @Test func aRegroupAndAReplyQuoteKeepTheCards() throws {
        let fingerprint = try #require(row([Self.card]).heightFingerprint)
        let regrouped = fingerprint.with(grouping: TimelineRowGrouping(isContinuation: true, gap: .none))
        #expect(regrouped.linkPreviews == [Self.card])
        #expect(fingerprint.with(replyQuote: .failed(message: "gone")).linkPreviews == [Self.card])
        #expect(row([Self.card]).withReplyQuote(.failed(message: "gone"))?.heightFingerprint?.linkPreviews == [Self.card])
    }

    @Test func otherCardsAreAHeightChange() {
        #expect(TimelineRowHeightFingerprint.heightIsUnchanged(from: row([Self.card]), to: row([Self.card])))
        #expect(!TimelineRowHeightFingerprint.heightIsUnchanged(from: row([]), to: row([Self.card])))
        #expect(!TimelineRowHeightFingerprint.heightIsUnchanged(from: row([Self.card]), to: row([Self.card, Self.card])))
    }
}
