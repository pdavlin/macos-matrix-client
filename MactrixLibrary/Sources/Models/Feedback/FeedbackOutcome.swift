import Foundation

/// How a feedback report ended (MATRIX-331).
public enum FeedbackOutcome: Equatable, Sendable {
    /// 201: the Plane issue exists.
    case filed(issue: String)
    /// 202 `{"queued": true}`: the server keeps the report and makes the
    /// issue later.
    case queued
    /// 202 `{"queued": false}`: the server keeps the report and makes no
    /// issue for this account (the dev account).
    case keptWithoutTicket
    /// No answer, or an answer to try again later: the report waits in the
    /// outbox and goes later.
    case willRetry
    /// The server refused the report (400, 403, 409, or 413 with no
    /// screenshot). The outbox keeps it marked until the form that shows
    /// the refusal discards it.
    case refused(status: Int)
    /// The post failed and the outbox could not keep the report.
    case notSaved
    /// No feedback in this process: an XCTest host, where analytics never
    /// starts.
    case unavailable

    /// The server has the report.
    public var isSent: Bool {
        switch self {
        case .filed, .queued, .keptWithoutTicket: true
        default: false
        }
    }

    /// The line that the form shows.
    public var message: String {
        switch self {
        case let .filed(issue):
            "Sent as \(issue)."
        case .queued:
            "Sent. The ticket will follow."
        case .keptWithoutTicket:
            "Sent. The server makes no ticket for this account."
        case .willRetry:
            "Round could not send the feedback now. It keeps the feedback and sends it later."
        case let .refused(status):
            "The server refused the feedback (\(Self.statusName(status))). Copy the text before you close the form."
        case .notSaved:
            "Round could not send or keep the feedback. Copy the text before you close the form."
        case .unavailable:
            "Feedback is not available in this process."
        }
    }

    /// Why the server refused a report, for the form's line on an earlier
    /// report.
    public static func refusalReason(_ status: Int) -> String {
        status == FeedbackSender.expiredStatus
            ? "it waited more than 7 days"
            : "the server refused it (\(statusName(status)))"
    }

    private static func statusName(_ status: Int) -> String {
        switch status {
        case 400: "400, bad request"
        case 403: "403, this account may not send feedback"
        case 409: "409, the feedback ID is in use"
        case 413: "413, too large"
        default: "\(status)"
        }
    }
}

/// A report that the server refused while no form showed the refusal, or
/// that waited more than 7 days (MATRIX-331). It stays in the outbox, so
/// that the next form shows it.
public struct FeedbackRefusal: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let text: String
    public let status: Int

    public init(id: UUID, text: String, status: Int) {
        self.id = id
        self.text = text
        self.status = status
    }
}

/// One row of the outbox (MATRIX-331).
public struct FeedbackOutboxRow: Equatable, Sendable {
    public let id: UUID
    /// The report goes only with this user's token.
    public let userID: String
    /// Unix ms.
    public let createdAt: Int64
    /// The JSON body. A try sends the same bytes again, so the server sees
    /// the same `id` and body (idempotent, and the 408 rule).
    public let body: Data
    /// The status of a final refusal, or nil while the report waits.
    /// `FeedbackSender.expiredStatus` (0): the report waited too long.
    public let refusedStatus: Int?

    public init(id: UUID, userID: String, createdAt: Int64, body: Data, refusedStatus: Int? = nil) {
        self.id = id
        self.userID = userID
        self.createdAt = createdAt
        self.body = body
        self.refusedStatus = refusedStatus
    }
}
