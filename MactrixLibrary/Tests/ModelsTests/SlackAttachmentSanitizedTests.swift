@testable import Models
import Testing

/// MATRIX-340: the split on bodies as the app gets them. The SDK sanitizes
/// each timeline body (matrix-sdk-ui `timeline/event_item/content/message.rs`,
/// ruma-html `sanitize_html` in `HtmlSanitizerMode::Compat`): html5ever adds
/// `<tbody>`, closes the last `<tr>` that the bridge leaves open, and writes
/// `&#39;` and `&#34;` as `'` and `"`.
///
/// Each fixture is the output of the pinned ruma-html (rev 5133d4e) for a
/// made-up body in the exact bridge shape, copied here as the sanitizer
/// printed it.
struct SlackAttachmentSanitizedTests {
    typealias Field = SlackAttachmentCard.Field

    static let time = "Dec 30, 2026 18:04:05 UTC"

    private func split(_ html: String) -> SlackAttachmentSplit? {
        SlackAttachmentSplit.split(formattedBody: html)
    }

    /// The bridge left the last row open; the sanitizer closed it.
    @Test func oddFieldCount() throws {
        let html = "<blockquote><b>Ticket 42</b><table><tbody>"
            + "<tr><td><strong>Status</strong><br>Open</td><td><strong>Owner</strong><br>Ada</td></tr>"
            + "<tr><td><strong>Summary</strong><br>A long value that takes the whole row.</td></tr>"
            + "<tr><td><strong>Area</strong><br>Docs</td><td><strong>Notes</strong><br><a href=\"https://example.com/notes\">notes</a></td></tr>"
            + "<tr><td><strong>Sprint</strong><br></td></tr>"
            + "</tbody></table></blockquote>"
        let split = try #require(split(html))
        #expect(split.mainHTML.isEmpty)
        #expect(split.cards == [SlackAttachmentCard(
            titleHTML: "<b>Ticket 42</b>",
            fieldRows: [
                [Field(title: "Status", valueHTML: "Open"), Field(title: "Owner", valueHTML: "Ada")],
                [Field(title: "Summary", valueHTML: "A long value that takes the whole row.")],
                [Field(title: "Area", valueHTML: "Docs"), Field(title: "Notes", valueHTML: "<a href=\"https://example.com/notes\">notes</a>")],
                [Field(title: "Sprint", valueHTML: "")],
            ]
        )])
    }

    /// The ProPublica shape: a title link, the text, two fields, and the
    /// footer with the time, under a body.
    @Test func titleTextFieldsAndFooter() throws {
        let html = "Have a look: <a href=\"https://news.example.com/harbor\">https://news.example.com/harbor</a><br>"
            + "<blockquote><b><a href=\"https://news.example.com/harbor\">How the harbor lights are made</a></b><br>"
            + "A short read about the glass works.<table><tbody><tr><td><strong>Written by</strong><br>Ada Example</td>"
            + "<td><strong>Est. reading time</strong><br>11 minutes</td></tr></tbody></table>"
            + "<sup>Example News | \(Self.time)</sup></blockquote>"
        let split = try #require(split(html))
        #expect(split.mainHTML == "Have a look: <a href=\"https://news.example.com/harbor\">https://news.example.com/harbor</a>")
        #expect(split.cards == [SlackAttachmentCard(
            titleHTML: "<b><a href=\"https://news.example.com/harbor\">How the harbor lights are made</a></b>",
            textHTML: "A short read about the glass works.",
            fieldRows: [[Field(title: "Written by", valueHTML: "Ada Example"), Field(title: "Est. reading time", valueHTML: "11 minutes")]],
            footerHTML: "Example News | \(Self.time)"
        )])
    }

    @Test func fieldsAndAFooterWithNoTime() throws {
        let html = "<blockquote><b>Ticket 42</b><table><tbody>"
            + "<tr><td><strong>Size</strong><br>S</td><td><strong>Due</strong><br>Friday</td></tr>"
            + "<tr><td><strong>Sprint</strong><br>9</td></tr>"
            + "</tbody></table><sup>Tracker</sup></blockquote>"
        let card = try #require(split(html)?.cards.first)
        #expect(card.fieldRows.map(\.count) == [2, 1])
        #expect(card.footerHTML == "Tracker")
    }

    @Test func twoAttachments() throws {
        let html = "Two updates<br><blockquote><b>Deploy finished</b><br>All three regions are green."
            + "<table><tbody><tr><td><strong>Version</strong><br>2.4.1</td><td><strong>Time</strong><br>4 min</td></tr></tbody></table>"
            + "</blockquote><p>And the weekly report:</p>"
            + "<blockquote><b><a href=\"https://example.com/report\">Weekly report</a></b><br>Twelve tickets closed, two opened.<br>"
            + "<sup>Example Bot | \(Self.time)</sup></blockquote>"
        let split = try #require(split(html))
        #expect(split.mainHTML == "Two updates")
        #expect(split.cards.map(\.titleHTML) == ["<b>Deploy finished</b>", "<b><a href=\"https://example.com/report\">Weekly report</a></b>"])
        #expect(split.cards.map(\.pretextHTML) == [nil, "And the weekly report:"])
        #expect(split.cards.first?.fieldRows.count == 1)
    }

    /// The sanitizer writes the bridge's `&#39;` and `&#34;` as plain
    /// quotes, and keeps `&amp;` and `&lt;`.
    @Test func authorTitleTextAndFieldsWithQuotes() throws {
        let html = "<blockquote><b>Ada 'A' &amp; Ben</b><br>"
            + "<b><a href=\"https://example.com/t?a=1&amp;b=2\">The \"plan\" for Q&amp;A</a></b><br>"
            + "Ask <a href=\"https://matrix.to/#/@slack_u0example:example.com\">Ben</a> about it."
            + "<table><tbody><tr><td><strong>Team &lt;core&gt; &amp; \"ops\" 'two'</strong><br>Q&amp;A</td></tr></tbody></table>"
            + "</blockquote>"
        let card = try #require(split(html)?.cards.first)
        #expect(card.authorHTML == "<b>Ada 'A' &amp; Ben</b>")
        #expect(card.titleHTML == "<b><a href=\"https://example.com/t?a=1&amp;b=2\">The \"plan\" for Q&amp;A</a></b>")
        #expect(card.textHTML == "Ask <a href=\"https://matrix.to/#/@slack_u0example:example.com\">Ben</a> about it.")
        #expect(card.fieldRows == [[Field(title: "Team <core> & \"ops\" 'two'", valueHTML: "Q&amp;A")]])
    }

    @Test func titleAndFooterTimeWithNoFields() throws {
        let html = "<blockquote><b><a href=\"https://news.example.com/story\">A field guide to tide pools</a></b><br>"
            + "<sup>Example News | \(Self.time)</sup></blockquote>"
        let card = try #require(split(html)?.cards.first)
        #expect(card.titleHTML == "<b><a href=\"https://news.example.com/story\">A field guide to tide pools</a></b>")
        #expect(card.fieldRows.isEmpty)
    }

    // MARK: Table forms that stay in the body

    @Test func aTableWithAHeadOrTwoBodiesIsNoCard() {
        let row = "<tr><td><strong>A</strong><br>1</td></tr>"
        let tables = [
            "<table><thead>\(row)</thead><tbody>\(row)</tbody></table>",
            "<table><tbody>\(row)</tbody><tfoot>\(row)</tfoot></table>",
            "<table><tbody>\(row)</tbody><tbody>\(row)</tbody></table>",
            "<table><tbody></tbody></table>",
            "<table><tbody><tbody>\(row)</tbody></tbody></table>",
        ]
        for table in tables {
            #expect(split("<blockquote><b>Title</b>\(table)</blockquote>") == nil, "\(table)")
        }
    }

    // MARK: The body and the read

    /// Only the bridge's one `<br>` goes; a blank line of the sender stays.
    @Test func onlyTheBridgesBreakLeavesTheBody() throws {
        let card = "<blockquote><b>Card</b><table><tbody><tr><td><strong>A</strong><br>1</td></tr></tbody></table></blockquote>"
        #expect(try #require(split("Hello<br>" + card)).mainHTML == "Hello")
        #expect(try #require(split("Hello<br><br>" + card)).mainHTML == "Hello<br>")
        #expect(try #require(split(card)).mainHTML.isEmpty)
    }

    /// The read stops at a nesting deeper than `SlackHTML.maximumDepth`, so
    /// its recursion stays small.
    @Test func aDeepNestingIsNoCard() {
        func body(depth: Int) -> String {
            // The quote and the text's `<b>` elements: `depth` elements deep.
            let open = String(repeating: "<b>", count: depth - 1)
            let close = String(repeating: "</b>", count: depth - 1)
            return "<blockquote><b>Card</b><br>\(open)x\(close)<br><sup>Example Bot | \(Self.time)</sup></blockquote>"
        }
        #expect(split(body(depth: SlackHTML.maximumDepth)) != nil)
        #expect(split(body(depth: SlackHTML.maximumDepth + 1)) == nil)
        #expect(SlackHTML.parse(String(repeating: "<b>", count: 10000)) == nil)
    }
}
