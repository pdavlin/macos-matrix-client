import Foundation
@testable import Models
import Testing

/// MATRIX-331: feedback through the recorder: the recent events, the
/// switch-off rule, and the outbox through a switch-off. Nothing leaves the
/// process.
extension AnalyticsStoreTests {
    private static let account = FeedbackAccount(userID: user, deviceID: "DEVICE")

    private struct FeedbackSetup {
        let recorder: AnalyticsRecorder
        let transport: AnalyticsUploaderTests.FakeTransport
        let url: URL
        let defaults: UserDefaults
    }

    private func feedbackRecorder(_ name: String, statuses: [Int], clock: AnalyticsUploaderTests.Clock = .init()) throws -> FeedbackSetup {
        let url = temporaryFile()
        let defaults = try isolatedDefaults(name)
        let transport = AnalyticsUploaderTests.FakeTransport(statuses: statuses)
        let recorder = AnalyticsRecorder(now: { clock.now })
        recorder.start(AnalyticsRecorder.Configuration(
            fileURL: url,
            context: AnalyticsAppContext(platform: .mac, appVersion: "1.0", build: "1", osVersion: "27.0"),
            defaults: defaults,
            transport: transport
        ))
        return FeedbackSetup(recorder: recorder, transport: transport, url: url, defaults: defaults)
    }

    private static let draft = FeedbackDraft(text: "Send is slow.", screenshotPNG: nil, context: FeedbackContext(screen: .chatList))

    private func recentEvents(in request: FakeRequest?) throws -> [[String: Any]] {
        let body = try #require(request?.body)
        let object = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        return try #require(object["recent_events"] as? [[String: Any]])
    }

    /// The report carries the recorded events, and `feedback.sent` follows.
    @Test func feedbackCarriesTheRecentEvents() async throws {
        let setup = try feedbackRecorder("feedbackEvents", statuses: [200])
        let (recorder, transport, url) = (setup.recorder, setup.transport, setup.url)
        defer { AnalyticsStore.delete(at: url) }
        await recorder.connect(AnalyticsUploaderTests.FakeTokens().connection(userID: Self.user)).value
        recorder.record(.searchOpenResult(index: 0))
        recorder.record(.searchOpenResult(index: 1))
        let outcome = await recorder.sendFeedback(Self.draft, account: Self.account)
        #expect(outcome == .queued)
        let request = transport.requests.last
        #expect(request?.url.lastPathComponent == "feedback")
        #expect(try recentEvents(in: request).count == 2)
        recorder.flushAndWait()
        let stored = recorder.withStore { try $0.recent(limit: 10).map(\.name) }
        #expect(stored?.last == "feedback.sent")
    }

    /// The switch does not stop feedback. While it is off, the report has
    /// no events.
    @Test func withTheSwitchOffFeedbackGoesWithNoEvents() async throws {
        let setup = try feedbackRecorder("feedbackOff", statuses: [200])
        let (recorder, transport, url, defaults) = (setup.recorder, setup.transport, setup.url, setup.defaults)
        defer { AnalyticsStore.delete(at: url) }
        await recorder.connect(AnalyticsUploaderTests.FakeTokens().connection(userID: Self.user)).value
        recorder.record(.searchOpenResult(index: 0))
        recorder.flushAndWait()
        defaults.set(false, forKey: UsageDataPreferences.storageKey)
        recorder.waitForStore()
        // A read of the outbox (a form, an activation) makes no file.
        #expect(await recorder.refusedFeedback(userID: Self.user).isEmpty)
        await recorder.flushFeedback()
        #expect(!fileExists(url))
        let outcome = await recorder.sendFeedback(Self.draft, account: Self.account)
        #expect(outcome == .queued)
        #expect(try recentEvents(in: transport.requests.last).isEmpty)
        // The empty outbox leaves no file.
        recorder.waitForStore()
        #expect(!fileExists(url))
    }

    /// The switch-off deletes the events but keeps a report that waits,
    /// which then goes. Then the outbox is empty, and the file goes.
    @Test func theSwitchOffKeepsAWaitingReport() async throws {
        let clock = AnalyticsUploaderTests.Clock()
        let setup = try feedbackRecorder("feedbackKeep", statuses: [200, 503, 201], clock: clock)
        let (recorder, transport, url, defaults) = (setup.recorder, setup.transport, setup.url, setup.defaults)
        defer { AnalyticsStore.delete(at: url) }
        // The connect uploads the event (200); the report gets the 503.
        recorder.record(.searchOpenResult(index: 0))
        await recorder.connect(AnalyticsUploaderTests.FakeTokens().connection(userID: Self.user)).value
        #expect(transport.requests.count == 1)
        #expect(await recorder.sendFeedback(Self.draft, account: Self.account) == .willRetry)

        defaults.set(false, forKey: UsageDataPreferences.storageKey)
        recorder.waitForStore()
        #expect(fileExists(url))
        do {
            let store = try AnalyticsStore(fileURL: url)
            #expect(try store.counts().total == 0)
            #expect(try store.feedbackCount() == 1)
        }

        clock.advance(60)
        await recorder.flushFeedback()
        #expect(transport.requests.count == 3)
        #expect(!fileExists(url))
    }

    /// A recorder with no transport (capture only) sends no feedback.
    @Test func noTransportNoFeedback() async throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let recorder = try recorder(file: url, defaults: isolatedDefaults("feedbackNone"))
        #expect(await recorder.sendFeedback(Self.draft, account: Self.account) == .unavailable)
        #expect(await AnalyticsRecorder().sendFeedback(Self.draft, account: Self.account) == .unavailable)
    }
}
