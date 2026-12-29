import Foundation
@testable import Models
import Synchronization
import Testing

/// MATRIX-331: the feedback sender, its outbox and its later tries, with the
/// uploader of MATRIX-330 over a fake transport. Nothing leaves the process.
struct FeedbackSenderTests {
    static let user = "@patrick:davlin.io"

    typealias FakeTransport = AnalyticsUploaderTests.FakeTransport
    typealias Clock = AnalyticsUploaderTests.Clock

    /// The waits that the sender asked for (later, in a task), and the
    /// `feedback.sent` facts.
    final class Record: Sendable {
        private let state = Mutex<(delays: [TimeInterval], sent: [String])>(([], []))

        var delays: [TimeInterval] {
            state.withLock { $0.delays }
        }

        var sent: [String] {
            state.withLock { $0.sent }
        }

        func wait(_ delay: TimeInterval) {
            state.withLock { $0.delays.append(delay) }
        }

        func didSend(_ hasScreenshot: Bool, _ length: Int) {
            state.withLock { $0.sent.append("\(hasScreenshot) \(length)") }
        }
    }

    struct Setup {
        let sender: FeedbackSender
        let uploader: AnalyticsUploader
        let store: AnalyticsStoreQueue
        let transport: FakeTransport
        let clock: Clock
        let record: Record
        let tokens: AnalyticsUploaderTests.FakeTokens
        let url: URL

        func waiting() async -> [FeedbackOutboxRow] {
            await store.outbox("test") { try $0.feedback(userID: FeedbackSenderTests.user, refused: false) } ?? []
        }
    }

    static func reply(_ status: Int, _ json: String = "") -> AnalyticsHTTPResponse {
        AnalyticsHTTPResponse(status: status, body: Data(json.utf8))
    }

    static let filed = reply(201, #"{"issue":"MATRIX-412"}"#)

    /// The later tries do not run by themselves: each wait is recorded and
    /// cancelled, and the test calls `flush()`.
    func setup(_ replies: [AnalyticsHTTPResponse], connectedUser: String? = user) async -> Setup {
        let url = FileManager.default.temporaryDirectory
            .appending(component: "FeedbackSenderTests-\(UUID().uuidString)")
            .appending(component: "analytics.sqlite")
        let store = AnalyticsStoreQueue(fileURL: url)
        let transport = FakeTransport(replies: replies)
        let clock = Clock()
        let record = Record()
        let context = AnalyticsAppContext(platform: .ios, appVersion: "1.0", build: "165", osVersion: "27.2")
        let uploader = AnalyticsUploader(source: store, transport: transport, context: context, now: { clock.now })
        let tokens = AnalyticsUploaderTests.FakeTokens()
        if let connectedUser {
            await uploader.connect(tokens.connection(userID: connectedUser))
        }
        let sender = FeedbackSender(
            store: store,
            uploader: uploader,
            now: { clock.now },
            sleep: { delay in
                record.wait(delay)
                throw CancellationError()
            },
            didSend: { record.didSend($0, $1) }
        )
        return Setup(
            sender: sender, uploader: uploader, store: store, transport: transport,
            clock: clock, record: record, tokens: tokens, url: url
        )
    }

    static func body(text: String = "The list jumps.", screenshot: Data? = FeedbackPayloadTests.png) -> Data {
        FeedbackPayload.body(
            FeedbackEnvelope(
                date: Date(),
                account: FeedbackAccount(userID: user, deviceID: "DEVICE"),
                app: AnalyticsAppContext(platform: .ios, appVersion: "1.0", build: "165", osVersion: "27.2")
            ),
            draft: FeedbackDraft(text: text, screenshotPNG: screenshot, context: FeedbackContext(screen: .chatList)),
            recentEvents: []
        ) ?? Data()
    }

    @Test func twoOhOneFilesTheIssueAndEmptiesTheOutbox() async {
        let setup = await setup([Self.filed])
        defer { AnalyticsStore.delete(at: setup.url) }
        let outcome = await setup.sender.send(id: UUID(), body: Self.body(), userID: Self.user)
        #expect(outcome == .filed(issue: "MATRIX-412"))
        #expect(await setup.waiting().isEmpty)
        let request = setup.transport.requests.first
        #expect(request?.url.absoluteString == "https://davlin-matrix.exe.xyz/round/v1/feedback")
        #expect(request?.token == "token-1")
        #expect(setup.record.sent == ["true 15"])
    }

    @Test func twoOhTwoIsQueuedOrKeptWithNoTicket() async {
        let setup = await setup([Self.reply(202, #"{"queued":true}"#), Self.reply(202, #"{"queued":false}"#)])
        defer { AnalyticsStore.delete(at: setup.url) }
        #expect(await setup.sender.send(id: UUID(), body: Self.body(), userID: Self.user) == .queued)
        #expect(await setup.sender.send(id: UUID(), body: Self.body(screenshot: nil), userID: Self.user) == .keptWithoutTicket)
        #expect(await setup.waiting().isEmpty)
        #expect(setup.record.sent == ["true 15", "false 15"])
    }

    /// A 503 keeps the report. The later tries wait 1 minute, then 2, and
    /// send the same bytes. No new token for a 503.
    @Test func aFailureKeepsTheReportAndTriesLater() async {
        let setup = await setup([Self.reply(503), Self.reply(503), Self.filed])
        defer { AnalyticsStore.delete(at: setup.url) }
        let id = UUID()
        let body = Self.body()
        #expect(await setup.sender.send(id: id, body: body, userID: Self.user) == .willRetry)
        #expect(await setup.waiting().map(\.id) == [id])
        #expect(await setup.sender.nextRetry == setup.clock.now.addingTimeInterval(60))

        // Before its time, a flush sends nothing.
        await setup.sender.flush()
        #expect(setup.transport.requests.count == 1)

        setup.clock.advance(60)
        await setup.sender.flush()
        #expect(setup.transport.requests.count == 2)
        #expect(await setup.sender.nextRetry == setup.clock.now.addingTimeInterval(120))

        setup.clock.advance(120)
        await setup.sender.flush()
        #expect(setup.transport.requests.count == 3)
        #expect(await setup.waiting().isEmpty)
        #expect(setup.transport.requests.allSatisfy { $0.body == body })
        #expect(setup.tokens.requested == 1)
        #expect(setup.record.sent == ["true 15"])
    }

    /// No answer at all keeps the report too.
    @Test func noAnswerKeepsTheReport() async {
        let setup = await setup([Self.reply(0)])
        defer { AnalyticsStore.delete(at: setup.url) }
        #expect(await setup.sender.send(id: UUID(), body: Self.body(), userID: Self.user) == .willRetry)
        #expect(await setup.waiting().count == 1)
    }

    /// A 413 sends the same report again at once, with no screenshot.
    @Test func fourThirteenSendsAgainWithNoScreenshot() async throws {
        let setup = await setup([Self.reply(413), Self.filed])
        defer { AnalyticsStore.delete(at: setup.url) }
        #expect(await setup.sender.send(id: UUID(), body: Self.body(), userID: Self.user) == .filed(issue: "MATRIX-412"))
        let bodies = try setup.transport.requests.map { try #require(JSONSerialization.jsonObject(with: $0.body) as? [String: Any]) }
        #expect(bodies.count == 2)
        #expect(bodies[0]["screenshot_png_base64"] != nil)
        #expect(bodies[1]["screenshot_png_base64"] == nil)
        #expect(bodies[1]["text"] as? String == "The list jumps.")
        #expect(setup.record.sent == ["false 15"])
    }

    @Test func aFinalRefusalInTheFormIsNotKept() async {
        for status in [400, 403, 409] {
            let setup = await setup([Self.reply(status)])
            #expect(await setup.sender.send(id: UUID(), body: Self.body(), userID: Self.user) == .refused(status: status))
            #expect(await setup.waiting().isEmpty)
            #expect(await setup.sender.nextRetry == nil)
            AnalyticsStore.delete(at: setup.url)
        }
        let setup = await setup([Self.reply(413)])
        defer { AnalyticsStore.delete(at: setup.url) }
        #expect(await setup.sender.send(id: UUID(), body: Self.body(screenshot: nil), userID: Self.user) == .refused(status: 413))
    }

    /// A refusal in a later try keeps the report, marked, for the next
    /// form. It goes no more, and the form can discard it.
    @Test func aLaterRefusalStaysForTheForm() async {
        let setup = await setup([Self.reply(503), Self.reply(409)])
        defer { AnalyticsStore.delete(at: setup.url) }
        let id = UUID()
        #expect(await setup.sender.send(id: id, body: Self.body(text: "Lost?"), userID: Self.user) == .willRetry)
        setup.clock.advance(60)
        await setup.sender.flush()
        #expect(await setup.sender.refused(userID: Self.user) == [FeedbackRefusal(id: id, text: "Lost?", status: 409)])
        #expect(await setup.waiting().isEmpty)
        await setup.sender.flush()
        #expect(setup.transport.requests.count == 2)
        await setup.sender.discard(id)
        #expect(await setup.sender.refused(userID: Self.user).isEmpty)
    }

    /// A report waits for its own user's session: never another user's
    /// token. The connect of its user sends it at once.
    @Test func aReportGoesOnlyWithItsOwnUser() async {
        let setup = await setup([Self.filed], connectedUser: "@dev:davlin.io")
        defer { AnalyticsStore.delete(at: setup.url) }
        #expect(await setup.sender.send(id: UUID(), body: Self.body(), userID: Self.user) == .willRetry)
        #expect(setup.transport.requests.isEmpty)
        await setup.sender.flush()
        #expect(setup.transport.requests.isEmpty)

        await setup.uploader.connect(setup.tokens.connection(userID: Self.user))
        await setup.sender.connectionChanged()
        #expect(setup.transport.requests.count == 1)
        #expect(await setup.waiting().isEmpty)
    }

    /// The report is in the outbox before the post: a quit during the post
    /// loses nothing.
    @Test func theReportIsKeptBeforeThePost() async {
        let setup = await setup([Self.filed])
        defer { AnalyticsStore.delete(at: setup.url) }
        let transport = FakeTransport(statuses: [201], delay: .milliseconds(300))
        let uploader = AnalyticsUploader(source: setup.store, transport: transport, context: AnalyticsAppContext.current(), now: { Date() })
        await uploader.connect(setup.tokens.connection(userID: Self.user))
        let sender = FeedbackSender(store: setup.store, uploader: uploader)
        let id = UUID()
        let send = Task { await sender.send(id: id, body: Self.body(), userID: Self.user) }
        for await _ in transport.posts {
            break
        }
        #expect(await setup.waiting().map(\.id) == [id])
        _ = await send.value
        #expect(await setup.waiting().isEmpty)
    }
}
