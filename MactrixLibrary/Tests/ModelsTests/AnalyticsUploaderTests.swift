import Foundation
@testable import Models
import Synchronization
import Testing

/// The events of the fake source.
struct FakeSourceContents {
    var pending: [AnalyticsRecord]
    var owners: [UUID: String] = [:]
    var uploaded: [UUID] = []
    var dropped: [UUID] = []
}

/// One post that the fake transport got.
struct FakeRequest {
    let url: URL
    let body: Data
    let token: String
}

/// MATRIX-330: the uploader against a fake HTTP layer. Nothing leaves the
/// process.
struct AnalyticsUploaderTests {
    /// The stored events, as the uploader sees them.
    final class FakeSource: AnalyticsEventSource {
        private let state: Mutex<FakeSourceContents>

        static let user = "@patrick:davlin.io"

        init(count: Int, userID: String = FakeSource.user) {
            state = Mutex(FakeSourceContents(pending: []))
            add(count: count, userID: userID)
        }

        /// Adds `count` events of `userID`.
        func add(count: Int, userID: String) {
            let session = UUID()
            let records = (0 ..< count).map { AnalyticsRecord(.searchOpenResult(index: $0), at: Date(), sessionID: session) }
            state.withLock { state in
                state.pending += records
                for record in records {
                    state.owners[record.id] = userID
                }
            }
        }

        var pendingRecords: [AnalyticsRecord] {
            state.withLock { $0.pending }
        }

        var uploaded: [UUID] {
            state.withLock { $0.uploaded }
        }

        var dropped: [UUID] {
            state.withLock { $0.dropped }
        }

        var pendingCount: Int {
            state.withLock { $0.pending.count }
        }

        func pendingBatch(limit: Int, userID: String) async -> [AnalyticsRecord] {
            state.withLock { state in Array(state.pending.filter { state.owners[$0.id] == userID }.prefix(limit)) }
        }

        func markUploaded(_ ids: [UUID]) async {
            state.withLock { state in
                state.uploaded += ids
                state.pending.removeAll { ids.contains($0.id) }
            }
        }

        func drop(_ ids: [UUID]) async {
            state.withLock { state in
                state.dropped += ids
                state.pending.removeAll { ids.contains($0.id) }
            }
        }
    }

    /// Answers each post with the next reply, and keeps the requests. After
    /// the last reply it answers 200. Status 0 throws "no connection", -1
    /// throws a URL cancel. A delay waits before the answer, and a cancel
    /// of the task ends the wait with a `CancellationError`. `posts` gets an
    /// element when each post starts.
    final class FakeTransport: AnalyticsHTTPTransport {
        private let state: Mutex<(replies: [AnalyticsHTTPResponse], requests: [FakeRequest])>
        private let delay: Duration
        let posts: AsyncStream<Void>
        private let postStarted: AsyncStream<Void>.Continuation

        init(statuses: [Int], delay: Duration = .zero) {
            state = Mutex((statuses.map { AnalyticsHTTPResponse(status: $0) }, []))
            self.delay = delay
            (posts, postStarted) = AsyncStream.makeStream()
        }

        init(replies: [AnalyticsHTTPResponse]) {
            state = Mutex((replies, []))
            delay = .zero
            (posts, postStarted) = AsyncStream.makeStream()
        }

        var requests: [FakeRequest] {
            state.withLock { $0.requests }
        }

        /// The device ID and the event IDs of each request.
        var batches: [(deviceID: String, ids: [String])] {
            requests.compactMap { request in
                guard let object = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
                      let deviceID = object["device_id"] as? String,
                      let events = object["events"] as? [[String: Any]]
                else { return nil }
                return (deviceID, events.compactMap { $0["id"] as? String })
            }
        }

        func post(_ url: URL, body: Data, bearerToken: String) async throws -> AnalyticsHTTPResponse {
            let reply = state.withLock { state in
                state.requests.append(FakeRequest(url: url, body: body, token: bearerToken))
                return state.replies.isEmpty ? AnalyticsHTTPResponse(status: 200) : state.replies.removeFirst()
            }
            postStarted.yield()
            if delay > .zero {
                try await Task.sleep(for: delay)
            }
            switch reply.status {
            case 0: throw URLError(.notConnectedToInternet)
            case -1: throw URLError(.cancelled)
            default: return reply
            }
        }
    }

    /// Hands out numbered tokens.
    final class FakeTokens: Sendable {
        private let count = Mutex(0)
        let expiresIn: UInt64

        init(expiresIn: UInt64 = 3600) {
            self.expiresIn = expiresIn
        }

        var requested: Int {
            count.withLock { $0 }
        }

        func connection(
            homeserver: String = "https://davlin-matrix.exe.xyz",
            userID: String = FakeSource.user,
            deviceID: String = "DEVICE"
        ) -> AnalyticsConnection {
            AnalyticsConnection(homeserver: homeserver, userID: userID, deviceID: deviceID) {
                let number = self.count.withLock { count in
                    count += 1
                    return count
                }
                return AnalyticsToken(accessToken: "token-\(number)", expiresInSeconds: self.expiresIn)
            }
        }
    }

    final class Clock: Sendable {
        private let date = Mutex(Date(timeIntervalSince1970: 1_000_000))

        var now: Date {
            date.withLock { $0 }
        }

        func advance(_ seconds: TimeInterval) {
            date.withLock { $0 = $0.addingTimeInterval(seconds) }
        }
    }

    let context = AnalyticsAppContext(platform: .ios, appVersion: "1.0", build: "165", osVersion: "27.2")

    func uploader(_ source: FakeSource, _ transport: FakeTransport, clock: Clock = Clock()) -> AnalyticsUploader {
        AnalyticsUploader(source: source, transport: transport, context: context, now: { clock.now })
    }

    @Test func noConnectionSendsNothing() async {
        let transport = FakeTransport(statuses: [])
        let outcome = await uploader(FakeSource(count: 3), transport).upload()
        #expect(outcome == .notConnected)
        #expect(transport.requests.isEmpty)
    }

    /// A 200 marks the batch uploaded. The body has the batch context.
    @Test func twoHundredMarksTheBatchUploaded() async throws {
        let source = FakeSource(count: 3)
        let transport = FakeTransport(statuses: [200])
        let uploader = uploader(source, transport)
        await uploader.connect(FakeTokens().connection())
        #expect(await uploader.upload() == .uploaded(3))
        #expect(source.uploaded.count == 3)
        let request = try #require(transport.requests.first)
        #expect(request.url.absoluteString == "https://davlin-matrix.exe.xyz/round/v1/events")
        #expect(request.token == "token-1")
        let body = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
        #expect(body["device_id"] as? String == "DEVICE")
        #expect(body["platform"] as? String == "ios")
        #expect(body["app_version"] as? String == "1.0")
        #expect(body["build"] as? String == "165")
        #expect(body["os_version"] as? String == "27.2")
        #expect((body["events"] as? [Any])?.count == 3)
    }

    /// At most 500 events a batch: 1200 events are three posts.
    @Test func batchesHoldAtMostFiveHundred() async throws {
        let source = FakeSource(count: 1200)
        let transport = FakeTransport(statuses: [])
        let uploader = uploader(source, transport)
        await uploader.connect(FakeTokens().connection())
        #expect(await uploader.upload() == .uploaded(1200))
        let counts = try transport.requests.map { request in
            try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])["events"] as? [Any]
        }.map { $0?.count }
        #expect(counts == [500, 500, 200])
    }

    /// A 401 gets a new token and sends once more.
    @Test func fourOhOneRefreshesTheToken() async {
        let source = FakeSource(count: 2)
        let transport = FakeTransport(statuses: [401, 200])
        let tokens = FakeTokens()
        let uploader = uploader(source, transport)
        await uploader.connect(tokens.connection())
        #expect(await uploader.upload() == .uploaded(2))
        #expect(transport.requests.map(\.token) == ["token-1", "token-2"])
        #expect(tokens.requested == 2)
    }

    /// A second 401 is a failure: nothing is marked, and the backoff starts.
    @Test func twoFourOhOnesFail() async {
        let source = FakeSource(count: 2)
        let transport = FakeTransport(statuses: [401, 401])
        let uploader = uploader(source, transport)
        await uploader.connect(FakeTokens().connection())
        #expect(await uploader.upload() == .failed(status: 401))
        #expect(source.uploaded.isEmpty)
        #expect(source.pendingCount == 2)
    }

    /// The token is kept until 60 s before it expires.
    @Test func theTokenIsKeptUntilNearItsExpiry() async {
        let source = FakeSource(count: 1)
        let transport = FakeTransport(statuses: [])
        let tokens = FakeTokens(expiresIn: 300)
        let clock = Clock()
        let uploader = uploader(source, transport, clock: clock)
        await uploader.connect(tokens.connection())
        _ = await uploader.upload()
        clock.advance(200)
        _ = try? await uploader.post(path: "events", body: Data("{}".utf8))
        #expect(tokens.requested == 1)
        clock.advance(41)
        _ = try? await uploader.post(path: "events", body: Data("{}".utf8))
        #expect(tokens.requested == 2)
    }

    /// A 403 stops the uploads until the next launch.
    @Test func fourOhThreeStops() async {
        let source = FakeSource(count: 2)
        let transport = FakeTransport(statuses: [403, 200])
        let uploader = uploader(source, transport)
        await uploader.connect(FakeTokens().connection())
        #expect(await uploader.upload() == .stopped)
        #expect(await uploader.upload() == .stopped)
        await uploader.connect(FakeTokens().connection())
        #expect(await uploader.upload() == .stopped)
        #expect(transport.requests.count == 1)
        #expect(source.uploaded.isEmpty)
    }

    /// A failure waits 1 minute, then double, at most 1 hour. A success
    /// ends the wait.
    @Test func backoffDoublesToAnHour() async {
        let source = FakeSource(count: 1)
        let transport = FakeTransport(statuses: [500, 503, 0, 500, 500, 500, 500, 500, 200])
        let clock = Clock()
        let uploader = uploader(source, transport, clock: clock)
        await uploader.connect(FakeTokens().connection())
        var delays: [TimeInterval] = []
        for _ in 0 ..< 8 {
            #expect(await uploader.upload() != .uploaded(1))
            let retry = await uploader.nextRetry
            delays.append((retry ?? clock.now).timeIntervalSince(clock.now))
            #expect(await uploader.upload() == .waitingForBackoff)
            clock.advance(delays.last ?? 0)
        }
        #expect(delays == [60, 120, 240, 480, 960, 1920, 3600, 3600])
        #expect(source.uploaded.isEmpty)
        #expect(await uploader.upload() == .uploaded(1))
        #expect(await uploader.nextRetry == nil)
    }

    @Test(arguments: ["https://davlin-matrix.exe.xyz", "https://davlin-matrix.exe.xyz/", "https://davlin-matrix.exe.xyz//"])
    func theEndpointHasOneSlash(homeserver: String) {
        #expect(AnalyticsUploader.endpoint(homeserver: homeserver, path: "events")?.absoluteString == "https://davlin-matrix.exe.xyz/round/v1/events")
    }

    @Test func aBadHomeserverHasNoEndpoint() {
        #expect(AnalyticsUploader.endpoint(homeserver: "", path: "events") == nil)
        #expect(AnalyticsUploader.endpoint(homeserver: "not a url", path: "events") == nil)
    }
}
