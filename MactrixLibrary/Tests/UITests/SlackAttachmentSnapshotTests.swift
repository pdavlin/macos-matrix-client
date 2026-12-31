import AppKit
import Foundation
import MessageFormatting
import Models
import SnapshotTesting
import SwiftUI
import Testing
import Tokens
@testable import UI

/// MATRIX-340: made-up bodies in the shape that mautrix-slack writes for a
/// Slack attachment (`slackBlocksToMatrix`, the last branch), as the app gets
/// them after the SDK's sanitizer (ruma-html `sanitize_html`, which adds
/// `<tbody>` and closes the last `<tr>`).
enum SlackAttachmentBodies {
    /// An app unfurl of an article: a title link, the text, two short
    /// fields, and the footer with the time.
    static let article = "Have a look: <a href=\"https://news.example.com/harbor\">https://news.example.com/harbor</a><br>"
        + "<blockquote><b><a href=\"https://news.example.com/harbor\">How the harbor lights of Example Bay are made</a></b><br>"
        + "A short read about the glass works by the sea, and the people who keep the old furnaces going."
        + "<table><tbody><tr><td><strong>Written by</strong><br>Ada Example</td>"
        + "<td><strong>Est. reading time</strong><br>11 minutes</td></tr></tbody></table>"
        + "<sup>Example News | Dec 30, 2026 18:04:05 UTC</sup></blockquote>"

    /// A bot attachment with an author, long values, a long field, an odd
    /// short field at the end, and a link and a mention in the text.
    static let longValues = "<blockquote><b><a href=\"https://tracker.example.com/team\">Example Tracker</a></b><br>"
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
    static let two = "Two updates<br>"
        + "<blockquote><b>Deploy finished</b><br>All three regions are green."
        + "<table><tbody><tr><td><strong>Version</strong><br>2.4.1</td><td><strong>Time</strong><br>4 min</td></tr></tbody></table>"
        + "</blockquote>"
        + "<p>And the weekly report:</p>"
        + "<blockquote><b><a href=\"https://example.com/report\">Weekly report</a></b><br>Twelve tickets closed, two opened.<br>"
        + "<sup>Example Bot | Dec 30, 2026 18:04:05 UTC</sup></blockquote>"
}

/// MATRIX-340: the Slack attachment cards on the Mac, through the shared
/// body view that `FormattedBodyView` draws, in a column wider than the
/// card's maximum width.
///
/// Snapshot references render at a fixed 2x through `.scaledImage` (S-26).
@MainActor
@Suite("Slack attachment snapshots")
struct SlackAttachmentSnapshotTests {
    static let columnWidth: CGFloat = 520

    private func body(_ html: String, appearance: NSAppearance.Name) -> NSHostingController<AnyView> {
        let controller = NSHostingController(
            rootView: AnyView(
                SlackAttachmentBodyView(html: html)
                    .frame(width: Self.columnWidth, alignment: .leading)
                    .padding(8)
                    .background(Color(NSColor.controlBackgroundColor))
            )
        )
        controller.view.appearance = NSAppearance(named: appearance)
        controller.view.frame.size = controller.view.fittingSize
        return controller
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func fieldsLight() {
        assertSnapshot(of: body(SlackAttachmentBodies.article, appearance: .aqua), as: .scaledImage(precision: 0.9995))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func fieldsDark() {
        assertSnapshot(of: body(SlackAttachmentBodies.article, appearance: .darkAqua), as: .scaledImage(precision: 0.9995))
    }

    /// Long values wrap in their column, a long field takes the whole row,
    /// and the last short field is alone in its row.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func longValues() {
        assertSnapshot(of: body(SlackAttachmentBodies.longValues, appearance: .aqua), as: .scaledImage(precision: 0.9995))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func twoAttachments() {
        assertSnapshot(of: body(SlackAttachmentBodies.two, appearance: .aqua), as: .scaledImage(precision: 0.9995))
    }
}

/// The body view of a text row, as `FormattedBodyView` builds it from the
/// row's height fingerprint.
private struct SlackAttachmentBodyView: View {
    let html: String

    var body: some View {
        let geometry = MessageBodyGeometry(variant: "text", text: "", formattedText: html)
        MessageTextBody(
            rawBody: "",
            htmlBody: html,
            jumboEmoji: JumboEmoji.kind(body: "", formattedBody: html, geometry: geometry),
            slackAttachments: SlackAttachmentSplit.split(formattedBody: html, geometry: geometry),
            imageLoader: nil,
            marksMusicLinks: false,
            musicLinkTitles: nil
        )
        .environment(\.timelineTypography, .default)
    }
}

/// MATRIX-340: the measured height of a body with cards.
@MainActor
@Suite("Slack attachment height", .serialized)
struct SlackAttachmentHeightTests {
    private let measurer = OffscreenRowMeasurer()

    init() {
        _ = NSApplication.shared
    }

    private func height(_ html: String, width: CGFloat = 520) -> CGFloat {
        measurer.size(of: SlackAttachmentBodyView(html: html), in: CGSize(width: width, height: CGFloat.greatestFiniteMagnitude)).height
    }

    @Test("The fingerprint holds the split that the row draws")
    func fingerprintHoldsTheSplit() throws {
        let geometry = MessageBodyGeometry(variant: "text", text: "", formattedText: SlackAttachmentBodies.article)
        let split = try #require(geometry.slackAttachments)
        #expect(split.cards.count == 1)
        #expect(split.mainHTML == "Have a look: <a href=\"https://news.example.com/harbor\">https://news.example.com/harbor</a>")
        #expect(SlackAttachmentSplit.split(formattedBody: SlackAttachmentBodies.article, geometry: geometry) == split)
    }

    @Test("A narrow column wraps the fields and makes the card higher")
    func narrowColumnIsHigher() {
        let wide = height(SlackAttachmentBodies.longValues)
        let narrow = height(SlackAttachmentBodies.longValues, width: 260)
        #expect(wide > 0)
        #expect(narrow > wide)
        #expect(height(SlackAttachmentBodies.longValues) == wide)
    }

    @Test("A card is no wider than the card's maximum width")
    func cardKeepsMaximumWidth() {
        let split = SlackAttachmentSplit.split(formattedBody: SlackAttachmentBodies.article)
        let view = SlackAttachmentCardStack(cards: split?.cards ?? [], imageLoader: nil)
            .environment(\.timelineTypography, .default)
        let size = measurer.size(of: view, in: CGSize(width: 900, height: CGFloat.greatestFiniteMagnitude))
        #expect(size.width <= LinkPreviewToken.maxWidth)
        #expect(size.height > 0)
    }
}
