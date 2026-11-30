import Foundation
@testable import Models
import Testing

/// MATRIX-254: the display rules that the Mac row and the iOS row share.
///
/// - `JumboEmoji.kind(body:formattedBody:geometry:)`: the jumbo decision
///   that both rows draw from (MATRIX-137, MATRIX-162).
/// - `TimelineRow.mayShowMusicLinkTitle(ofAnyOf:)`: the rows that both
///   timelines measure again when Spotify titles arrive (MATRIX-191).
struct DisplayParityRulesTests {
    private static let thumb = "\u{1F44D}"
    private static let parrot = #"<img data-mx-emoticon src="mxc://example.org/parrot" alt=":partyparrot:"/>"#

    // MARK: - Jumbo decision

    /// A `"text"` body draws the decision the fingerprint made at map time.
    @Test func textGeometryDecides() {
        let jumbo = MessageBodyGeometry(variant: "text", text: Self.thumb)
        #expect(JumboEmoji.kind(body: Self.thumb, formattedBody: nil, geometry: jumbo) == .text)

        let prose = MessageBodyGeometry(variant: "text", text: "ok")
        // The fingerprint wins over the bodies the caller passes: the drawn
        // row is the measured row.
        #expect(JumboEmoji.kind(body: Self.thumb, formattedBody: nil, geometry: prose) == nil)
    }

    @Test func textGeometryKeepsTheFormattedKind() {
        let geometry = MessageBodyGeometry(variant: "text", text: ":partyparrot:", formattedText: Self.parrot)
        #expect(JumboEmoji.kind(body: ":partyparrot:", formattedBody: Self.parrot, geometry: geometry) == .formatted)
    }

    /// No fingerprint, as in the edit history: the two bodies decide.
    @Test func noGeometryDecidesFromTheBodies() {
        #expect(JumboEmoji.kind(body: Self.thumb, formattedBody: nil, geometry: nil) == .text)
        #expect(JumboEmoji.kind(body: ":partyparrot:", formattedBody: Self.parrot, geometry: nil) == .formatted)
        #expect(JumboEmoji.kind(body: "ok \(Self.thumb)", formattedBody: nil, geometry: nil) == nil)
    }

    /// Another variant stores no decision, so the bodies decide, as the Mac
    /// `FormattedBodyView` did before the rule moved to `Models`.
    @Test func otherVariantDecidesFromTheBodies() {
        let notice = MessageBodyGeometry(variant: "notice", text: Self.thumb)
        #expect(notice.jumboEmoji == nil)
        #expect(JumboEmoji.kind(body: Self.thumb, formattedBody: nil, geometry: notice) == .text)
    }

    // MARK: - Rows to measure again for a Spotify title

    private static let trackId = "4cOdK2wGLETKBW3PvgPWqT"
    private static let trackKey = "https://open.spotify.com/track/\(trackId)"

    private func row(text: String, formatted: String?) -> TimelineRow {
        .message(
            uniqueId: "row",
            event: MockEventTimelineItem(),
            kind: .text,
            heightFingerprint: .stub(body: MessageBodyGeometry(variant: "text", text: text, formattedText: formatted))
        )
    }

    @Test func aRowWithTheLinkIsMeasuredAgain() {
        let link = "https://open.spotify.com/track/\(Self.trackId)?si=abc"
        let row = row(text: link, formatted: #"<a href="\#(link)">\#(link)</a>"#)
        #expect(row.mayShowMusicLinkTitle(ofAnyOf: [Self.trackKey]))
        #expect(row.mayShowMusicLinkTitle(ofAnyOf: ["https://open.spotify.com/album/other", Self.trackKey]))
    }

    @Test func aRowWithAnotherLinkKeepsItsHeight() {
        let link = "https://open.spotify.com/track/0000000000000000000000"
        let row = row(text: link, formatted: #"<a href="\#(link)">\#(link)</a>"#)
        #expect(!row.mayShowMusicLinkTitle(ofAnyOf: [Self.trackKey]))
        #expect(!row.mayShowMusicLinkTitle(ofAnyOf: []))
    }

    /// Only an HTML body has links: a plain body never shows a title.
    @Test func aPlainBodyKeepsItsHeight() {
        let row = row(text: "https://open.spotify.com/track/\(Self.trackId)", formatted: nil)
        #expect(!row.mayShowMusicLinkTitle(ofAnyOf: [Self.trackKey]))
    }

    @Test func aRowWithNoFingerprintKeepsItsHeight() {
        let row = TimelineRow.paginationActivity(uniqueId: "pagination")
        #expect(!row.mayShowMusicLinkTitle(ofAnyOf: [Self.trackKey]))
    }
}
