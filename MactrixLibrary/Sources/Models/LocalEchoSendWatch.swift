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
/// listener is added. The first local echo after that, with an ID that the
/// first update does not have, is the echo of the send.
public struct LocalEchoSendWatch: Sendable {
    /// A local echo of the timeline.
    public struct Echo: Equatable, Sendable {
        /// The transaction ID (or event ID) of the echo.
        public let id: String
        public let state: LocalSendState

        public init(id: String, state: LocalSendState) {
            self.id = id
            self.state = state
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

    private var earlierEchoes: Set<String>?
    private var echoId: String?

    public init() {}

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
            echoId = echoes.first { !earlierEchoes.contains($0.id) }?.id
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
