import Foundation

/// A Slack attachment that mautrix-slack wrote into a message's HTML body
/// (MATRIX-340): an app unfurl with fields, a bot attachment, an attachment
/// that is no plain link unfurl. The row draws it as a card under the body.
///
/// The parts are HTML from the body, as the bridge wrote them, so links and
/// mentions keep working when the formatter draws them.
public struct SlackAttachmentCard: Equatable, Hashable, Sendable {
    /// One field of the fields table: `<td><strong>title</strong><br>value</td>`.
    public struct Field: Equatable, Hashable, Sendable {
        /// The title as plain text. The bridge escapes it, and the split reads
        /// the entities back. Can be empty.
        public let title: String
        /// The value as HTML (the bridge's mrkdwn render). Can be empty.
        public let valueHTML: String

        public init(title: String, valueHTML: String) {
            self.title = title
            self.valueHTML = valueHTML
        }
    }

    /// The pretext, the HTML of the `<p>` just before the quote. Slack draws
    /// it over the attachment.
    public let pretextHTML: String?
    /// The author line, `<b>name</b>` or `<b><a href>name</a></b>`.
    public let authorHTML: String?
    /// The title line, `<b>title</b>` or `<b><a href>title</a></b>`. A quote
    /// with one bold line has that line here: the HTML does not tell an
    /// author from a title.
    public let titleHTML: String?
    /// The text, or the fallback text when the attachment has no text.
    public let textHTML: String?
    /// The fields, one row for each `<tr>` of the table: two cells for a
    /// short field and the field after it, one cell for a long field (or for
    /// the last short field of an odd count). The bridge decides the rows.
    public let fieldRows: [[Field]]
    /// The HTML of the `<sup>` footer: the footer text, the time, or both
    /// with " | " between them.
    public let footerHTML: String?

    public init(
        pretextHTML: String? = nil,
        authorHTML: String? = nil,
        titleHTML: String? = nil,
        textHTML: String? = nil,
        fieldRows: [[Field]] = [],
        footerHTML: String? = nil
    ) {
        self.pretextHTML = pretextHTML
        self.authorHTML = authorHTML
        self.titleHTML = titleHTML
        self.textHTML = textHTML
        self.fieldRows = fieldRows
        self.footerHTML = footerHTML
    }

    func with(pretextHTML: String) -> SlackAttachmentCard {
        SlackAttachmentCard(
            pretextHTML: pretextHTML,
            authorHTML: authorHTML,
            titleHTML: titleHTML,
            textHTML: textHTML,
            fieldRows: fieldRows,
            footerHTML: footerHTML
        )
    }
}

/// A message's HTML body, split into the body that the formatter draws and
/// the Slack attachment cards under it (MATRIX-340).
///
/// **The rule.** mautrix-slack (`pkg/msgconv/blocks.go`,
/// `slackBlocksToMatrix`, the last branch) writes such an attachment as
/// `[<p>pretext</p>]<blockquote>head (<table>fields</table> | <br>)[<sup>footer</sup>]</blockquote>`,
/// where the head is `renderAttachmentFallback`: the author (`<b>…</b>`),
/// the title (`<b>…</b>`) and the text, joined by `<br>`.
///
/// **What the app reads.** The SDK sanitizes each timeline body before the
/// app gets it (matrix-sdk-ui `timeline/event_item/content/message.rs`,
/// ruma-html `sanitize_html` in `HtmlSanitizerMode::Compat`: html5ever
/// parses the HTML and serializes it again). That puts the rows in a
/// `<tbody>`, closes the last `<tr>` that the bridge leaves open, and writes
/// the bridge's `&#39;` and `&#34;` as plain `'` and `"`. The split reads
/// both forms: the sanitized one, and the bridge's own.
///
/// The split takes such quotes off the end of the body, one after the
/// other, and stops at the first node that is not one. A quote is a card
/// only if one of these holds:
///
/// - it has a fields table (its rows in one `<tbody>`, or right in the
///   `<table>`) whose every cell is
///   `<td><strong>title</strong><br>value</td>`, with one or two cells in
///   each row and a title with no tags, or
/// - it ends in a `<sup>` footer that ends in the bridge's time,
///   `Jan 02, 2006 15:04:05 MST` (the zone can also be numeric, `+03`).
///
/// The head holds no table and no `<sup>`, and does not end in `<br>`. A
/// plain quote, a message unfurl (`<b>name</b><br>…<a><i>…</i></a><br>`) and
/// an attachment block (`<blockquote>` + one rendered block) have neither a
/// fields table nor the footer time, so they stay in the body. The one known
/// overlap: a section block with fields and no text, in an attachment's
/// blocks, can give the same table; it then draws as a card with the same
/// fields.
///
/// The rule reads the HTML alone, and not the sender: a message from the
/// account's own Slack double puppet has a Matrix sender, and the row knows
/// no room network.
///
/// **No loss.** The whole body must be well-formed (`SlackHTML`). On any
/// fault, or with no card, the split is nil and the body renders as before.
/// A card holds every part of its quote. The body keeps all else, less the
/// one `<br>` that the bridge puts between the blocks and the attachments.
public struct SlackAttachmentSplit: Equatable, Hashable, Sendable {
    /// The body before the cards. Empty when the message is only cards.
    public let mainHTML: String
    /// The cards, in the order of the body. Never empty.
    public let cards: [SlackAttachmentCard]

    public init(mainHTML: String, cards: [SlackAttachmentCard]) {
        self.mainHTML = mainHTML
        self.cards = cards
    }

    /// The split of the row: the one of the row's height fingerprint for a
    /// `"text"` body, so the measured row and the drawn row read one split.
    /// Without it, as in the edit history, the HTML body decides.
    public static func split(formattedBody: String?, geometry: MessageBodyGeometry?) -> SlackAttachmentSplit? {
        if let geometry, geometry.variant == "text" {
            return geometry.slackAttachments
        }
        return split(formattedBody: formattedBody)
    }

    /// The split of an HTML body, or nil if it has no Slack attachment card.
    /// Cheap for most bodies: a body with no `<blockquote>`, or with no
    /// `<table>` and no `<sup>`, is not read.
    public static func split(formattedBody html: String?) -> SlackAttachmentSplit? {
        guard let html, html.contains("<blockquote>"), html.contains("<table>") || html.contains("<sup>"),
              let nodes = SlackHTML.parse(html)
        else { return nil }

        var end = nodes.count
        var cards: [SlackAttachmentCard] = []
        while end > 0, let quote = nodes[end - 1].element(named: "blockquote"), let card = card(quote, in: html) {
            end -= 1
            if end > 0, let pretext = nodes[end - 1].element(named: "p") {
                end -= 1
                cards.insert(card.with(pretextHTML: String(html[pretext.inner])), at: 0)
            } else {
                cards.insert(card, at: 0)
            }
        }
        guard !cards.isEmpty else { return nil }
        // The one `<br>` that the bridge puts between the blocks and the
        // attachments. Any other `<br>` is the sender's, and stays.
        if end > 0, nodes[end - 1].isVoid(named: "br") {
            end -= 1
        }
        let main = end == 0 ? "" : String(html[html.startIndex ..< nodes[end - 1].range.upperBound])
        let isBlank = main.allSatisfy(\.isWhitespace)
        return SlackAttachmentSplit(mainHTML: isBlank ? "" : main, cards: cards)
    }

    // MARK: - One quote

    private static let headExclusions: Set<String> = ["table", "thead", "tbody", "tfoot", "sup", "tr", "td"]

    /// The card of one `<blockquote>`, or nil if it is not the bridge's
    /// attachment shape.
    private static func card(_ quote: SlackHTML.Element, in html: String) -> SlackAttachmentCard? {
        var nodes = quote.children[...]
        var footer: String?
        if let sup = nodes.last?.element(named: "sup") {
            footer = String(html[sup.inner])
            nodes = nodes.dropLast()
        }
        var rows: [[SlackAttachmentCard.Field]] = []
        if let table = nodes.last?.element(named: "table") {
            guard let read = fieldRows(table, in: html) else { return nil }
            rows = read
            nodes = nodes.dropLast()
        } else if nodes.last?.isVoid(named: "br") == true {
            nodes = nodes.dropLast()
        } else {
            return nil
        }
        guard !rows.isEmpty || footer.map(endsInSlackTime) == true else { return nil }
        guard let head = head(nodes, in: html) else { return nil }
        return SlackAttachmentCard(
            authorHTML: head.author,
            titleHTML: head.title,
            textHTML: head.text,
            fieldRows: rows,
            footerHTML: footer
        )
    }

    private struct Head {
        var author: String?
        var title: String?
        var text: String?
    }

    /// The author, the title and the text of `renderAttachmentFallback`:
    /// up to two leading `<b>` lines, each followed by `<br>` or the end,
    /// then the text.
    private static func head(_ nodes: ArraySlice<SlackHTML.Node>, in html: String) -> Head? {
        for node in nodes {
            guard case let .element(element) = node else { continue }
            if headExclusions.contains(element.name) || element.contains(anyOf: headExclusions) { return nil }
        }
        // The bridge joins the parts with `<br>` and ends none with it.
        if nodes.last?.isVoid(named: "br") == true { return nil }

        var lines: [String] = []
        var index = nodes.startIndex
        while lines.count < 2, index < nodes.endIndex, let bold = nodes[index].element(named: "b") {
            let next = nodes.index(after: index)
            if next == nodes.endIndex {
                lines.append(String(html[bold.outer]))
                index = next
            } else if nodes[next].isVoid(named: "br") {
                lines.append(String(html[bold.outer]))
                index = nodes.index(after: next)
            } else {
                break
            }
        }
        var head = Head()
        if lines.count == 2 {
            head.author = lines[0]
            head.title = lines[1]
        } else {
            head.title = lines.first
        }
        if index < nodes.endIndex, let last = nodes.last {
            let text = String(html[nodes[index].range.lowerBound ..< last.range.upperBound])
            head.text = text.allSatisfy(\.isWhitespace) ? nil : text
        }
        return head
    }

    /// The rows of the fields table, or nil if any part is not the bridge's
    /// shape. The rows are in one `<tbody>`, as the SDK's sanitizer writes
    /// them (html5ever adds it), or right in the `<table>`, as the bridge
    /// writes them. No `<thead>` and no `<tfoot>`.
    private static func fieldRows(_ table: SlackHTML.Element, in html: String) -> [[SlackAttachmentCard.Field]]? {
        var rowNodes = table.children
        if rowNodes.count == 1, let body = rowNodes[0].element(named: "tbody") {
            rowNodes = body.children
        }
        var rows: [[SlackAttachmentCard.Field]] = []
        for node in rowNodes {
            guard let row = node.element(named: "tr"), (1 ... 2).contains(row.children.count) else { return nil }
            var fields: [SlackAttachmentCard.Field] = []
            for cell in row.children {
                guard let cell = cell.element(named: "td"), let field = field(cell, in: html) else { return nil }
                fields.append(field)
            }
            rows.append(fields)
        }
        return rows.isEmpty ? nil : rows
    }

    /// `<td><strong>title</strong><br>value</td>`, with a title of text only.
    private static func field(_ cell: SlackHTML.Element, in html: String) -> SlackAttachmentCard.Field? {
        let children = cell.children
        guard children.count >= 2,
              let strong = children[0].element(named: "strong"),
              strong.children.allSatisfy(\.isText),
              children[1].isVoid(named: "br")
        else { return nil }
        let valueStart = children[1].range.upperBound
        return SlackAttachmentCard.Field(
            title: SlackHTML.unescape(html[strong.inner]),
            valueHTML: String(html[valueStart ..< cell.inner.upperBound])
        )
    }

    /// Go's `Jan 02, 2006 15:04:05 MST` at the end of the footer, alone or
    /// after " | ". The zone is letters, or a sign and digits.
    private static let slackTime: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?:^| \| )[A-Z][a-z]{2} [0-9]{2}, [0-9]{4} [0-9]{2}:[0-9]{2}:[0-9]{2} (?:[A-Za-z]{1,6}|[+-][0-9]{2,4})$"#
    )

    static func endsInSlackTime(_ footer: String) -> Bool {
        guard let slackTime else { return false }
        return slackTime.firstMatch(in: footer, range: NSRange(footer.startIndex..., in: footer)) != nil
    }
}
