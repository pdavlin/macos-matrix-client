import Core
@testable import MactrixiOS
import Models
import SwiftUI
import Tokens
import UIKit
import XCTest

/// MATRIX-340: the Slack attachment cards under a message body, from made-up
/// bodies in the shape that mautrix-slack writes, as the SDK's sanitizer
/// gives them to the app (`<tbody>` added, the last `<tr>` closed): the fields grid in light
/// and dark, long values, two attachments, and the largest timeline text
/// size.
///
/// The row is the iOS `TimelineRowContent` that a cell draws, on its non-SDK
/// path (an SDK item cannot be built in a test). Both paths draw the body
/// through `TimelineFormattedText` with the split of the row's height
/// fingerprint.
@MainActor
final class SlackAttachmentSnapshotTests: SnapshotTestCase {
    /// An app unfurl of an article: a title link, the text, two short
    /// fields, and the footer with the time.
    private static let article = "Have a look: <a href=\"https://news.example.com/harbor\">https://news.example.com/harbor</a><br>"
        + "<blockquote><b><a href=\"https://news.example.com/harbor\">How the harbor lights of Example Bay are made</a></b><br>"
        + "A short read about the glass works by the sea, and the people who keep the old furnaces going."
        + "<table><tbody><tr><td><strong>Written by</strong><br>Ada Example</td>"
        + "<td><strong>Est. reading time</strong><br>11 minutes</td></tr></tbody></table>"
        + "<sup>Example News | Dec 30, 2026 18:04:05 UTC</sup></blockquote>"

    /// A bot attachment with an author, long values, a long field, an odd
    /// short field at the end, and a link and a mention in the text.
    private static let longValues = "<blockquote><b><a href=\"https://tracker.example.com/team\">Example Tracker</a></b><br>"
        + "<b><a href=\"https://tracker.example.com/t/42\">Ticket 42: the night build stops at the docs step</a></b><br>"
        + "<a href=\"https://matrix.to/#/@slack_u0example:example.com\">Ben</a> asked for a look at "
        + "<a href=\"https://example.com/logs\">the logs</a> before Friday."
        + "<table><tbody><tr><td><strong>Status</strong><br>Waiting for review by the docs team and the release team</td>"
        + "<td><strong>Owner</strong><br>Ada Example</td></tr>"
        + "<tr><td><strong>Summary</strong><br>The docs step runs out of memory when the image set is larger than the cache, "
        + "so the build stops before the archive.</td></tr>"
        + "<tr><td><strong>Area</strong><br>Build &amp; release</td></tr></tbody></table>"
        + "<sup>Example Tracker | Dec 30, 2026 18:04:05 UTC</sup></blockquote>"

    /// Two attachments under a body, the second with a pretext.
    private static let two = "Two updates<br>"
        + "<blockquote><b>Deploy finished</b><br>All three regions are green."
        + "<table><tbody><tr><td><strong>Version</strong><br>2.4.1</td><td><strong>Time</strong><br>4 min</td></tr></tbody></table>"
        + "</blockquote>"
        + "<p>And the weekly report:</p>"
        + "<blockquote><b><a href=\"https://example.com/report\">Weekly report</a></b><br>Twelve tickets closed, two opened.<br>"
        + "<sup>Example Bot | Dec 30, 2026 18:04:05 UTC</sup></blockquote>"

    func testFieldsLight() {
        assertPicture(of: row(Self.article), .light)
    }

    func testFieldsDark() {
        assertPicture(of: row(Self.article), .dark)
    }

    /// Long values wrap in their column, a long field takes the whole row,
    /// and the last short field is alone in its row.
    func testLongValues() {
        assertPicture(of: row(Self.longValues), .light)
    }

    func testTwoAttachments() {
        assertPicture(of: row(Self.two), .light)
    }

    /// The card's text follows the timeline text size, as the body does.
    func testFieldsAtLargestTextSize() {
        let typography = TimelineTypography(base: CGFloat(TypographyToken.maxBaseFontSize))
        assertPicture(of: row(Self.longValues, typography: typography), .light)
    }

    // MARK: - Views

    private func row(_ html: String, typography: TimelineTypography = TimelineTypography(base: 15)) -> some View {
        TimelineRowContent(
            row: SlackAttachmentEvent(formattedBody: html).row,
            showsSenderHeader: true,
            context: TimelineRowContext(
                timeline: nil,
                imageLoader: nil,
                ownUserId: "@me:example.org",
                showsReadReceipts: false,
                typography: typography,
                retryPagination: {}
            )
        )
        .frame(width: 390)
        .background(Color(.systemBackground))
    }
}

/// A message with a fixed sender and time, and an HTML body.
private struct SlackAttachmentEvent: TimelineTextEvent {
    let formattedBody: String?

    var body: String { "Slack attachment" }
    var media: TimelineMedia? { nil }
    var quotedReply: ComposerReply? { nil }
    var reactionPills: [TimelineReactionPill] { [] }

    var isRemote: Bool { true }
    var sender: String { "@slack_u0example:example.org" }
    var senderProfileDetails: ProfileDetails { .ready(displayName: "Ada", displayNameAmbiguous: false, avatarUrl: nil) }
    var isOwn: Bool { false }
    var isEditable: Bool { false }
    var date: Date {
        let components = DateComponents(year: 2026, month: 12, day: 31, hour: 9, minute: 15)
        return Calendar.current.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    var sendState: LocalSendState? { nil }
    var localCreatedAt: UInt64? { nil }
    var userReadReceipts: [String: Receipt] { [:] }
    var canBeRepliedTo: Bool { true }
    var userId: String { "@slack_u0example:example.org" }
    var displayName: String? { "Ada" }
    var avatarUrl: String? { nil }

    var row: TimelineRow {
        .message(
            uniqueId: "$slackattachment",
            event: self,
            kind: .text,
            heightFingerprint: TimelineRowHeightFingerprint(
                body: MessageBodyGeometry(variant: "text", text: body, formattedText: formattedBody),
                senderName: "Ada",
                reactions: ReactionStripGeometry(pills: [], hasReadReceipts: false)
            )
        )
    }
}
