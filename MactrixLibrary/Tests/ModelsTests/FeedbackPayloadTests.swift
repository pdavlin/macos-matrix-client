import Foundation
@testable import Models
import Testing

/// MATRIX-331: the body of `POST /round/v1/feedback`, and the rules that
/// keep it inside the server's limits.
struct FeedbackPayloadTests {
    static let account = FeedbackAccount(userID: "@patrick:davlin.io", deviceID: "DEVICE")
    static let app = AnalyticsAppContext(platform: .mac, appVersion: "1.0", build: "165", osVersion: "27.2")
    static let id = UUID(uuid: (1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16))
    static let date = Date(timeIntervalSince1970: 1_767_000_000)
    static let session = UUID()

    /// A small PNG: the signature and some bytes.
    static let png = FeedbackPayload.pngSignature + Data(repeating: 7, count: 100)

    static let context = FeedbackContext(
        screen: .room,
        roomID: AnalyticsID("!room:davlin.io"),
        filter: .unread,
        rail: .space("!space:davlin.io"),
        window: .main,
        syncState: .running
    )

    static func draft(_ text: String = "The list jumps when a message arrives.", screenshot: Data? = png) -> FeedbackDraft {
        FeedbackDraft(text: text, screenshotPNG: screenshot, context: context)
    }

    static func events(_ count: Int) -> [AnalyticsRecord] {
        (0 ..< count).map { index in
            AnalyticsRecord(.searchOpenResult(index: index), at: date.addingTimeInterval(Double(index)), sessionID: session)
        }
    }

    static func body(_ draft: FeedbackDraft = draft(), events: [AnalyticsRecord] = []) -> Data? {
        FeedbackPayload.body(FeedbackEnvelope(id: id, date: date, account: account, app: app), draft: draft, recentEvents: events)
    }

    static func object(_ body: Data?) throws -> [String: Any] {
        let body = try #require(body)
        return try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }

    @Test func theBodyHasTheAPIShape() throws {
        let object = try Self.object(Self.body(events: Self.events(3)))
        #expect(object["id"] as? String == "01020304-0506-0708-090a-0b0c0d0e0f10")
        #expect(object["ts"] as? Int64 == 1_767_000_000_000)
        #expect(object["device_id"] as? String == "DEVICE")
        #expect(object["platform"] as? String == "mac")
        #expect(object["app_version"] as? String == "1.0")
        #expect(object["build"] as? String == "165")
        #expect(object["os_version"] as? String == "27.2")
        #expect(object["text"] as? String == "The list jumps when a message arrives.")
        let context = try #require(object["context"] as? [String: Any])
        #expect(context as NSDictionary == [
            "screen": "room",
            "room_id": "!room:davlin.io",
            "filter": "unread",
            "rail": "space",
            "space_id": "!space:davlin.io",
            "window": "main",
            "sync_state": "running",
        ] as NSDictionary)
        #expect((object["recent_events"] as? [[String: Any]])?.count == 3)
        let screenshot = try #require(object["screenshot_png_base64"] as? String)
        #expect(Data(base64Encoded: screenshot) == Self.png)
    }

    /// The newest 200 events go, oldest first.
    @Test func recentEventsAreTheNewestTwoHundred() throws {
        let events = Self.events(250)
        let object = try Self.object(Self.body(events: events))
        let sent = try #require(object["recent_events"] as? [[String: Any]])
        #expect(sent.count == 200)
        #expect(sent.first?["id"] as? String == events[50].id.uuidString.lowercased())
        #expect(sent.last?["id"] as? String == events[249].id.uuidString.lowercased())
    }

    /// One bad event would refuse the whole report: it is left out.
    @Test func anEventThatBreaksARuleIsLeftOut() throws {
        var events = Self.events(2)
        events.append(AnalyticsRecord(ts: 0, sessionID: Self.session, name: "Bad Name", props: [:]))
        let object = try Self.object(Self.body(events: events))
        #expect((object["recent_events"] as? [[String: Any]])?.count == 2)
    }

    @Test func noScreenshotHasNoKey() throws {
        let object = try Self.object(Self.body(Self.draft(screenshot: nil)))
        #expect(object["screenshot_png_base64"] == nil)
    }

    /// Not a PNG, or over 8 MiB decoded: no screenshot. 8 MiB is taken.
    @Test func theScreenshotRules() throws {
        let notPNG = Data(repeating: 1, count: 100)
        #expect(try Self.object(Self.body(Self.draft(screenshot: notPNG)))["screenshot_png_base64"] == nil)
        let limit = FeedbackPayload.pngSignature + Data(repeating: 0, count: FeedbackPayload.maxScreenshotBytes - 8)
        #expect(try Self.object(Self.body(Self.draft(screenshot: limit)))["screenshot_png_base64"] != nil)
        let over = limit + Data([0])
        #expect(try Self.object(Self.body(Self.draft(screenshot: over)))["screenshot_png_base64"] == nil)
        #expect(FeedbackPayload.maxScreenshotBytes == 8_388_608)
        #expect(FeedbackPayload.maxBodyBytes == 12_582_912)
    }

    /// An 8 MiB screenshot (10.7 MiB of base64) and large events pass
    /// 12 MiB: the screenshot goes, the events stay.
    @Test func aBodyOverTwelveMiBDropsTheScreenshot() throws {
        let screenshot = FeedbackPayload.pngSignature + Data(repeating: 0, count: FeedbackPayload.maxScreenshotBytes - 8)
        let long = AnalyticsValue.string(String(repeating: "x", count: 256))
        let props = Dictionary(uniqueKeysWithValues: (0 ..< 64).map { ("key_\($0)", long) })
        let start = AnalyticsRecord.unixMilliseconds(Self.date)
        let events = (0 ..< 200).map { index in
            AnalyticsRecord(ts: start + Int64(index), sessionID: Self.session, name: "test.large", props: props)
        }
        let body = try #require(Self.body(Self.draft(screenshot: screenshot), events: events))
        #expect(body.count <= FeedbackPayload.maxBodyBytes)
        let object = try Self.object(body)
        #expect(object["screenshot_png_base64"] == nil)
        #expect((object["recent_events"] as? [[String: Any]])?.count == 200)
    }

    /// The text: 1 to 10000 code points, not only white space, no NUL.
    @Test func theTextRules() throws {
        #expect(!FeedbackPayload.isSendable(""))
        #expect(!FeedbackPayload.isSendable(" \n\t "))
        #expect(FeedbackPayload.isSendable(String(repeating: "a", count: 10000)))
        #expect(!FeedbackPayload.isSendable(String(repeating: "a", count: 10001)))
        // An emoji of 2 code points counts 2.
        #expect(!FeedbackPayload.isSendable(String(repeating: "👍🏽", count: 5001)))
        #expect(Self.body(Self.draft("   ")) == nil)
        let object = try Self.object(Self.body(Self.draft("a\u{0}b")))
        #expect(object["text"] as? String == "ab")
    }

    /// No nil field, and only a space has an ID.
    @Test func theContextLeavesOutWhatItDoesNotKnow() {
        let chatList = FeedbackContext(screen: .chatList, rail: .label("label-1"))
        #expect(chatList.props == ["screen": .string("chat_list"), "rail": .string("label")])
        let thread = FeedbackContext(
            screen: .thread,
            roomID: AnalyticsID("!room:davlin.io"),
            threadRootID: AnalyticsID("$root"),
            sizeClass: .compact
        )
        #expect(thread.props == [
            "screen": .string("thread"),
            "room_id": .string("!room:davlin.io"),
            "thread_root_id": .string("$root"),
            "size_class": .string("compact"),
        ])
    }

    @Test func theContextKeepsOnlyWhatTheServerTakes() {
        let valid = FeedbackPayload.validContext([
            "screen": .string("room"),
            "Bad Key": .string("x"),
            "long": .string(String(repeating: "x", count: 257)),
            "count": .integer(3),
        ])
        #expect(valid == ["screen": .string("room"), "count": .integer(3)])
    }

    @Test func aFourThirteenBodyLosesOnlyTheScreenshot() throws {
        let body = try #require(Self.body(events: Self.events(2)))
        let smaller = try Self.object(FeedbackPayload.removingScreenshot(from: body))
        var original = try Self.object(body)
        original.removeValue(forKey: "screenshot_png_base64")
        #expect(smaller as NSDictionary == original as NSDictionary)
        #expect(try FeedbackPayload.removingScreenshot(from: #require(Self.body(Self.draft(screenshot: nil)))) == nil)
    }

    @Test func theSummaryHasNoText() throws {
        let body = try #require(Self.body())
        let summary = try #require(FeedbackPayload.summary(of: body))
        #expect(summary.hasScreenshot)
        #expect(summary.length == 38)
    }

    @Test func theMessagesOfTheReplies() {
        #expect(FeedbackOutcome.filed(issue: "MATRIX-412").message == "Sent as MATRIX-412.")
        #expect(FeedbackOutcome.queued.message == "Sent. The ticket will follow.")
        #expect(FeedbackOutcome.keptWithoutTicket.message == "Sent. The server makes no ticket for this account.")
        #expect(FeedbackOutcome.willRetry.message.contains("sends it later"))
        #expect(FeedbackOutcome.refused(status: 400).message.contains("400"))
    }
}
