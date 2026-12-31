import Foundation
@testable import Models
import Testing

/// MATRIX-338: the bundled link previews of a message event (MSC4095), as
/// mautrix-slack sends them, read into the cards under the message.
struct LinkPreviewParserTests {
    private func fixture(_ name: String) throws -> String {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/LinkPreviews"))
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func cards(_ original: String, edit: String? = nil) throws -> [LinkPreviewCard] {
        try LinkPreviewParser.cards(originalJSON: fixture(original), latestEditJSON: edit.map(fixture))
    }

    // MARK: Content

    @Test func aPlainPreviewIsACardWithItsImage() throws {
        let cards = try cards("plain")
        #expect(try cards == [
            LinkPreviewCard(
                url: #require(URL(string: "https://video.example.com/watch?v=abc")),
                matchedLink: "https://video.example.com/watch?v=abc",
                siteName: "Example Video",
                title: "How the harbor lights are made",
                summary: "A short film about the glass works by the sea.",
                image: LinkPreviewImage(source: .plain(mxc: "mxc://example.org/harbor"), width: 1280, height: 720)
            ),
        ])
    }

    @Test func theLatestEditsNewContentHasThePreviews() throws {
        #expect(try cards("edit-original").isEmpty)
        let cards = try cards("edit-original", edit: "edit-latest")
        #expect(cards.map(\.title) == ["The city opens its new library on the river"])
        #expect(cards.first?.url.absoluteString == "https://news.example.com/story")
        #expect(cards.first?.image == nil)
    }

    @Test func anEditWithNoPreviewsRemovesThem() throws {
        let edit = """
        {"type": "m.room.message", "content": {"body": " * x", "m.new_content": {"body": "x"}}}
        """
        let cards = try LinkPreviewParser.cards(originalJSON: fixture("plain"), latestEditJSON: edit)
        #expect(cards.isEmpty)
    }

    /// An edit that the SDK could not decrypt has no new content: the
    /// original's previews stay.
    @Test func anUndecryptedEditKeepsTheOriginal() throws {
        let cards = try cards("plain", edit: "edit-undecrypted")
        #expect(cards.map(\.title) == ["How the harbor lights are made"])
    }

    @Test func anEncryptedImageIsAFileForTheMediaSource() throws {
        let card = try #require(try cards("encrypted").first)
        let image = try #require(card.image)
        #expect(image.key == "mxc://example.org/tidepool")
        #expect(image.width == 600 && image.height == 400)
        guard case let .encrypted(mxc, json) = image.source else {
            Issue.record("expected an encrypted source, got \(image.source)")
            return
        }
        #expect(mxc == "mxc://example.org/tidepool")
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let file = try #require(object["file"] as? [String: Any])
        #expect(object.keys.sorted() == ["file"])
        #expect(file["url"] as? String == "mxc://example.org/tidepool")
        #expect(file["v"] as? String == "v2")
        #expect((file["key"] as? [String: Any])?["alg"] as? String == "A256CTR")
        #expect(file["iv"] as? String == "X85+XgHN+HEAAAAAAAAAAA")
    }

    // MARK: Entries

    @Test func entriesWithNothingToShowAreSkipped() throws {
        let cards = try cards("missing-fields")
        // a: no text, no image. b: blank text. "No link at all": no URL.
        // The open web image is no image, but the entry has a title.
        #expect(cards.map(\.url.host) == ["c.example.com", "d.example.com", "e.example.com"])
        #expect(cards[0].summary == "Only a description." && cards[0].title == nil && cards[0].image == nil)
        #expect(cards[1].image?.source == .plain(mxc: "mxc://example.org/only-image"))
        #expect(cards[1].image?.width == nil && cards[1].image?.height == nil)
        #expect(cards[2].image == nil && cards[2].title == "Image on the open web")
    }

    /// The tap target is the first web URL of `og:url` and the matched URL.
    /// An entry with neither is dropped.
    @Test func anEntryWithNoWebURLIsDropped() throws {
        let cards = try cards("bad-url")
        #expect(cards.map(\.title) == ["Bad canonical", "Upper case scheme"])
        #expect(cards.first?.url.absoluteString == "https://ok.example.com/")
    }

    /// MSC4095 and Ruma allow a matched URL with no scheme. It is no target,
    /// and the entry stays if `og:url` is one.
    @Test func aMatchedURLWithNoSchemeIsAllowed() {
        let json = """
        {"content": {"m.url_previews": [
            {"matrix:matched_url": "example.com/support", "og:url": "https://example.com/support/", "og:title": "Support"},
            {"matrix:matched_url": "example.com/other", "og:title": "No target"},
            {"matrix:matched_url": "example.com/bad", "og:url": "javascript:alert(1)", "og:title": "Bad target"}
        ]}}
        """
        let cards = LinkPreviewParser.cards(originalJSON: json, latestEditJSON: nil)
        #expect(cards.map(\.title) == ["Support"])
        #expect(cards.first?.url.absoluteString == "https://example.com/support/")
    }

    @Test func og_urlIsTheTargetAndTheMatchedURLTheFallback() {
        let json = """
        {"content": {"com.beeper.linkpreviews": [
            {"matched_url": "https://short.example.com/x", "og:url": "https://www.example.com/long/x", "og:title": "T"},
            {"matched_url": "https://short.example.com/y", "og:title": "U"}
        ]}}
        """
        let cards = LinkPreviewParser.cards(originalJSON: json, latestEditJSON: nil)
        #expect(cards.map(\.url.absoluteString) == ["https://www.example.com/long/x", "https://short.example.com/y"])
        #expect(cards.map(\.siteLabel) == ["example.com", "short.example.com"])
        // MATRIX-341: the matched link stays, so a fetched card skips it.
        #expect(cards.map(\.matchedLink) == ["https://short.example.com/x", "https://short.example.com/y"])
    }

    @Test func sizesAreIntegersOrNumericStrings() throws {
        let images = try cards("stringly-ints").map(\.image)
        #expect(images.map { $0?.width } == [640, nil, 480])
        #expect(images.map { $0?.height } == [360, nil, 270])
        #expect(images.allSatisfy { $0 != nil })
    }

    /// Zero, a fraction and a bool are no size, and a size needs both sides.
    @Test func otherSizesAreNoSize() {
        for (width, height) in [("0", "100"), ("300.5", "100"), ("true", "100"), ("300", "null")] {
            let json = """
            {"content": {"com.beeper.linkpreviews": [{"matched_url": "https://a.example.com/",
              "og:image": "mxc://example.org/a", "og:image:width": \(width), "og:image:height": \(height)}]}}
            """
            let image = LinkPreviewParser.cards(originalJSON: json, latestEditJSON: nil).first?.image
            #expect(image != nil)
            #expect(image?.width == nil && image?.height == nil, "\(width) by \(height)")
        }
    }

    @Test func theStableKeyWinsAndThreeCardsAtMost() throws {
        let cards = try cards("many")
        #expect(cards.map(\.title) == ["One", "Two", "Three"])
        #expect(LinkPreviewParser.maxCards == 3)
    }

    @Test func junkIsNoCards() {
        let junk: [String?] = [
            nil,
            "",
            "not json",
            "[1, 2]",
            "{\"content\": 4}",
            "{\"content\": {\"com.beeper.linkpreviews\": \"x\"}}",
            "{\"content\": {\"com.beeper.linkpreviews\": [1, null, true]}}",
            "{\"content\": {\"com.beeper.linkpreviews\": [{\"matched_url\": 5, \"og:title\": 7}]}}",
        ]
        for json in junk {
            #expect(LinkPreviewParser.cards(originalJSON: json, latestEditJSON: json).isEmpty)
        }
    }

    // MARK: Card

    @Test func theAccessibilityLabelNamesTheSiteAndTheTitle() throws {
        let card = try #require(try cards("plain").first)
        #expect(card.accessibilityLabel == "Link preview: Example Video, How the harbor lights are made")
        let summaryOnly = try LinkPreviewCard(
            url: #require(URL(string: "https://www.example.com/")),
            siteName: nil,
            title: nil,
            summary: "Text",
            image: nil
        )
        #expect(summaryOnly.accessibilityLabel == "Link preview: example.com, Text")
    }

    @Test func theImageBoxTakesTheImagesShapeUpToTheMaximum() {
        let wide = LinkPreviewImage(source: .plain(mxc: "mxc://e/w"), width: 1280, height: 720)
        #expect(wide.boxHeight(forWidth: 320, minHeight: 60, maxHeight: 200) == 180)
        let tall = LinkPreviewImage(source: .plain(mxc: "mxc://e/t"), width: 400, height: 800)
        #expect(tall.boxHeight(forWidth: 320, minHeight: 60, maxHeight: 200) == 200)
        let unknown = LinkPreviewImage(source: .plain(mxc: "mxc://e/u"), width: nil, height: nil)
        #expect(unknown.boxHeight(forWidth: 320, minHeight: 60, maxHeight: 200) == 200)
        #expect(unknown.boxHeight(forWidth: 0, minHeight: 60, maxHeight: 200) == 0)
    }

    /// A very wide image (4000 by 1) gets the minimum box, not a 0 pt one.
    @Test func theImageBoxHasAMinimumHeight() {
        let strip = LinkPreviewImage(source: .plain(mxc: "mxc://e/s"), width: 4000, height: 1)
        #expect(strip.boxHeight(forWidth: 320, minHeight: 60, maxHeight: 200) == 60)
    }

    // MARK: Cache

    @Test func theCacheReadsOnceForEachVersion() {
        let cache = LinkPreviewCardCache(capacity: 4)
        var reads = 0
        let read: () -> [LinkPreviewCard] = {
            reads += 1
            return []
        }
        let first = LinkPreviewCardCache.Key(eventId: "$a", latestJSON: "{\"content\": {}}")
        let edited = LinkPreviewCardCache.Key(eventId: "$a", latestJSON: "{\"content\": {\"m.new_content\": {}}}")
        #expect(first == LinkPreviewCardCache.Key(eventId: "$a", latestJSON: "{\"content\": {}}"))
        _ = cache.cards(for: first, read: read)
        _ = cache.cards(for: first, read: read)
        #expect(reads == 1)
        _ = cache.cards(for: edited, read: read)
        #expect(reads == 2)
        for index in 0 ..< 6 {
            _ = cache.cards(for: .init(eventId: "$\(index)", latestJSON: nil), read: read)
        }
        #expect(cache.count <= 4)
    }

    @Test func onlyABodyWithALinkIsRead() {
        #expect(LinkPreviewCardCache.mayHoldLink(body: "see https://example.com", formattedBody: nil))
        #expect(LinkPreviewCardCache.mayHoldLink(body: "see this", formattedBody: "<a href=\"HTTP://example.com\">this</a>"))
        #expect(!LinkPreviewCardCache.mayHoldLink(body: "no link", formattedBody: "<b>no link</b>"))
    }
}
