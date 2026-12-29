import Foundation

/// Times the server's acknowledgement of each own message (MATRIX-330):
/// `ms_to_ack` of `message.send`, and `message.send_failed`.
///
/// The SDK's send returns when the send queue has the message. The answer
/// comes later, as a new send state of the message's local echo. A send
/// takes the first local echo that is new after it and waits in the send
/// queue: an echo that the timeline showed at the send, or that an earlier
/// call saw, is not new.
/// An echo that goes away before a `sent` state was replaced by the
/// server's event, so the time it went away is the acknowledgement.
public struct AnalyticsSendAckTracker: Sendable {
    public struct Send: Equatable, Sendable {
        public let kind: AnalyticsEvent.MessageKind
        public let length: Int?
        public let queuedAt: ContinuousClock.Instant

        public init(kind: AnalyticsEvent.MessageKind, length: Int?, queuedAt: ContinuousClock.Instant) {
            self.kind = kind
            self.length = length
            self.queuedAt = queuedAt
        }
    }

    /// A local echo of the timeline: its transaction ID and send state.
    public struct Echo: Equatable, Sendable {
        public let id: String
        public let state: LocalSendState

        public init(id: String, state: LocalSendState) {
            self.id = id
            self.state = state
        }
    }

    public enum Resolution: Equatable, Sendable {
        case acknowledged(Send, ms: Int)
        case failed(Send, reason: AnalyticsErrorCode)
        /// The app saw no echo for the send.
        case unseen(Send)
    }

    /// The codes of a failed send. The SDK's message is free text, so it
    /// does not go in the event.
    public enum FailureCode: String, Sendable {
        case recoverable = "send_queue.recoverable"
        case unrecoverable = "send_queue.unrecoverable"
    }

    private var waiting: [Send] = []
    private var bound: [String: Send] = [:]
    private var seen: Set<String> = []

    public init() {}

    /// Nothing waits: the timeline need not report its echoes.
    public var isIdle: Bool {
        waiting.isEmpty && bound.isEmpty
    }

    /// A send went to the send queue.
    ///
    /// - Parameter existingEchoes: the IDs of the local echoes that the
    ///   timeline shows now. None of them is this send's.
    public mutating func queued(_ send: Send, existingEchoes: some Sequence<String>) {
        seen.formUnion(existingEchoes)
        waiting.append(send)
    }

    /// The local echoes of the timeline now, oldest first.
    public mutating func observe(_ echoes: [Echo], at now: ContinuousClock.Instant) -> [Resolution] {
        var resolutions: [Resolution] = []
        for echo in echoes {
            if let send = bound[echo.id] {
                if let resolution = Self.resolution(of: send, state: echo.state, at: now) {
                    bound[echo.id] = nil
                    resolutions.append(resolution)
                }
            } else if seen.insert(echo.id).inserted, echo.state == .sending, !waiting.isEmpty {
                // A new echo starts as `sending`. A new ID in another state
                // can be an echo that the SDK gave its event ID.
                bound[echo.id] = waiting.removeFirst()
            }
        }
        let shown = Set(echoes.map(\.id))
        for (id, send) in bound where !shown.contains(id) {
            bound[id] = nil
            resolutions.append(.acknowledged(send, ms: (now - send.queuedAt).milliseconds))
        }
        return resolutions
    }

    /// Ends the tracking, when the timeline goes away: every send that
    /// waits has no known answer.
    public mutating func drain() -> [Resolution] {
        let rest = waiting + bound.values
        waiting = []
        bound = [:]
        return rest.map(Resolution.unseen)
    }

    private static func resolution(of send: Send, state: LocalSendState, at now: ContinuousClock.Instant) -> Resolution? {
        switch state {
        case .sending:
            nil
        case .sent:
            .acknowledged(send, ms: (now - send.queuedAt).milliseconds)
        case let .sendingFailed(_, isRecoverable):
            .failed(send, reason: AnalyticsErrorCode(isRecoverable ? FailureCode.recoverable : FailureCode.unrecoverable))
        }
    }
}
