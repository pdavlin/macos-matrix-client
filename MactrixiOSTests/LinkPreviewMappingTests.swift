import Core
import Foundation
import MatrixRustSDK
import Models
import XCTest

/// MATRIX-338: the SDK row mapping reads the bundled link previews of a
/// message through `LazyTimelineItemProvider.debugInfo()`, once for each
/// version, and only for a remote message with a link. iOS only: the Mac
/// mapping reads none until MATRIX-339.
final class LinkPreviewMappingTests: XCTestCase {
    /// The provider of a fake item: it returns the JSON it holds and counts
    /// the reads. No initializer of its own, so it takes the SDK's.
    private final class CountingProvider: MatrixRustSDK.LazyTimelineItemProvider, @unchecked Sendable {
        var originalJson: String?
        var latestEditJson: String?
        private(set) var reads = 0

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
        let original = provider(originalJson: #"{"content": {"body": "x"}}"#)
        let (first, firstContent) = item(eventId: eventId, body: body, provider: original)
        XCTAssertTrue(firstContent.heightFingerprint(event: first).linkPreviews.isEmpty)
        XCTAssertTrue(firstContent.heightFingerprint(event: first).linkPreviews.isEmpty)
        XCTAssertEqual(original.reads, 1)

        // Slack's unfurl arrives as an edit: a new version.
        let edit = """
        {"type": "m.room.message", "content": {"body": " * x", "m.new_content": {"msgtype": "m.text", "body": "x",
          "com.beeper.linkpreviews": [{"matched_url": "https://news.example.com/story", "og:title": "A title"}]}}}
        """
        let edited = provider(originalJson: nil, latestEditJson: edit)
        let (second, secondContent) = item(eventId: eventId, body: body, isEdited: true, provider: edited)
        XCTAssertEqual(secondContent.heightFingerprint(event: second).linkPreviews.map(\.title), ["A title"])
        XCTAssertEqual(secondContent.heightFingerprint(event: second).linkPreviews.map(\.title), ["A title"])
        XCTAssertEqual(edited.reads, 1)
    }

    func testABodyWithNoLinkIsNotRead() {
        let provider = provider(originalJson: Self.json(body: "x", title: "T"))
        let (event, content) = item(body: "no link here", provider: provider)
        XCTAssertTrue(content.heightFingerprint(event: event).linkPreviews.isEmpty)
        XCTAssertEqual(provider.reads, 0)
    }

    func testALocalEchoIsNotRead() {
        let body = "https://news.example.com/story"
        let provider = provider(originalJson: Self.json(body: body, title: "T"))
        let (event, content) = item(body: body, isRemote: false, provider: provider)
        XCTAssertTrue(content.heightFingerprint(event: event).linkPreviews.isEmpty)
        XCTAssertEqual(provider.reads, 0)
    }
}
