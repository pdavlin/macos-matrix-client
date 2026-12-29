import Foundation
@testable import Models
import Testing

/// MATRIX-330: the uploader's 400 rules, one upload at a time, the cancel,
/// and the user of each connection. Nothing leaves the process.
extension AnalyticsUploaderTests {
    private static func refusal(_ fields: [String: Any]) -> AnalyticsHTTPResponse {
        var body: [String: Any] = ["error": "bad_request", "message": "props key"]
        body.merge(fields) { $1 }
        return AnalyticsHTTPResponse(status: 400, body: (try? JSONSerialization.data(withJSONObject: body)) ?? Data())
    }

    /// A 400 that names the event by ID: only that event goes, and the rest
    /// of the batch goes again at once.
    @Test func aFourHundredForOneEventDropsOnlyThatEvent() async {
        let source = FakeSource(count: 5)
        let bad = source.pendingRecords[2].id
        let transport = FakeTransport(replies: [Self.refusal(["event_index": 2, "event_id": bad.uuidString.lowercased()])])
        let uploader = uploader(source, transport)
        await uploader.connect(FakeTokens().connection())
        #expect(await uploader.upload() == .uploaded(4))
        #expect(source.dropped == [bad])
        #expect(transport.batches.map(\.ids.count) == [5, 4])
    }

    /// With no ID, the index names the event.
    @Test func aFourHundredWithAnIndexDropsThatEvent() async {
        let source = FakeSource(count: 3)
        let bad = source.pendingRecords[1].id
        let transport = FakeTransport(replies: [Self.refusal(["event_index": 1])])
        let uploader = uploader(source, transport)
        await uploader.connect(FakeTokens().connection())
        #expect(await uploader.upload() == .uploaded(2))
        #expect(source.dropped == [bad])
    }

    /// A 400 for the whole batch (a device field, for example) drops
    /// nothing and stops uploads until the next launch: each batch would
    /// get it.
    @Test func aFourHundredForTheBatchStopsAndDropsNothing() async {
        let source = FakeSource(count: 600)
        let transport = FakeTransport(replies: [Self.refusal([:])])
        let uploader = uploader(source, transport)
        await uploader.connect(FakeTokens().connection())
        #expect(await uploader.upload() == .stopped)
        #expect(await uploader.upload() == .stopped)
        #expect(source.dropped.isEmpty)
        #expect(source.pendingCount == 600)
        #expect(transport.requests.count == 1)
    }

    /// A second call while an upload runs waits for it: one POST.
    @Test func twoUploadsAtOnceSendOnce() async {
        let source = FakeSource(count: 3)
        let transport = FakeTransport(statuses: [200], delay: .milliseconds(100))
        let uploader = uploader(source, transport)
        await uploader.connect(FakeTokens().connection())
        async let first = uploader.upload()
        async let second = uploader.upload()
        let outcomes = await [first, second]
        #expect(outcomes == [.uploaded(3), .uploaded(3)])
        #expect(transport.requests.count == 1)
    }

    /// A call that waits for a run, while the connection changes, starts
    /// a new run for the connection now.
    @Test func aWaitThroughAConnectionChangeUploadsForTheNewConnection() async {
        let source = FakeSource(count: 1, userID: "@dev:davlin.io")
        source.add(count: 2, userID: "@patrick:davlin.io")
        let transport = FakeTransport(statuses: [200, 200], delay: .milliseconds(200))
        let uploader = uploader(source, transport)
        let tokens = FakeTokens()
        await uploader.connect(tokens.connection(userID: "@dev:davlin.io", deviceID: "DEVDEVICE"))
        var posts = transport.posts.makeAsyncIterator()
        async let first = uploader.upload()
        // The first run posts before the connection changes.
        _ = await posts.next()
        await uploader.connect(tokens.connection(userID: "@patrick:davlin.io", deviceID: "MACDEVICE"))
        let second = await uploader.upload()
        #expect(await first == .uploaded(1))
        #expect(second == .uploaded(2))
        #expect(transport.batches.map(\.deviceID) == ["DEVDEVICE", "MACDEVICE"])
        #expect(source.pendingCount == 0)
    }

    /// A cancel is no failure: no wait starts.
    @Test func aCancelIsNoFailure() async {
        let source = FakeSource(count: 1)
        let transport = FakeTransport(statuses: [-1])
        let uploader = uploader(source, transport)
        await uploader.connect(FakeTokens().connection())
        #expect(await uploader.upload() == .cancelled)
        #expect(await uploader.nextRetry == nil)
        #expect(await uploader.upload() == .uploaded(1))
    }

    /// The end of the background time cancels the upload that runs.
    @Test func cancelRunningStopsTheUpload() async {
        let source = FakeSource(count: 1)
        let transport = FakeTransport(statuses: [200], delay: .seconds(10))
        let uploader = uploader(source, transport)
        await uploader.connect(FakeTokens().connection())
        var posts = transport.posts.makeAsyncIterator()
        async let outcome = uploader.upload()
        _ = await posts.next()
        await uploader.cancelRunning()
        #expect(await outcome == .cancelled)
        #expect(await uploader.nextRetry == nil)
        #expect(source.uploaded.isEmpty)
    }

    /// Only the connected user's events go, with that connection's device.
    @Test func onlyTheConnectedUsersEventsGo() async {
        let source = FakeSource(count: 2, userID: "@patrick:davlin.io")
        source.add(count: 3, userID: "@dev:davlin.io")
        let transport = FakeTransport(statuses: [])
        let uploader = uploader(source, transport)
        let tokens = FakeTokens()
        await uploader.connect(tokens.connection(userID: "@dev:davlin.io", deviceID: "DEVDEVICE"))
        #expect(await uploader.upload() == .uploaded(3))
        #expect(source.pendingCount == 2)
        #expect(transport.batches.map(\.deviceID) == ["DEVDEVICE"])
        await uploader.connect(tokens.connection(userID: "@patrick:davlin.io", deviceID: "MACDEVICE"))
        #expect(await uploader.upload() == .uploaded(2))
        #expect(transport.batches.map(\.deviceID) == ["DEVDEVICE", "MACDEVICE"])
    }

    /// An older connection change that arrives late is ignored.
    @Test func anOlderGenerationIsIgnored() async {
        let source = FakeSource(count: 1)
        let uploader = uploader(source, FakeTransport(statuses: []))
        await uploader.connect(FakeTokens().connection(), generation: 2)
        await uploader.connect(nil, generation: 1)
        #expect(await uploader.upload() == .uploaded(1))
        await uploader.connect(nil, generation: 3)
        #expect(await uploader.upload() == .notConnected)
    }

    /// A 503: the server could not check the token with Synapse. The
    /// backoff starts, and the token stays: no new one is asked for.
    @Test func fiveOhThreeBacksOffWithTheSameToken() async {
        let source = FakeSource(count: 2)
        let transport = FakeTransport(statuses: [503, 200])
        let tokens = FakeTokens()
        let clock = Clock()
        let uploader = uploader(source, transport, clock: clock)
        await uploader.connect(tokens.connection())
        #expect(await uploader.upload() == .failed(status: 503))
        #expect(await uploader.upload() == .waitingForBackoff)
        clock.advance(60)
        #expect(await uploader.upload() == .uploaded(2))
        #expect(transport.requests.map(\.token) == ["token-1", "token-1"])
        #expect(tokens.requested == 1)
        #expect(source.dropped.isEmpty)
    }

    /// 408, 429 and 5xx are for a later try: the backoff, the same token,
    /// and nothing dropped.
    @Test(arguments: [408, 429, 500, 502, 503, 504])
    func aRetryableStatusBacksOff(status: Int) async {
        let source = FakeSource(count: 1)
        let transport = FakeTransport(statuses: [status])
        let tokens = FakeTokens()
        let uploader = uploader(source, transport)
        await uploader.connect(tokens.connection())
        #expect(await uploader.upload() == .failed(status: status))
        #expect(await uploader.upload() == .waitingForBackoff)
        #expect(tokens.requested == 1)
        #expect(source.dropped.isEmpty)
        #expect(source.pendingCount == 1)
    }

    /// A 413: the batch goes again in halves, at once. One event that is
    /// too large is dropped.
    @Test func fourThirteenHalvesTheBatch() async throws {
        let source = FakeSource(count: 4)
        let transport = FakeTransport(statuses: [413, 200, 413, 413, 200])
        let uploader = uploader(source, transport)
        await uploader.connect(FakeTokens().connection())
        #expect(await uploader.upload() == .uploaded(3))
        let counts = try transport.requests.map { request in
            try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])["events"] as? [Any]
        }.map { $0?.count }
        #expect(counts == [4, 2, 2, 1, 1])
        #expect(source.dropped.count == 1)
        #expect(source.pendingCount == 0)
    }
}
