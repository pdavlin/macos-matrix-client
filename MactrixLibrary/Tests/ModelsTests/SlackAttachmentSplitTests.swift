@testable import Models
import Testing

/// One field of a Slack attachment: its title as plain text, its value
/// as the bridge's mrkdwn HTML, and Slack's `short` flag.
private struct SlackField {
    var title: String
    var valueHTML: String
    var short: Bool
}

/// A Slack attachment, with its text parts as the bridge's mrkdwn HTML.
private struct SlackAttachment {
    var pretextHTML = ""
    var authorName = ""
    var authorLink = ""
    var titleHTML = ""
    var titleLink = ""
    var textHTML = ""
    var fields: [SlackField] = []
    var footerHTML = ""
    var time = ""

    /// The bridge's HTML, line by line as `blocks.go` writes it.
    var html: String {
        var out = ""
        if !pretextHTML.isEmpty { out += "<p>\(pretextHTML)</p>" }
        var parts: [String] = []
        if !authorName.isEmpty {
            parts.append(authorLink.isEmpty
                ? "<b>\(escape(authorName))</b>"
                : "<b><a href=\"\(escape(authorLink))\">\(escape(authorName))</a></b>")
        }
        if !titleHTML.isEmpty {
            parts.append(titleLink.isEmpty ? "<b>\(titleHTML)</b>" : "<b><a href=\"\(escape(titleLink))\">\(titleHTML)</a></b>")
        }
        if !textHTML.isEmpty { parts.append(textHTML) }
        out += "<blockquote>" + parts.joined(separator: "<br>")
        if fields.isEmpty {
            out += "<br>"
        } else {
            var body = ""
            var short = false
            for field in fields {
                if !short { body += "<tr>" }
                body += "<td><strong>\(escape(field.title))</strong><br>\(field.valueHTML)</td>"
                short = !short && field.short
                if !short { body += "</tr>" }
            }
            out += "<table>\(body)</table>"
        }
        let footer = [footerHTML, time].filter { !$0.isEmpty }
        if !footer.isEmpty { out += "<sup>\(footer.joined(separator: " | "))</sup>" }
        return out + "</blockquote>"
    }

    /// Go's `html.EscapeString`.
    private func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "'", with: "&#39;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&#34;")
    }
}

/// MATRIX-340: the split of a message's HTML body into the body and the
/// Slack attachment cards, on made-up bodies in the exact shape that
/// mautrix-slack writes (`pkg/msgconv/blocks.go`, `slackBlocksToMatrix` and
/// `renderAttachmentFallback`).
struct SlackAttachmentSplitTests {
    typealias Field = SlackAttachmentCard.Field

    static let time = "Dec 30, 2026 18:04:05 UTC"
    private static let readingFields = [
        SlackField(title: "Written by", valueHTML: "Ada Example", short: true),
        SlackField(title: "Est. reading time", valueHTML: "11 minutes", short: true),
    ]

    private func split(_ html: String) -> SlackAttachmentSplit? {
        SlackAttachmentSplit.split(formattedBody: html)
    }

    private func onlyCard(_ html: String) throws -> SlackAttachmentCard {
        let split = try #require(split(html))
        #expect(split.mainHTML.isEmpty)
        #expect(split.cards.count == 1)
        return try #require(split.cards.first)
    }

    // MARK: The head

    /// One bold line is the title: the HTML does not tell an author line
    /// from a title line.
    @Test func anAuthorOnlyAttachmentShowsItsLineAndFields() throws {
        let attachment = SlackAttachment(authorName: "Ada Example", authorLink: "https://example.com/ada", fields: Self.readingFields)
        #expect(attachment.html == "<blockquote><b><a href=\"https://example.com/ada\">Ada Example</a></b>"
            + "<table><tr><td><strong>Written by</strong><br>Ada Example</td>"
            + "<td><strong>Est. reading time</strong><br>11 minutes</td></tr></table>"
            + "</blockquote>")
        let card = try onlyCard(attachment.html)
        #expect(card == SlackAttachmentCard(
            titleHTML: "<b><a href=\"https://example.com/ada\">Ada Example</a></b>",
            fieldRows: [[
                Field(title: "Written by", valueHTML: "Ada Example"),
                Field(title: "Est. reading time", valueHTML: "11 minutes"),
            ]]
        ))
    }

    @Test func anAuthorAndATitleAreTwoLines() throws {
        let attachment = SlackAttachment(
            authorName: "Example News",
            titleHTML: "The city opens its new library",
            titleLink: "https://news.example.com/library",
            textHTML: "Four floors and a roof garden.",
            time: Self.time
        )
        let card = try onlyCard(attachment.html)
        #expect(card.authorHTML == "<b>Example News</b>")
        #expect(card.titleHTML == "<b><a href=\"https://news.example.com/library\">The city opens its new library</a></b>")
        #expect(card.textHTML == "Four floors and a roof garden.")
        #expect(card.fieldRows.isEmpty)
        #expect(card.footerHTML == Self.time)
    }

    @Test func aTitleWithALinkAndAFooterTime() throws {
        let html = "<blockquote><b><a href=\"https://news.example.com/story\">A field guide to tide pools</a></b><br>"
            + "<sup>Example News | Dec 30, 2026 18:04:05 UTC</sup></blockquote>"
        let card = try onlyCard(html)
        #expect(card == SlackAttachmentCard(
            titleHTML: "<b><a href=\"https://news.example.com/story\">A field guide to tide pools</a></b>",
            footerHTML: "Example News | Dec 30, 2026 18:04:05 UTC"
        ))
    }

    /// The text keeps its HTML, so its links and its mention draw and work
    /// as in the body.
    @Test func theTextKeepsItsLinksAndMentions() throws {
        let text = "Ask <a href=\"https://matrix.to/#/@slack_u0example:example.com\">Ben</a> about "
            + "<a href=\"https://example.com/plan\">the plan</a> and <code>make test</code>."
        let attachment = SlackAttachment(titleHTML: "Plan review", textHTML: text, fields: Self.readingFields)
        let card = try onlyCard(attachment.html)
        #expect(card.titleHTML == "<b>Plan review</b>")
        #expect(card.textHTML == text)
    }

    @Test func aTextThatStartsBoldIsNoHeadingLine() throws {
        let attachment = SlackAttachment(textHTML: "<b>Note</b> the build is green.", fields: Self.readingFields)
        let card = try onlyCard(attachment.html)
        #expect(card.titleHTML == nil)
        #expect(card.textHTML == "<b>Note</b> the build is green.")
    }

    @Test func aNestedQuoteStaysInTheText() throws {
        let text = "Earlier:<blockquote>the old plan</blockquote>Now the new one."
        let attachment = SlackAttachment(titleHTML: "Plan", textHTML: text, time: Self.time)
        #expect(try onlyCard(attachment.html).textHTML == text)
    }

    @Test func escapedNamesAndTitlesReadBack() throws {
        let attachment = SlackAttachment(
            authorName: "Ada & Ben",
            titleHTML: "R&amp;D",
            fields: [SlackField(title: "Team <core> & \"ops\" 'two'", valueHTML: "Q&amp;A", short: false)]
        )
        let card = try onlyCard(attachment.html)
        #expect(card.authorHTML == "<b>Ada &amp; Ben</b>")
        #expect(card.fieldRows == [[Field(title: "Team <core> & \"ops\" 'two'", valueHTML: "Q&amp;A")]])
    }

    // MARK: Fields

    /// The rows are the bridge's: a short field shares its row with the
    /// field after it, also a long one, and the last short field of an odd
    /// count is alone in a row that the bridge leaves open.
    @Test func shortAndLongFieldsKeepTheBridgesRows() throws {
        let fields = [
            SlackField(title: "Status", valueHTML: "Open", short: true),
            SlackField(title: "Owner", valueHTML: "Ada", short: true),
            SlackField(title: "Summary", valueHTML: "A long value that takes the whole row.", short: false),
            SlackField(title: "Area", valueHTML: "Docs", short: true),
            SlackField(title: "Notes", valueHTML: "<a href=\"https://example.com/notes\">notes</a>", short: false),
            SlackField(title: "Size", valueHTML: "S", short: true),
            SlackField(title: "Due", valueHTML: "Friday", short: true),
            SlackField(title: "Sprint", valueHTML: "", short: true),
        ]
        let attachment = SlackAttachment(titleHTML: "Ticket 42", fields: fields, footerHTML: "Tracker", time: Self.time)
        #expect(attachment.html.hasSuffix("<tr><td><strong>Sprint</strong><br></td></table><sup>Tracker | \(Self.time)</sup></blockquote>"))
        let card = try onlyCard(attachment.html)
        #expect(card.fieldRows == [
            [Field(title: "Status", valueHTML: "Open"), Field(title: "Owner", valueHTML: "Ada")],
            [Field(title: "Summary", valueHTML: "A long value that takes the whole row.")],
            [Field(title: "Area", valueHTML: "Docs"), Field(title: "Notes", valueHTML: "<a href=\"https://example.com/notes\">notes</a>")],
            [Field(title: "Size", valueHTML: "S"), Field(title: "Due", valueHTML: "Friday")],
            [Field(title: "Sprint", valueHTML: "")],
        ])
        #expect(card.footerHTML == "Tracker | \(Self.time)")
    }

    @Test func aCellThatIsNotTheBridgesShapeIsNoCard() {
        let shapes = [
            "<td>plain</td>",
            "<td><b>Title</b><br>value</td>",
            "<td><strong>Title</strong> value</td>",
            "<td><strong><em>Title</em></strong><br>value</td>",
            "<td><strong>A</strong><br>1</td><td><strong>B</strong><br>2</td><td><strong>C</strong><br>3</td>",
        ]
        for cells in shapes {
            #expect(split("<blockquote><b>Title</b><table><tr>\(cells)</tr></table></blockquote>") == nil, "\(cells)")
        }
        #expect(split("<blockquote><b>Title</b><table></table></blockquote>") == nil)
        let thead = "<table><thead><tr><td><strong>A</strong><br>1</td></tr></thead></table>"
        #expect(split("<blockquote><b>Title</b>\(thead)</blockquote>") == nil)
    }

    // MARK: The footer

    @Test func aFooterTimeWithAnyZoneMakesACard() throws {
        let times = ["Dec 30, 2026 18:04:05 UTC", "Jan 02, 2027 09:00:00 CEST", "Jan 02, 2027 09:00:00 +03", "Jan 02, 2027 09:00:00 -0330"]
        for time in times {
            let attachment = SlackAttachment(titleHTML: "Deploy", textHTML: "Done.", time: time)
            #expect(try onlyCard(attachment.html).footerHTML == time)
        }
    }

    /// With no time, only the fields table makes the quote a card.
    @Test func aFooterWithNoTimeNeedsTheFields() throws {
        let withFields = SlackAttachment(titleHTML: "Deploy", fields: Self.readingFields, footerHTML: "Example Bot")
        #expect(try onlyCard(withFields.html).footerHTML == "Example Bot")

        let alone = SlackAttachment(titleHTML: "Deploy", textHTML: "Done.", footerHTML: "Example Bot")
        #expect(alone.html == "<blockquote><b>Deploy</b><br>Done.<br><sup>Example Bot</sup></blockquote>")
        #expect(split(alone.html) == nil)

        let wrongTime = SlackAttachment(titleHTML: "Deploy", textHTML: "Done.", footerHTML: "on Dec 30, 2026")
        #expect(split(wrongTime.html) == nil)
    }

    /// With no fields and no footer, the quote is the unfurl fallback's
    /// shape too, so it stays in the body.
    @Test func anAttachmentWithNoFieldsAndNoFooterStaysInTheBody() {
        #expect(split(SlackAttachment(authorName: "Ada Example").html) == nil)
        #expect(split(SlackAttachment(titleHTML: "Deploy", textHTML: "Done.").html) == nil)
    }

    // MARK: Pretext and order

    @Test func thePretextGoesWithItsCard() throws {
        let attachment = SlackAttachment(pretextHTML: "New ticket from <b>Ada</b>:", titleHTML: "Ticket 42", fields: Self.readingFields)
        #expect(attachment.html.hasPrefix("<p>New ticket from <b>Ada</b>:</p><blockquote>"))
        let card = try onlyCard(attachment.html)
        #expect(card.pretextHTML == "New ticket from <b>Ada</b>:")
        #expect(card.titleHTML == "<b>Ticket 42</b>")
    }

    /// The blocks, then the bridge's `<br>`, then each attachment. The body
    /// keeps the blocks and loses only that `<br>`.
    @Test func twoAttachmentsUnderTheBody() throws {
        let first = SlackAttachment(titleHTML: "First", fields: Self.readingFields)
        let second = SlackAttachment(pretextHTML: "And:", titleHTML: "Second", textHTML: "Two.", time: Self.time)
        let html = "Two reads for <a href=\"https://example.com\">today</a><br>" + first.html + second.html
        let split = try #require(split(html))
        #expect(split.mainHTML == "Two reads for <a href=\"https://example.com\">today</a>")
        #expect(split.cards.map(\.titleHTML) == ["<b>First</b>", "<b>Second</b>"])
        #expect(split.cards.map(\.pretextHTML) == [nil, "And:"])
    }

    @Test func blocksInParagraphsStayInTheBody() throws {
        let html = "<p>One</p><p>Two</p><br>" + SlackAttachment(titleHTML: "Card", fields: Self.readingFields).html
        let split = try #require(split(html))
        #expect(split.mainHTML == "<p>One</p><p>Two</p>")
        #expect(split.cards.first?.pretextHTML == nil)
    }

    /// Only quotes at the end are cards, so nothing moves past a quote that
    /// stays in the body.
    @Test func aQuoteAfterACardKeepsTheBodyAsItIs() throws {
        let card = SlackAttachment(titleHTML: "Card", fields: Self.readingFields).html
        let unfurl = "<blockquote><b>Ada</b><br>hello</blockquote>"
        #expect(split(card + unfurl) == nil)

        let split = try #require(split(unfurl + card))
        #expect(split.mainHTML == unfurl)
        #expect(split.cards.count == 1)
    }

    // MARK: Quotes that stay in the body

    @Test func aPlainQuoteIsNoCard() {
        #expect(split("<blockquote>To be or not to be</blockquote><p>Said someone.</p>") == nil)
        #expect(split("<blockquote><p>A quote</p></blockquote>") == nil)
        #expect(split("<blockquote>A quote<br><sup>1</sup></blockquote>") == nil)
        #expect(split("<blockquote>Look:<table><tr><td>1</td></tr></table></blockquote>") == nil)
        #expect(split("Hello") == nil)
        #expect(SlackAttachmentSplit.split(formattedBody: nil) == nil)
    }

    /// `IsMsgUnfurl`: the author, the message, and a link with the footer.
    @Test func aMessageUnfurlIsNoCard() {
        let unfurl = "<blockquote><b>Ada Example</b><br><p>See you at <b>noon</b></p>"
            + "<a href=\"https://chat.example.com/archives/C0EXAMPLE/p1\"><i>Posted in #general</i></a><br></blockquote>"
        #expect(split(unfurl) == nil)
        #expect(split("Look<br>" + unfurl) == nil)
        // The fallback when the unfurl has no message blocks.
        #expect(split("<blockquote><b>Ada Example</b><br>See you at noon</blockquote>") == nil)
    }

    /// The attachment blocks branch: one rendered block in each quote.
    @Test func attachmentBlocksAreNoCard() {
        #expect(split("<blockquote><sup>Posted by a bot</sup></blockquote>") == nil)
        #expect(split("<blockquote><sup>Dec 30, 2026 18:04:05 UTC</sup></blockquote>") == nil)
        let section = "<blockquote>Build report<br><table><tr><td><strong>Status</strong><br>green</td></tr></table></blockquote>"
        #expect(split(section) == nil)
    }

    @Test func brokenHTMLIsNoCard() {
        let card = SlackAttachment(titleHTML: "Card", fields: Self.readingFields).html
        let broken = [
            String(card.dropLast("</blockquote>".count)),
            card.replacingOccurrences(of: "</td>", with: ""),
            card.replacingOccurrences(of: "</strong>", with: ""),
            card.replacingOccurrences(of: "</b>", with: "</i>"),
            "<b>Unclosed " + card,
            card + "</p>",
            "a < b<br>" + card,
            "<!-- note -->" + card,
            card.replacingOccurrences(of: "<table>", with: "<table"),
        ]
        for html in broken {
            #expect(split(html) == nil, "\(html)")
        }
    }

    // MARK: The row

    @Test func theTextBodyGeometryHoldsTheSplit() {
        let html = "Hi<br>" + SlackAttachment(titleHTML: "Card", fields: Self.readingFields).html
        let text = MessageBodyGeometry(variant: "text", text: "Hi", formattedText: html)
        #expect(text.slackAttachments == SlackAttachmentSplit.split(formattedBody: html))
        #expect(text.slackAttachments?.mainHTML == "Hi")
        #expect(MessageBodyGeometry(variant: "notice", text: "Hi", formattedText: html).slackAttachments == nil)
        #expect(MessageBodyGeometry(variant: "text", text: "Hi", formattedText: "<p>Hi</p>").slackAttachments == nil)

        // The row draws the fingerprint's split; without one the HTML decides.
        #expect(SlackAttachmentSplit.split(formattedBody: html, geometry: text) == text.slackAttachments)
        let plain = MessageBodyGeometry(variant: "text", text: "Hi")
        #expect(SlackAttachmentSplit.split(formattedBody: html, geometry: plain) == nil)
        #expect(SlackAttachmentSplit.split(formattedBody: html, geometry: nil) == text.slackAttachments)
    }

    @Test func entitiesReadBack() {
        #expect(SlackHTML.unescape("a &amp; b &lt;c&gt; &#34;d&#34; &#39;e&#39; &#x41; &quot;&apos;") == "a & b <c> \"d\" 'e' A \"'")
        #expect(SlackHTML.unescape("AT&T & co &unknown;") == "AT&T & co &unknown;")
    }
}
