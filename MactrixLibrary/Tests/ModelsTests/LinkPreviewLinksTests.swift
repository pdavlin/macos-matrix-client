import Foundation
@testable import Models
import Testing

/// MATRIX-341: the links of a message that get a fetched card, their keys,
/// and the hosts that the device never asks.
struct LinkPreviewLinksTests {
    private func links(
        text: String,
        html: String? = nil,
        variant: String = "text",
        bundled: [LinkPreviewCard] = []
    ) -> [String] {
        let body = MessageBodyGeometry(variant: variant, text: text, formattedText: html)
        return LinkPreviewLinks.links(in: body, bundled: bundled).map(\.absoluteString)
    }

    private func card(_ url: String, matched: String? = nil) throws -> LinkPreviewCard {
        try LinkPreviewCard(
            url: #require(URL(string: url)),
            matchedLink: matched,
            siteName: nil,
            title: "A title",
            summary: nil,
            image: nil
        )
    }

    // MARK: Selection

    @Test func thePlainBodyGivesItsLinksInOrder() {
        #expect(links(text: "See https://news.example.com/story, and http://blog.example.org/post.") == [
            "https://news.example.com/story",
            "http://blog.example.org/post",
        ])
    }

    @Test func aPlainLinkKeepsItsParenthesesAndALinkWithNoSchemeIsSkipped() {
        let text = "See https://wiki.example.com/Lamp_(desk) (and example.org/x) or <https://example.net/y>."
        #expect(links(text: text) == ["https://wiki.example.com/Lamp_(desk)", "https://example.net/y"])
    }

    @Test func theHTMLBodyGivesItsBareLinksTooInDocumentOrder() {
        let html = #"<p><em>Look</em> https://first.example.com/a?x=1&amp;y=2 then <a href="https://second.example.com/b">"#
            + #"https://not-the-target.example.com/</a> and https://third.example.com/c.</p>"#
        #expect(links(text: "Look", html: html) == [
            "https://first.example.com/a?x=1&y=2",
            "https://second.example.com/b",
            "https://third.example.com/c",
        ])
    }

    @Test func nothingInsideCodeOrPreIsRead() {
        let html = #"<p>Run <code>curl https://api.example.com/v1/x?token=abc</code> and see https://docs.example.com/a</p>"#
            + #"<pre><code>GET https://api.example.com/v1/y\n<a href="https://api.example.com/v1/z">z</a></code></pre>"#
            + #"<p>then https://docs.example.com/b</p>"#
        #expect(links(text: "Run", html: html) == ["https://docs.example.com/a", "https://docs.example.com/b"])
    }

    @Test func nothingInsideASpoilerIsRead() {
        let html = #"<p>Ending: <span data-mx-spoiler="plot"><span>see</span> https://spoiler.example.com/x "#
            + #"<a href="https://spoiler.example.com/y">y</a></span> and https://open.example.com/z</p>"#
        #expect(links(text: "Ending", html: html) == ["https://open.example.com/z"])
    }

    @Test func aPlainBodySkipsMarkdownCode() {
        let fenced = "Try this:\n```\ncurl https://api.example.com/v1/x?token=abc\n```\nor https://docs.example.com/a"
        #expect(links(text: fenced) == ["https://docs.example.com/a"])
        let inline = "Run `curl https://api.example.com/v1/y` then https://docs.example.com/b"
        #expect(links(text: inline) == ["https://docs.example.com/b"])
        let open = "Read https://docs.example.com/c\n```\nhttps://api.example.com/v1/z"
        #expect(links(text: open) == ["https://docs.example.com/c"])
        #expect(HTMLLinks.codePattern != nil)
    }

    @Test func theHTMLBodyGivesItsHrefsInsteadOfThePlainBody() {
        let html = #"<p>Read <a href="https://news.example.com/a?x=1&amp;y=2">this</a> and <a href='https://example.org/b'>that</a></p>"#
        #expect(links(text: "Read https://other.example.com/c", html: html) == [
            "https://news.example.com/a?x=1&y=2",
            "https://example.org/b",
        ])
    }

    @Test func aNoticeAndAnEmoteHaveLinksAndMediaHasNone() {
        #expect(links(text: "https://example.com/n", variant: "notice") == ["https://example.com/n"])
        #expect(links(text: "https://example.com/e", variant: "emote") == ["https://example.com/e"])
        #expect(links(text: "https://example.com/i", variant: "image").isEmpty)
    }

    @Test func atMostThreeDistinctLinks() {
        let text = "https://example.com/1 https://EXAMPLE.com/1#top https://example.com/2 https://example.com/3 https://example.com/4"
        #expect(links(text: text) == ["https://example.com/1", "https://example.com/2", "https://example.com/3"])
    }

    @Test func aBodyWithNoLinkHasNone() {
        #expect(links(text: "No links here").isEmpty)
        #expect(links(text: "", html: "<b>bold</b>").isEmpty)
    }

    @Test func matrixMusicAndOtherSchemesAreSkipped() {
        let text = [
            "https://matrix.to/#/@ada:example.org",
            "https://app.element.example.com/#/room/!room:example.org",
            "https://chat.example.com/#/user/@ada:example.org",
            "https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT",
            "https://music.apple.com/us/album/fixture/1440833098?i=1440833375",
            "mxc://example.org/media",
            "ftp://example.org/file",
            "https://example.com/kept",
        ].joined(separator: " ")
        #expect(links(text: text) == ["https://example.com/kept"])
        let html = #"<a href="mailto:ada@example.org">mail</a> <a href="https://example.com/kept">kept</a>"#
        #expect(links(text: "", html: html) == ["https://example.com/kept"])
    }

    @Test func aLinkWithABundledCardIsSkipped() throws {
        let text = "https://short.example.com/x https://www.example.com/long/y/ https://example.com/z"
        // The target with "www." and a slash, and a matched link with no scheme.
        let bundled = try [card("https://example.com/long/y"), card("https://canonical.example.com/x", matched: "short.example.com/x")]
        #expect(links(text: text, bundled: bundled) == ["https://example.com/z"])
    }

    @Test func eachBundledCardTakesOnePlace() throws {
        let text = "https://example.com/1 https://example.com/2 https://example.com/3"
        #expect(try links(text: text, bundled: [card("https://other.example.com/a")]) == ["https://example.com/1", "https://example.com/2"])
        let three = try ["a", "b", "c"].map { try card("https://other.example.com/\($0)") }
        #expect(links(text: text, bundled: three).isEmpty)
    }

    @Test func aSlackAttachmentGivesNoLink() throws {
        let html = #"See <a href="https://example.com/body">this</a><br><blockquote><b><a href="https://example.com/attachment">Card</a></b>"#
            + #"<br>Some text<br><sup>Example | Dec 31, 2026 09:15:00 UTC</sup></blockquote>"#
        let body = MessageBodyGeometry(variant: "text", text: "See this", formattedText: html)
        try #require(body.slackAttachments != nil)
        #expect(LinkPreviewLinks.links(in: body, bundled: []).map(\.absoluteString) == ["https://example.com/body"])
    }

    @Test func ownMessagesCount() {
        // No rule looks at the sender: the selection has no sender at all.
        #expect(links(text: "https://example.com/mine") == ["https://example.com/mine"])
    }

    // MARK: Keys

    @Test func theKeyLowercasesTheHostAndDropsTheFragmentAndTheUser() throws {
        let url = try #require(URL(string: "HTTPS://ada:secret@News.Example.COM:8443/Path/To?q=A#part"))
        #expect(LinkPreviewLinks.key(for: url) == "https://news.example.com:8443/Path/To?q=A")
    }

    @Test func theKeyKeepsTheQueryAndGivesAnEmptyPathASlash() throws {
        let one = try #require(URL(string: "https://video.example.com/watch?v=one"))
        let two = try #require(URL(string: "https://video.example.com/watch?v=two"))
        #expect(LinkPreviewLinks.key(for: one) != LinkPreviewLinks.key(for: two))
        let bare = try #require(URL(string: "https://example.com"))
        let slash = try #require(URL(string: "https://example.com/"))
        #expect(LinkPreviewLinks.key(for: bare) == LinkPreviewLinks.key(for: slash))
    }

    // MARK: Hosts

    @Test(arguments: [
        "localhost", "LOCALHOST.", "printer.localhost", "nas.local", "intranet", "",
        "127.0.0.1", "127.1", "0x7f.0.0.1", "2130706433", "0.0.0.0",
        "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.1.1", "169.254.169.254", "100.100.100.100",
        "[::1]", "::1", "::", "fe80::1", "fe80::1%en0", "fc00::1", "fd12:3456::1", "fec0::1",
        "::ffff:127.0.0.1", "::ffff:192.168.0.1", "::ffff:7f00:1", "1:2:3", "not:an:address",
    ])
    func aPrivateOrLocalHostIsBlocked(host: String) {
        #expect(LinkPreviewLinks.isBlockedHost(host), "\(host)")
    }

    @Test(arguments: [
        "example.com", "www.example.org", "93.184.215.14", "172.32.0.1", "100.128.0.1", "192.169.0.1",
        "2606:2800:21f:cb07:6820:80da:af6b:8b2c", "::ffff:93.184.215.14", "cafe.example", "dead.beef.example",
    ])
    func aPublicHostIsAllowed(host: String) {
        #expect(!LinkPreviewLinks.isBlockedHost(host), "\(host)")
    }

    @Test func aLinkToABlockedHostIsSkipped() {
        let text = "http://127.0.0.1:8080/admin http://[::1]/ https://user@192.168.1.1/x http://router.local/ https://example.com/ok"
        #expect(links(text: text) == ["https://example.com/ok"])
    }

    @Test func theHrefPatternCompiles() {
        #expect(HTMLLinks.hrefPattern != nil)
        #expect(HTMLLinks.links(in: "<p>https://example.com/a</p>") == ["https://example.com/a"])
    }

    // MARK: Rows

    @Test func aRowIsMeasuredAgainOnlyForItsOwnLinks() throws {
        func row(_ text: String) -> TimelineRow {
            .message(
                uniqueId: UUID().uuidString,
                event: MockEventTimelineItem(),
                kind: .text,
                heightFingerprint: TimelineRowHeightFingerprint(
                    body: MessageBodyGeometry(variant: "text", text: text),
                    senderName: "Ada",
                    reactions: ReactionStripGeometry(pills: [], hasReadReceipts: false)
                )
            )
        }
        let url = try #require(URL(string: "https://news.example.com/story"))
        let key = try #require(LinkPreviewLinks.key(for: url))
        #expect(row("Read https://NEWS.example.com/story#top").mayShowFetchedLinkPreview(ofAnyOf: [key]))
        #expect(!row("Read https://news.example.com/other").mayShowFetchedLinkPreview(ofAnyOf: [key]))
        #expect(!row("No link").mayShowFetchedLinkPreview(ofAnyOf: [key]))
    }

    @Test func aRegroupedOrQuotedRowKeepsItsLinks() {
        let fingerprint = TimelineRowHeightFingerprint(
            body: MessageBodyGeometry(variant: "text", text: "https://news.example.com/story"),
            senderName: "Ada",
            reactions: ReactionStripGeometry(pills: [], hasReadReceipts: false)
        )
        #expect(fingerprint.fetchableLinks.map(\.absoluteString) == ["https://news.example.com/story"])
        let regrouped = fingerprint.with(grouping: TimelineRowGrouping(isContinuation: true, gap: .none))
        #expect(regrouped.fetchableLinks == fingerprint.fetchableLinks)
        #expect(fingerprint.with(replyQuote: .placeholder).fetchableLinks == fingerprint.fetchableLinks)
    }
}
