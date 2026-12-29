import Foundation
@testable import Models
import Synchronization
import Testing

/// Answers each post after its wait. A step with no wait never answers
/// until `release()`, also after a cancel.
final class ScriptedFeedbackTransport: AnalyticsHTTPTransport {
    struct Step {
        let status: Int
        let wait: Duration?
    }

    private struct State {
        var steps: [Step]
        var count = 0
        var held: [CheckedContinuation<Void, Never>] = []
    }

    private let state: Mutex<State>

    init(_ steps: [Step]) {
        state = Mutex(State(steps: steps))
    }

    var count: Int {
        state.withLock { $0.count }
    }

    func post(_: URL, body _: Data, bearerToken _: String) async throws -> AnalyticsHTTPResponse {
        let step = state.withLock { state in
            state.count += 1
            return state.steps.isEmpty ? Step(status: 201, wait: .zero) : state.steps.removeFirst()
        }
        if let wait = step.wait {
            try? await Task.sleep(for: wait)
        } else {
            await withCheckedContinuation { continuation in
                state.withLock { $0.held.append(continuation) }
            }
        }
        return AnalyticsHTTPResponse(status: step.status)
    }

    /// Ends the posts that never answer.
    func release() {
        let held = state.withLock { state in
            defer { state.held = [] }
            return state.held
        }
        for continuation in held {
            continuation.resume()
        }
    }
}

/// MATRIX-331: the sender's timing. A post with no answer, flushes at the
/// same time, and a send during a flush. Nothing leaves the process.
struct FeedbackSenderTimingTests {
    static let user = FeedbackSenderTests.user

    struct Setup {
        let sender: FeedbackSender
        let store: AnalyticsStoreQueue
        let transport: ScriptedFeedbackTransport
        let url: URL

        func waiting() async -> [FeedbackOutboxRow] {
            await store.outbox("test") { try $0.feedback(userID: FeedbackSenderTimingTests.user, refused: false) } ?? []
        }

        func save(_ rows: FeedbackOutboxRow...) async {
            for row in rows {
                _ = await store.outbox("test", writes: true) { try $0.saveFeedback(row) }
            }
        }
    }

    func setup(_ steps: [ScriptedFeedbackTransport.Step], postTimeout: TimeInterval = 60, sharesUsageData: Bool = true) async -> Setup {
        let url = FileManager.default.temporaryDirectory
            .appending(component: "FeedbackSenderTimingTests-\(UUID().uuidString)")
            .appending(component: "analytics.sqlite")
        let store = AnalyticsStoreQueue(fileURL: url)
        let transport = ScriptedFeedbackTransport(steps)
        let uploader = AnalyticsUploader(source: store, transport: transport, context: AnalyticsAppContext.current(), now: { Date() })
        await uploader.connect(AnalyticsUploaderTests.FakeTokens().connection(userID: Self.user))
        let sender = FeedbackSender(
            store: store,
            uploader: uploader,
            sleep: { _ in throw CancellationError() },
            sharesUsageData: { sharesUsageData },
            postTimeout: postTimeout
        )
        return Setup(sender: sender, store: store, transport: transport, url: url)
    }

    static func row(_ text: String, age: TimeInterval) -> FeedbackOutboxRow {
        FeedbackOutboxRow(
            id: UUID(),
            userID: user,
            createdAt: AnalyticsRecord.unixMilliseconds(Date().addingTimeInterval(-age)),
            body: FeedbackSenderTests.body(text: text)
        )
    }

    /// A post with no answer ends at the timeout: the form says that the
    /// report goes later, and can close. The row stays.
    @Test func aSendWithNoAnswerGoesLater() async {
        let setup = await setup([.init(status: 201, wait: nil)], postTimeout: 0.2)
        defer {
            setup.transport.release()
            AnalyticsStore.delete(at: setup.url)
        }
        let id = UUID()
        let start = Date()
        #expect(await setup.sender.send(id: id, body: FeedbackSenderTests.body(), userID: Self.user) == .willRetry)
        #expect(Date().timeIntervalSince(start) < 10)
        #expect(await setup.waiting().map(\.id) == [id])
        #expect(await setup.sender.nextRetry != nil)
    }

    /// A flush with no answer ends at the timeout too, and keeps the row.
    @Test func aFlushWithNoAnswerEnds() async {
        let setup = await setup([.init(status: 201, wait: nil)], postTimeout: 0.2)
        defer {
            setup.transport.release()
            AnalyticsStore.delete(at: setup.url)
        }
        let row = Self.row("Waits.", age: 60)
        await setup.save(row)
        await setup.sender.flush()
        #expect(setup.transport.count == 1)
        #expect(await setup.waiting().map(\.id) == [row.id])
        #expect(await setup.sender.nextRetry != nil)
    }

    /// Two flushes at the same time: the second waits for the first, so
    /// each report goes once. With no chain, the first flush's slow post
    /// ends after the second flush sent the next report, and the first
    /// flush sends that report again.
    @Test func twoFlushesSendEachReportOnce() async {
        let setup = await setup([.init(status: 201, wait: .milliseconds(300)), .init(status: 201, wait: .milliseconds(20))])
        defer { AnalyticsStore.delete(at: setup.url) }
        await setup.save(Self.row("First.", age: 2), Self.row("Second.", age: 1))
        async let first: Void = setup.sender.flush()
        async let second: Void = setup.sender.flush()
        _ = await (first, second)
        #expect(setup.transport.count == 2)
        #expect(await setup.waiting().isEmpty)
    }

    /// A flush while a send posts skips the send's report.
    @Test func aFlushDuringASendSkipsItsReport() async {
        let setup = await setup([.init(status: 201, wait: .milliseconds(200))])
        defer { AnalyticsStore.delete(at: setup.url) }
        let send = Task { await setup.sender.send(id: UUID(), body: FeedbackSenderTests.body(), userID: Self.user) }
        while setup.transport.count == 0 {
            await Task.yield()
        }
        await setup.sender.flush()
        // A 201 with no issue in the body.
        #expect(await send.value == .queued)
        #expect(setup.transport.count == 1)
    }

    /// With the switch off, the outbox gets no events either.
    @Test func withTheSwitchOffTheOutboxHasNoEvents() async throws {
        let setup = await setup([.init(status: 503, wait: .zero)], sharesUsageData: false)
        defer { AnalyticsStore.delete(at: setup.url) }
        let events = [AnalyticsRecord(.searchOpenResult(index: 0), at: Date(), sessionID: UUID())]
        let body = FeedbackSenderTests.body(events: events)
        #expect(await setup.sender.send(id: UUID(), body: body, userID: Self.user) == .willRetry)
        let stored = try #require(await setup.waiting().first?.body)
        let object = try #require(JSONSerialization.jsonObject(with: stored) as? [String: Any])
        #expect((object["recent_events"] as? [Any])?.isEmpty == true)
    }
}
