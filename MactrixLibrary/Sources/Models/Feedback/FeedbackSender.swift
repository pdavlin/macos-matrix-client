import Foundation
import OSLog
import Synchronization

/// Sends feedback reports to round-ingest (MATRIX-331), through the
/// uploader of MATRIX-330: its HTTP path, its token cache, and its 401 rule.
///
/// - A report goes in the outbox before its first post, so that a quit or
///   a crash in the middle of the post loses nothing. A try sends the same
///   bytes again.
/// - 201 and 202 remove the report. A 413 sends the report again at once
///   with no screenshot. 400, 403, 409, and a 413 with no screenshot are
///   final: the report stays, marked as refused, until a form that showed
///   the refusal discards it (`discard(_:)`). So a form that closes during
///   the post loses nothing: the next form shows the report.
/// - Each other answer (also another 2xx), no answer, and no session for
///   the report's user keep the report, and a later try follows: 1 minute,
///   then double, at most 1 hour, as the uploader waits. No new token for a
///   503.
/// - A report goes only with its own user's session.
/// - A post that has no answer in `postTimeout` (60 s) is a later try, so
///   that a form never waits for ever: the row is saved, and the server
///   dedupes on the report ID.
/// - A report that waited more than 7 days gets one last post; if that
///   post too is a later try, it is marked as refused with
///   `expiredStatus`, so that the next form shows it.
/// - While the usage-data switch is off, a report goes with no events.
/// - One flush runs at a time; a flush skips the report that a send posts.
public actor FeedbackSender {
    /// The status of a report that waited more than `maxAge`.
    public static let expiredStatus = 0
    /// How long a report waits for its post.
    static let maxAge: TimeInterval = 7 * 24 * 60 * 60

    private let store: AnalyticsStoreQueue
    private let uploader: AnalyticsUploader
    private let now: @Sendable () -> Date
    /// Waits before the next try. A throw (a cancel) skips the try.
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    /// Whether the usage-data switch is on now.
    private let sharesUsageData: @Sendable () -> Bool
    /// The longest wait for the answer of one post.
    private let postTimeout: TimeInterval
    /// Records `feedback.sent` for each report that the server took.
    private let didSend: @Sendable (_ hasScreenshot: Bool, _ length: Int) -> Void

    private var backoff: TimeInterval?
    private var retryAt: Date?
    private var retryTask: Task<Void, Never>?
    /// The last flush: the next one waits for it.
    private var flushTask: Task<Void, Never>?
    /// The reports that a post sends now: a flush skips them.
    private var inFlight: Set<UUID> = []

    init(
        store: AnalyticsStoreQueue,
        uploader: AnalyticsUploader,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        sharesUsageData: @escaping @Sendable () -> Bool = { true },
        postTimeout: TimeInterval = 60,
        didSend: @escaping @Sendable (_ hasScreenshot: Bool, _ length: Int) -> Void = { _, _ in }
    ) {
        self.store = store
        self.uploader = uploader
        self.now = now
        self.sleep = sleep
        self.sharesUsageData = sharesUsageData
        self.postTimeout = postTimeout
        self.didSend = didSend
    }

    /// The time of the next try after a failure, for tests.
    var nextRetry: Date? {
        retryAt
    }

    // MARK: - Send

    /// Keeps the report of `userID` in the outbox, and posts it at once,
    /// also while a later try waits: the user asked now. A second send of
    /// the same ID (after `notSaved`) replaces the row.
    public func send(id: UUID, body: Data, userID: String) async -> FeedbackOutcome {
        inFlight.insert(id)
        defer { inFlight.remove(id) }
        // With the switch off, no events go in the outbox either.
        let body = sharesUsageData() ? body : FeedbackPayload.removingRecentEvents(from: body) ?? body
        let row = FeedbackOutboxRow(id: id, userID: userID, createdAt: AnalyticsRecord.unixMilliseconds(now()), body: body)
        let isKept = await store.outbox("save feedback", writes: true) { try $0.saveFeedback(row) } != nil
        switch await postWithTimeout(row) {
        case let .sent(outcome):
            await remove(id)
            succeeded()
            return outcome
        case let .refused(status):
            // Kept until the form that shows the refusal discards it.
            await markRefused(id, status: status)
            return .refused(status: status)
        case .later:
            guard isKept else { return .notSaved }
            failed()
            return .willRetry
        }
    }

    /// Posts the waiting reports of the connected user, oldest first, after
    /// the flush before it. Does nothing while a later try waits for its
    /// time.
    public func flush() async {
        let previous = flushTask
        let task = Task {
            await previous?.value
            await self.flushNow()
        }
        flushTask = task
        await task.value
        if flushTask == task { flushTask = nil }
    }

    private func flushNow() async {
        if let retryAt, now() < retryAt { return }
        guard let userID = await uploader.connectedUserID else { return }
        let rows = await store.outbox("read feedback") { try $0.feedback(userID: userID, refused: false) } ?? []
        let oldest = AnalyticsRecord.unixMilliseconds(now().addingTimeInterval(-Self.maxAge))
        var hasFailed = false
        for row in rows where !inFlight.contains(row.id) {
            inFlight.insert(row.id)
            let result = await postWithTimeout(row)
            inFlight.remove(row.id)
            switch result {
            case .sent:
                await remove(row.id)
            case let .refused(status):
                Logger.analytics.fault("the server refused a waiting feedback (\(status)): it stays for the form")
                await markRefused(row.id, status: status)
            case .later where row.createdAt < oldest:
                // The last post of an old report: the next form shows it.
                Logger.analytics.fault("a waiting feedback is older than 7 days: it stays for the form")
                await markRefused(row.id, status: Self.expiredStatus)
            case .later:
                // The next rows go too: one bad row holds back no other.
                hasFailed = true
            }
        }
        if hasFailed {
            failed()
        } else {
            succeeded()
        }
    }

    /// A new session: the wait ends, and the waiting reports go.
    public func connectionChanged() async {
        backoff = nil
        retryAt = nil
        retryTask?.cancel()
        retryTask = nil
        await flush()
    }

    // MARK: - Refused reports

    /// The reports of `userID` that the server refused while no form showed
    /// the refusal, and the reports that waited too long.
    public func refused(userID: String) async -> [FeedbackRefusal] {
        let rows = await store.outbox("read refused feedback") { try $0.feedback(userID: userID, refused: true) } ?? []
        return rows.compactMap { row in
            guard let status = row.refusedStatus, let text = FeedbackPayload.text(of: row.body) else { return nil }
            return FeedbackRefusal(id: row.id, text: text, status: status)
        }
    }

    /// Removes a refused report: the user saw it.
    public func discard(_ id: UUID) async {
        await remove(id)
    }

    // MARK: - Private

    private enum PostResult {
        case sent(FeedbackOutcome)
        case refused(Int)
        case later
    }

    /// `post(_:)`, or a later try when no answer comes in `postTimeout`.
    /// A task group cannot do it: it waits for each child, also for a post
    /// that ignores the cancel. So the post and the timer are tasks, and
    /// the first result wins; the post is then cancelled.
    private func postWithTimeout(_ row: FeedbackOutboxRow) async -> PostResult {
        let first = FirstResult<PostResult>()
        let posting = Task { await first.finish(self.post(row)) }
        let timeout = postTimeout
        let timer = Task {
            do {
                try await Task.sleep(for: .seconds(timeout))
            } catch {
                return
            }
            if first.finish(.later) {
                Logger.analytics.error("a feedback post had no answer in \(Int(timeout)) s: a later try follows")
            }
        }
        let result = await first.value
        posting.cancel()
        timer.cancel()
        return result
    }

    private func post(_ row: FeedbackOutboxRow) async -> PostResult {
        var body = row.body
        // The switch-off deletes the events of a waiting report too; this
        // covers a report that the switch-off did not reach.
        if !sharesUsageData(), let withoutEvents = FeedbackPayload.removingRecentEvents(from: body) {
            body = withoutEvents
        }
        while true {
            let response: AnalyticsHTTPResponse
            do {
                response = try await uploader.post(path: "feedback", body: body, asUser: row.userID)
            } catch {
                Logger.analytics.error("feedback post failed: \(AnalyticsErrorCode(error: error).rawValue, privacy: .public)")
                return .later
            }
            switch response.status {
            case 201, 202:
                if let summary = FeedbackPayload.summary(of: body) {
                    didSend(summary.hasScreenshot, summary.length)
                }
                return .sent(Self.outcome(of: response))
            case 413:
                // Too large: the same report with no screenshot, at once.
                guard let smaller = FeedbackPayload.removingScreenshot(from: body) else { return .refused(413) }
                Logger.analytics.error("the server refused a feedback as too large (413): it goes again with no screenshot")
                body = smaller
                let shrunk = FeedbackOutboxRow(id: row.id, userID: row.userID, createdAt: row.createdAt, body: smaller)
                _ = await store.outbox("save feedback", writes: true) { try $0.saveFeedback(shrunk) }
            case 400, 403, 409:
                return .refused(response.status)
            default:
                // 401 after the uploader's new token, 408, 429, 5xx, a 2xx
                // that the API does not name, and the rest: a later try.
                Logger.analytics.error("feedback post failed with status \(response.status)")
                return .later
            }
        }
    }

    /// 201 `{"issue": "MATRIX-NNN"}`, 202 `{"queued": true|false}`.
    static func outcome(of response: AnalyticsHTTPResponse) -> FeedbackOutcome {
        let reply = try? JSONDecoder().decode(FeedbackReply.self, from: response.body)
        if response.status == 201, let issue = reply?.issue, !issue.isEmpty {
            return .filed(issue: issue)
        }
        return reply?.queued == false ? .keptWithoutTicket : .queued
    }

    private func remove(_ id: UUID) async {
        _ = await store.outbox("remove feedback") { try $0.removeFeedback(id) }
    }

    private func markRefused(_ id: UUID, status: Int) async {
        _ = await store.outbox("refuse feedback") { try $0.markFeedbackRefused(id, status: status) }
    }

    private func succeeded() {
        backoff = nil
        retryAt = nil
    }

    /// Waits before the next try, and then flushes.
    private func failed() {
        let delay = backoff.map { min($0 * 2, AnalyticsUploader.maxBackoff) } ?? AnalyticsUploader.firstBackoff
        backoff = delay
        retryAt = now().addingTimeInterval(delay)
        retryTask?.cancel()
        let sleep = sleep
        retryTask = Task { [weak self] in
            do {
                try await sleep(delay)
            } catch {
                return
            }
            await self?.retryNow()
        }
    }

    private func retryNow() async {
        retryAt = nil
        retryTask = nil
        await flush()
    }
}

/// The first of several results: later ones are dropped.
private final class FirstResult<Value: Sendable>: Sendable {
    private enum State {
        case waiting(CheckedContinuation<Value, Never>?)
        case done(Value)
    }

    private let state = Mutex(State.waiting(nil))

    /// Keeps `value` if it is the first. Returns whether it was.
    @discardableResult
    func finish(_ value: Value) -> Bool {
        let waiting: CheckedContinuation<Value, Never>?? = state.withLock { state in
            guard case let .waiting(continuation) = state else { return nil }
            state = .done(value)
            return .some(continuation)
        }
        guard let waiting else { return false }
        waiting?.resume(returning: value)
        return true
    }

    /// The first result, when it comes.
    var value: Value {
        get async {
            await withCheckedContinuation { continuation in
                let done: Value? = state.withLock { state in
                    switch state {
                    case let .done(value):
                        return value
                    case .waiting:
                        state = .waiting(continuation)
                        return nil
                    }
                }
                if let done { continuation.resume(returning: done) }
            }
        }
    }
}

private struct FeedbackReply: Decodable {
    let issue: String?
    let queued: Bool?
}
