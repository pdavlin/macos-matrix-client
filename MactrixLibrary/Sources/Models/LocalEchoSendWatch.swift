import Foundation

/// Follows the local echo of one send until the room's send queue sent it
/// or the send failed (MATRIX-255).
///
/// A Reply on an iOS notification can run in a background launch. iOS can
/// suspend the app when the action returns, so the action waits for this
/// outcome. The SDK owns the send queue: this type only reads the send
/// states that a timeline reports.
///
/// The caller adds its timeline listener before the send. The first update
/// holds the items from before the send: the SDK takes them when the
/// listener is added. The echo of the send is a local echo with an ID that
/// the first update does not have and with the sent text as its body. An
/// echo of another send can also be new: a second Reply to the same room at
/// the same time, or an older queued message that the SDK adds after the
/// first update. If two new echoes have the text, the last one is this
/// send's. The watch keeps the echo that it found first.
///
/// The SDK can take lines out of the start of a body (a quote that starts
/// with "> "), so a body that is the last whole lines of the text also
/// matches. A rule
/// of "the only new echo" would take an older queued echo that the SDK adds
/// late, and a failure of that echo would abort this send.
public struct LocalEchoSendWatch: Sendable {
    /// A local echo of the timeline.
    public struct Echo: Equatable, Sendable {
        /// The transaction ID (or event ID) of the echo.
        public let id: String
        public let state: LocalSendState
        /// The plain body of a text message, or nil.
        public let body: String?

        public init(id: String, state: LocalSendState, body: String?) {
            self.id = id
            self.state = state
            self.body = body
        }
    }

    /// The end of the send.
    public enum Outcome: Equatable, Sendable {
        /// The event reached the server.
        case sent
        /// The send failed, or the room's send queue stopped before it.
        case failed(message: String)
    }

    /// The message of a send that waits in a stopped send queue.
    public static let stoppedQueueMessage = "The chat's send queue is stopped."

    private let text: String
    private var earlierEchoes: Set<String>?
    private var echoId: String?

    /// - Parameter text: the body of the sent message. The comparison
    ///   ignores spaces and line breaks at the start and the end.
    public init(text: String) {
        self.text = Self.trimmed(text)
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether `body` is the sent text, or its last whole lines.
    private func matches(_ body: String?) -> Bool {
        guard let body = body.map(Self.trimmed), !body.isEmpty else { return false }
        return text == body || text.hasSuffix("\n" + body)
    }

    /// Reads one update of the timeline.
    ///
    /// - Parameters:
    ///   - echoes: the local echoes of the timeline after the update, in
    ///     the timeline's order.
    ///   - isSendQueueEnabled: false if the room's send queue is stopped.
    ///     The SDK stops it after a recoverable failure of an earlier
    ///     message, and the echo then stays pending with no failure of its
    ///     own.
    /// - Returns: the outcome, or nil while the send runs.
    public mutating func update(echoes: [Echo], isSendQueueEnabled: Bool) -> Outcome? {
        guard let earlierEchoes else {
            earlierEchoes = Set(echoes.map(\.id))
            return nil
        }
        if echoId == nil {
            echoId = echoes.last { !earlierEchoes.contains($0.id) && matches($0.body) }?.id
        }
        guard let echoId else { return nil }
        // The remote echo of a sync replaced the local echo.
        guard let echo = echoes.first(where: { $0.id == echoId }) else { return .sent }
        switch echo.state {
        case .sent:
            return .sent
        case let .sendingFailed(message, _):
            return .failed(message: message)
        case .sending:
            return isSendQueueEnabled ? nil : .failed(message: Self.stoppedQueueMessage)
        }
    }
}
