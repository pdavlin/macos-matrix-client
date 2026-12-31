import Core
import Foundation
import MatrixRustSDK
import Models
import XCTest

/// MATRIX-338: the SDK row mapping reads the bundled link previews of a
/// message through `LazyTimelineItemProvider.debugInfo()`, once for each
/// version (each distinct `latestJson()`), and only for a remote message
/// with a link. iOS only: the Mac mapping reads none until MATRIX-339.
final class LinkPreviewMappingTests: XCTestCase {
    /// The provider of a fake item: it returns the JSON it holds, as the SDK
    /// does (`latestJson()` is the latest edit, else the original), and
    /// counts the full reads. No initializer of its own, so it takes the
    /// SDK's.
    private final class CountingProvider: MatrixRustSDK.LazyTimelineItemProvider, @unchecked Sendable {
        var originalJson: String?
        var latestEditJson: String?
        private(set) var reads = 0
        private(set) var keyReads = 0

        override func latestJson() -> String? {
            keyReads += 1
            return latestEditJson ?? originalJson
        }

        override func debugInfo() -> MatrixRustSDK.EventTimelineItemDebugInfo {
            reads += 1
            return MatrixRustSDK.EventTimelineItemDebugInfo(model: "", originalJson: originalJson, latestEditJson: latestEditJson)
        }
    }

    private func provider(originalJson: String?, latestEditJson: String? = nil) -> CountingProvider {
        let provider = CountingProvider(noHandle: .init())
        provider.originalJson = originalJson
        provider.latestEditJson = latestEditJson
        return provider
    }

    private static func json(body: String, title: String) -> String {
        """
        {"type": "m.room.message", "content": {"msgtype": "m.text", "body": "\(body)",
          "com.beeper.linkpreviews": [{"matched_url": "https://news.example.com/story", "og:title": "\(title)"}]}}
        """
    }

    /// An edit event whose new content has a card for each title, with the
    /// same text.
    private static func edit(titles: [String]) -> String {
        let previews = titles.enumerated().map { index, title in
            #"{"matched_url": "https://news\#(index).example.com/story", "og:title": "\#(title)"}"#
        }
        return """
        {"type": "m.room.message", "content": {"body": " * x", "m.new_content": {"msgtype": "m.text", "body": "x",
          "com.beeper.linkpreviews": [\(previews.joined(separator: ", "))]}}}
        """
    }

    private func titles(_ content: MatrixRustSDK.MsgLikeContent, _ event: MatrixRustSDK.EventTimelineItem) -> [String?] {
        content.heightFingerprint(event: event).linkPreviews.map(\.title)
    }

    private func item(
        eventId: String = "$\(UUID().uuidString)",
        body: String,
        isEdited: Bool = false,
        isRemote: Bool = true,
        provider: CountingProvider
    ) -> (MatrixRustSDK.EventTimelineItem, MatrixRustSDK.MsgLikeContent) {
        let content = MatrixRustSDK.MsgLikeContent(
            kind: .message(content: MatrixRustSDK.MessageContent(
                msgType: .text(content: MatrixRustSDK.TextMessageContent(body: body, formatted: nil)),
                body: body,
                isEdited: isEdited,
                mentions: nil
            )),
            inReplyTo: nil,
            threadRoot: nil,
            threadSummary: nil
        )
        let item = MatrixRustSDK.EventTimelineItem(
            isRemote: isRemote,
            eventOrTransactionId: isRemote ? .eventId(eventId: eventId) : .transactionId(transactionId: eventId),
            sender: "@slack_bot:example.org",
            senderProfile: .unavailable,
            forwarder: nil,
            forwarderProfile: nil,
            isOwn: false,
            isEditable: false,
            content: .msgLike(content: content),
            reactions: [],
            eventTypeRaw: nil,
            timestamp: 1_700_000_000_000,
            localSendState: nil,
            editSendState: nil,
            redactionSendState: nil,
            redactionReason: nil,
            localCreatedAt: nil,
            readReceipts: [:],
            origin: nil,
            canBeRepliedTo: true,
            lazyProvider: provider
        )
        return (item, content)
    }

    func testAMessageWithALinkGetsItsCardsOnceForEachVersion() {
        let body = "New post: https://news.example.com/story"
        let eventId = "$\(UUID().uuidString)"
        let source = provider(originalJson: #"{"content": {"body": "x"}}"#)
        let (original, originalContent) = item(eventId: eventId, body: body, provider: source)
        XCTAssertEqual(titles(originalContent, original), [])
        XCTAssertEqual(titles(originalContent, original), [])
        XCTAssertEqual(source.reads, 1)
        XCTAssertEqual(source.keyReads, 2)

        // Slack's unfurl arrives as an edit: a new version.
        source.latestEditJson = Self.edit(titles: ["First"])
        let (edited, editedContent) = item(eventId: eventId, body: body, isEdited: true, provider: source)
        XCTAssertEqual(titles(editedContent, edited), ["First"])
        XCTAssertEqual(titles(editedContent, edited), ["First"])
        XCTAssertEqual(source.reads, 2)
    }

    /// Slack unfurls a second link in a second edit with the same text.
    func testASecondEditWithTheSameTextAndNewPreviewsIsANewVersion() {
        let body = "Two: https://news0.example.com/story https://news1.example.com/story"
        let eventId = "$\(UUID().uuidString)"
        let source = provider(originalJson: nil, latestEditJson: Self.edit(titles: ["First"]))
        let (event, content) = item(eventId: eventId, body: body, isEdited: true, provider: source)
        XCTAssertEqual(titles(content, event), ["First"])
        source.latestEditJson = Self.edit(titles: ["First", "Second"])
        XCTAssertEqual(titles(content, event), ["First", "Second"])
        XCTAssertEqual(titles(content, event), ["First", "Second"])
        XCTAssertEqual(source.reads, 2)
    }

    /// A Slack user removes the unfurl: the edit has no previews.
    func testAnEditThatRemovesThePreviewsRemovesTheCards() {
        let body = "https://news0.example.com/story"
        let eventId = "$\(UUID().uuidString)"
        let source = provider(originalJson: nil, latestEditJson: Self.edit(titles: ["First"]))
        let (event, content) = item(eventId: eventId, body: body, isEdited: true, provider: source)
        XCTAssertEqual(titles(content, event), ["First"])
        source.latestEditJson = Self.edit(titles: [])
        XCTAssertEqual(titles(content, event), [])
        XCTAssertEqual(source.reads, 2)
    }

    func testABodyWithNoLinkIsNotRead() {
        let provider = provider(originalJson: Self.json(body: "x", title: "T"))
        let (event, content) = item(body: "no link here", provider: provider)
        XCTAssertTrue(content.heightFingerprint(event: event).linkPreviews.isEmpty)
        XCTAssertEqual(provider.reads, 0)
        XCTAssertEqual(provider.keyReads, 0)
    }

    func testALocalEchoIsNotRead() {
        let body = "https://news.example.com/story"
        let provider = provider(originalJson: Self.json(body: body, title: "T"))
        let (event, content) = item(body: body, isRemote: false, provider: provider)
        XCTAssertTrue(content.heightFingerprint(event: event).linkPreviews.isEmpty)
        XCTAssertEqual(provider.reads, 0)
        XCTAssertEqual(provider.keyReads, 0)
    }
}
