import Foundation
import OSLog

/// Sends feedback reports to round-ingest (MATRIX-331), through the
/// uploader of MATRIX-330: its HTTP path, its token cache, and its 401 rule.
///
/// - A report goes in the outbox before its first post, so that a quit or
///   a crash in the middle of the post loses nothing. A try sends the same
///   bytes again.
/// - 201 and 202 remove the report. A 413 sends the report again at once
///   with no screenshot. 400, 403, 409, and a 413 with no screenshot are
///   final.
/// - Each other answer, no answer, and no session for the report's user
///   keep the report, and a later try follows: 1 minute, then double, at
///   most 1 hour, as the uploader waits. No new token for a 503.
/// - A report goes only with its own user's session.
/// - A final refusal in a later try keeps the report, marked, so that the
///   next form shows it (`refused(userID:)`): no report goes silently.
public actor FeedbackSender {
    private let store: AnalyticsStoreQueue
    private let uploader: AnalyticsUploader
    private let now: @Sendable () -> Date
    /// Waits before the next try. A throw (a cancel) skips the try.
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    /// Records `feedback.sent` for each report that the server took.
    private let didSend: @Sendable (_ hasScreenshot: Bool, _ length: Int) -> Void

    private var backoff: TimeInterval?
    private var retryAt: Date?
    private var retryTask: Task<Void, Never>?
    /// The reports that a post sends now: a flush skips them.
    private var inFlight: Set<UUID> = []

    init(
        store: AnalyticsStoreQueue,
        uploader: AnalyticsUploader,
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        didSend: @escaping @Sendable (_ hasScreenshot: Bool, _ length: Int) -> Void = { _, _ in }
    ) {
        self.store = store
        self.uploader = uploader
        self.now = now
        self.sleep = sleep
        self.didSend = didSend
    }

    /// The time of the next try after a failure, for tests.
    var nextRetry: Date? {
        retryAt
    }

    // MARK: - Send

    /// Keeps the report of `userID` in the outbox, and posts it at once,
    /// also while a later try waits: the user asked now.
    public func send(id: UUID, body: Data, userID: String) async -> FeedbackOutcome {
        let row = FeedbackOutboxRow(id: id, userID: userID, createdAt: AnalyticsRecord.unixMilliseconds(now()), body: body)
        let isKept = await store.outbox("save feedback", writes: true) { try $0.saveFeedback(row) } != nil
        inFlight.insert(id)
        let result = await post(row)
        inFlight.remove(id)
        switch result {
        case let .sent(outcome):
            await remove(id)
            succeeded()
            return outcome
        case let .refused(status):
            await remove(id)
            return .refused(status: status)
        case .later:
            guard isKept else { return .notSaved }
            failed()
            return .willRetry
        }
    }

    /// Posts the waiting reports of the connected user, oldest first. Does
    /// nothing while a later try waits for its time.
    public func flush() async {
        if let retryAt, now() < retryAt { return }
        guard let userID = await uploader.connectedUserID else { return }
        let rows = await store.outbox("read feedback") { try $0.feedback(userID: userID, refused: false) } ?? []
        for row in rows where !inFlight.contains(row.id) {
            inFlight.insert(row.id)
            let result = await post(row)
            inFlight.remove(row.id)
            switch result {
            case .sent:
                await remove(row.id)
                succeeded()
            case let .refused(status):
                Logger.analytics.fault("the server refused a waiting feedback (\(status)): it stays for the form")
                _ = await store.outbox("refuse feedback") { try $0.markFeedbackRefused(row.id, status: status) }
            case .later:
                failed()
                return
            }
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

    /// The reports of `userID` that the server refused in a later try.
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

    private func post(_ row: FeedbackOutboxRow) async -> PostResult {
        var body = row.body
        while true {
            let response: AnalyticsHTTPResponse
            do {
                response = try await uploader.post(path: "feedback", body: body, asUser: row.userID)
            } catch {
                Logger.analytics.error("feedback post failed: \(AnalyticsErrorCode(error: error).rawValue, privacy: .public)")
                return .later
            }
            switch response.status {
            case 200 ..< 300:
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
                // 401 after the uploader's new token, 408, 429, 5xx and the
                // rest: a later try.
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

private struct FeedbackReply: Decodable {
    let issue: String?
    let queued: Bool?
}
