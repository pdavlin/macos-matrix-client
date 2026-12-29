import Foundation
import OSLog

/// An OpenID token of the session (`Client.requestOpenidToken()`).
public struct AnalyticsToken: Equatable, Sendable {
    public let accessToken: String
    public let expiresInSeconds: UInt64

    public init(accessToken: String, expiresInSeconds: UInt64) {
        self.accessToken = accessToken
        self.expiresInSeconds = expiresInSeconds
    }
}

/// The signed-in session, as the uploader needs it. Core makes it from the
/// SDK client.
public struct AnalyticsConnection: Sendable {
    /// One connection: a disconnect applies only to its own connection.
    public let id: UUID
    /// `Client.homeserver()`. The ingest API is at `<homeserver>/round/v1/`.
    public let homeserver: String
    /// `Client.userId()`: the store keeps the user of each event, and only
    /// the connected user's events go with this connection's token.
    public let userID: String
    /// `Client.deviceId()`.
    public let deviceID: String
    /// Gets a new OpenID token from the homeserver.
    public let requestToken: @Sendable () async throws -> AnalyticsToken

    public init(
        id: UUID = UUID(),
        homeserver: String,
        userID: String,
        deviceID: String,
        requestToken: @escaping @Sendable () async throws -> AnalyticsToken
    ) {
        self.id = id
        self.homeserver = homeserver
        self.userID = userID
        self.deviceID = deviceID
        self.requestToken = requestToken
    }
}

public struct AnalyticsHTTPResponse: Equatable, Sendable {
    public let status: Int
    public let body: Data

    public init(status: Int, body: Data = Data()) {
        self.status = status
        self.body = body
    }
}

/// The HTTP layer of the uploader. Tests pass a fake.
public protocol AnalyticsHTTPTransport: Sendable {
    func post(_ url: URL, body: Data, bearerToken: String) async throws -> AnalyticsHTTPResponse
}

/// The app's transport: an ephemeral `URLSession`, with no cookies or
/// cache.
public struct URLSessionAnalyticsTransport: AnalyticsHTTPTransport {
    private let session: URLSession

    public init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    public func post(_ url: URL, body: Data, bearerToken: String) async throws -> AnalyticsHTTPResponse {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        return AnalyticsHTTPResponse(status: (response as? HTTPURLResponse)?.statusCode ?? 0, body: data)
    }
}

/// Where the uploader reads events and marks them. `AnalyticsRecorder`
/// gives its store; tests give a fake.
public protocol AnalyticsEventSource: Sendable {
    /// The oldest events of `userID` that wait for an upload.
    func pendingBatch(limit: Int, userID: String) async -> [AnalyticsRecord]
    func markUploaded(_ ids: [UUID]) async
    /// Removes events that the server refused (400, or 413 for one event).
    func drop(_ ids: [UUID]) async
}

public extension Logger {
    /// The start, and store and upload faults (MATRIX-330). Never props.
    static let analytics = Logger(subsystem: Bundle.main.bundleIdentifier ?? "io.davlin.matrixclient", category: "analytics")
}

/// Sends the stored events to round-ingest (MATRIX-329), and keeps the
/// session's OpenID token (MATRIX-330).
///
/// - At most 500 events and 2 MiB a batch. Events are marked uploaded only
///   on a 200. Only the connected user's events go.
/// - A 401 gets a new token and sends the batch once more.
/// - A 403 (the account is not allowed) stops uploads until the next launch.
/// - A 400 that names an event (`event_id`, `event_index`) drops that event,
///   and the rest goes again at once. A 400 that names no event drops
///   nothing and stops uploads until the next launch: the fault is in this
///   build, and each batch would get it.
/// - A 413 sends the batch again in halves; one event alone is dropped.
/// - 408, 429, 5xx and a failure with no answer wait before the next try:
///   1 minute, then double, at most 1 hour. No new token: a 503 means that
///   the server could not check the token.
/// - One upload runs at a time: a second call waits for it. A cancel is no
///   failure and starts no wait.
public actor AnalyticsUploader {
    public enum Outcome: Equatable, Sendable {
        case uploaded(Int)
        case nothingPending
        case notConnected
        case waitingForBackoff
        /// A 403, or a 400 for no event, stopped uploads until the next
        /// launch.
        case stopped
        /// The upload was cancelled (the background time ended).
        case cancelled
        /// The status of the last answer, or nil when no answer came.
        case failed(status: Int?)
    }

    public static let batchLimit = 500
    /// The server's limit for `POST /events`: 2 MiB.
    static let maxBodyBytes = 2 * 1024 * 1024
    /// The most batches of one run. The next trigger sends the rest.
    static let maxBatchesPerRun = 20
    static let firstBackoff: TimeInterval = 60
    static let maxBackoff: TimeInterval = 60 * 60
    /// A token is used until this long before it expires.
    static let tokenMargin: TimeInterval = 60

    private let source: any AnalyticsEventSource
    private let transport: any AnalyticsHTTPTransport
    private let context: AnalyticsAppContext
    private let now: @Sendable () -> Date

    private var connection: AnalyticsConnection?
    /// The generation of the last `connect(_:generation:)`.
    private var generation: UInt64 = 0
    private var token: CachedToken?

    private struct CachedToken {
        let connectionID: UUID
        let value: String
        let validUntil: Date
    }

    private var isStopped = false
    private var backoff: TimeInterval?
    private var retryAt: Date?
    private var running: Task<Outcome, Never>?
    /// The connection when the running upload started.
    private var runningConnectionID: UUID?

    public init(
        source: any AnalyticsEventSource,
        transport: any AnalyticsHTTPTransport,
        context: AnalyticsAppContext,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.source = source
        self.transport = transport
        self.context = context
        self.now = now
    }

    /// Sets the session, or nil after a sign-out. A new session drops the
    /// token and the backoff. A stop stays until the next launch.
    ///
    /// - Parameter generation: the order in which the caller made the
    ///   change. A change older than the last one is ignored, so two
    ///   changes that arrive in the wrong order keep the newer one.
    public func connect(_ connection: AnalyticsConnection?, generation: UInt64? = nil) {
        if let generation {
            guard generation >= self.generation else { return }
            self.generation = generation
        }
        self.connection = connection
        token = nil
        backoff = nil
        retryAt = nil
    }

    /// The time of the next try after a failure, for tests.
    var nextRetry: Date? {
        retryAt
    }

    /// Sends the pending events, batch by batch. A call while an upload
    /// runs waits for it and gets its outcome; if the connection changed
    /// during that run, a new run starts for the connection now.
    public func upload() async -> Outcome {
        if let running {
            let connectionID = runningConnectionID
            let outcome = await running.value
            guard connection?.id != connectionID else { return outcome }
            return await upload()
        }
        runningConnectionID = connection?.id
        // The run clears `running` itself, before a caller that waits for
        // it goes on.
        let task = Task { await self.runAndClear() }
        running = task
        return await task.value
    }

    private func runAndClear() async -> Outcome {
        let outcome = await run()
        running = nil
        runningConnectionID = nil
        return outcome
    }

    /// Cancels the upload that runs, if one does: the background time ended.
    public func cancelRunning() {
        running?.cancel()
    }

    private func run() async -> Outcome {
        guard !isStopped else { return .stopped }
        guard connection != nil else { return .notConnected }
        if let retryAt, now() < retryAt { return .waitingForBackoff }

        var uploaded = 0
        var limit = Self.batchLimit
        for _ in 0 ..< Self.maxBatchesPerRun {
            // Each batch reads the connection again: a sign-out or a new
            // session in the middle never sends one user's events with
            // another's token or device.
            guard let connection else { return uploaded > 0 ? .uploaded(uploaded) : .notConnected }
            let pending = await source.pendingBatch(limit: limit, userID: connection.userID)
            guard !pending.isEmpty, self.connection?.id == connection.id else { break }
            guard let (batch, body) = encodedBatch(pending, deviceID: connection.deviceID) else { return failed(status: nil) }
            let response: AnalyticsHTTPResponse
            do {
                response = try await post(path: "events", body: body, connection: connection)
            } catch {
                if Self.isCancel(error) { return .cancelled }
                Logger.analytics.error("upload failed: \(AnalyticsErrorCode(error: error).rawValue, privacy: .public)")
                return failed(status: nil)
            }
            switch await handle(response, of: batch, limit: &limit) {
            case .next:
                if response.status == 200 { uploaded += batch.count }
            case .again:
                continue
            case let .end(outcome):
                return outcome
            }
            // A short read is the end, unless the size cut the batch.
            if pending.count < limit, batch.count == pending.count { break }
        }
        backoff = nil
        retryAt = nil
        return uploaded > 0 ? .uploaded(uploaded) : .nothingPending
    }

    private enum Step {
        /// The batch is done: the next one.
        case next
        /// Read the pending events again at once.
        case again
        case end(Outcome)
    }

    private func handle(_ response: AnalyticsHTTPResponse, of batch: [AnalyticsRecord], limit: inout Int) async -> Step {
        switch response.status {
        case 200:
            await source.markUploaded(batch.map(\.id))
            return .next
        case 400:
            return await refused(batch, body: response.body)
        case 403:
            isStopped = true
            Logger.analytics.error("the server does not allow this account (403): no uploads until the next launch")
            return .end(.stopped)
        case 413 where batch.count > 1:
            // Too large: smaller batches, at once.
            limit = batch.count / 2
            return .again
        case 413:
            Logger.analytics.fault("the server refused one event as too large (413): the event is dropped")
            await source.drop(batch.map(\.id))
            return .next
        default:
            // 408, 429, 5xx and the rest: a later try with the backoff.
            Logger.analytics.error("upload failed with status \(response.status)")
            return .end(failed(status: response.status))
        }
    }

    /// A 400: the server names the bad event, or nothing.
    private func refused(_ batch: [AnalyticsRecord], body: Data) async -> Step {
        let reply = try? JSONDecoder().decode(RefusalReply.self, from: body)
        let named = reply?.eventID.flatMap { id in batch.first { $0.id.uuidString.lowercased() == id.lowercased() } }
            ?? reply?.eventIndex.flatMap { batch.indices.contains($0) ? batch[$0] : nil }
        guard let named else {
            isStopped = true
            Logger.analytics.fault("the server refused a batch (400) and named no event: no uploads until the next launch")
            return .end(.stopped)
        }
        Logger.analytics.fault("the server refused a \(named.name, privacy: .public) event (400): the event is dropped")
        await source.drop([named.id])
        return .again
    }

    /// A cancel: no failure, and no wait after it.
    public static func isCancel(_ error: any Error) -> Bool {
        error is CancellationError || (error as? URLError)?.code == .cancelled
    }

    /// The batch body, at most `maxBodyBytes`: the first half of the events
    /// goes while the body is too large. Nil if the events do not encode.
    private func encodedBatch(_ events: [AnalyticsRecord], deviceID: String) -> ([AnalyticsRecord], Data)? {
        var batch = events
        while true {
            let body: Data
            do {
                body = try JSONEncoder().encode(AnalyticsEventBatch(deviceID: deviceID, context: context, events: batch))
            } catch {
                Logger.analytics.fault("cannot encode a batch: \(String(describing: type(of: error)), privacy: .public)")
                return nil
            }
            guard body.count > Self.maxBodyBytes, batch.count > 1 else { return (batch, body) }
            batch = Array(batch.prefix(batch.count / 2))
        }
    }

    /// Posts `body` to `<homeserver>/round/v1/<path>` with the session's
    /// token. A 401 gets a new token and posts once more; its answer is the
    /// result. MATRIX-331's feedback uses it too.
    public func post(path: String, body: Data) async throws -> AnalyticsHTTPResponse {
        guard let connection else { throw NotConnected() }
        return try await post(path: path, body: body, connection: connection)
    }

    private func post(path: String, body: Data, connection: AnalyticsConnection) async throws -> AnalyticsHTTPResponse {
        guard let url = Self.endpoint(homeserver: connection.homeserver, path: path) else { throw BadHomeserver() }
        let first = try await transport.post(url, body: body, bearerToken: currentToken(of: connection))
        guard first.status == 401 else { return first }
        token = nil
        return try await transport.post(url, body: body, bearerToken: currentToken(of: connection))
    }

    /// MATRIX-331: posts with the session of `userID` only, so that one
    /// user's feedback never goes with another user's token. Throws
    /// `NotConnected` when no session or another user's session is
    /// connected.
    public func post(path: String, body: Data, asUser userID: String) async throws -> AnalyticsHTTPResponse {
        guard let connection, connection.userID == userID else { throw NotConnected() }
        return try await post(path: path, body: body, connection: connection)
    }

    /// The user of the connected session, or nil.
    public var connectedUserID: String? {
        connection?.userID
    }

    struct NotConnected: Error {}
    struct BadHomeserver: Error {}

    /// `<homeserver>/round/v1/<path>`, with one slash between the parts.
    static func endpoint(homeserver: String, path: String) -> URL? {
        var base = homeserver
        while base.hasSuffix("/") {
            base.removeLast()
        }
        guard !base.isEmpty, let url = URL(string: "\(base)/round/v1/\(path)"), url.scheme != nil else { return nil }
        return url
    }

    private func currentToken(of connection: AnalyticsConnection) async throws -> String {
        if let token, token.connectionID == connection.id, now() < token.validUntil {
            return token.value
        }
        let fresh = try await connection.requestToken()
        let validUntil = now().addingTimeInterval(TimeInterval(fresh.expiresInSeconds) - Self.tokenMargin)
        if self.connection?.id == connection.id {
            token = CachedToken(connectionID: connection.id, value: fresh.accessToken, validUntil: validUntil)
        }
        return fresh.accessToken
    }

    private func failed(status: Int?) -> Outcome {
        let delay = backoff.map { min($0 * 2, Self.maxBackoff) } ?? Self.firstBackoff
        backoff = delay
        retryAt = now().addingTimeInterval(delay)
        return .failed(status: status)
    }
}

/// The reply of a 400 (`writeValidationError` of round-ingest): the bad
/// event, when the fault is in one event.
private struct RefusalReply: Decodable {
    let eventIndex: Int?
    let eventID: String?

    enum CodingKeys: String, CodingKey {
        case eventIndex = "event_index"
        case eventID = "event_id"
    }
}
