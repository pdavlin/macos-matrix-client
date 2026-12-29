import Foundation
import MatrixRustSDK
import Models
import OSLog

// MARK: - Usage events of a timeline (MATRIX-330)

public extension LiveTimeline {
    /// Starts the visit of this timeline on screen: `room.open` at its first
    /// rows. The screen calls it once, and `endVisit()` when the room goes
    /// away. A merged chat calls it for each member room.
    func startVisit(source: AnalyticsEvent.RoomOpenSource) {
        guard analyticsVisit == nil else { return }
        let counts = readCounts()
        analyticsVisit = AnalyticsRoomVisit(
            roomID: AnalyticsID(room.id),
            source: source,
            network: room.sidebarRoom.network,
            unread: counts.unread,
            mentions: counts.mentions,
            readCounts: { [weak self] in self?.readCounts() ?? (0, 0) }
        )
        if !timelineItems.isEmpty {
            analyticsVisit?.noteRows()
        }
    }

    /// Ends the visit: `room.close`, and a `message.send` with no
    /// acknowledgement time for each send that still waits.
    func endVisit() {
        for resolution in sendAcks.drain() {
            report(resolution)
        }
        analyticsVisit?.end()
        analyticsVisit = nil
    }

    /// The open room sent its read receipt: one `read.mark` with the source
    /// `open` a visit, only when the room had unread messages or mentions.
    func noteReadOnOpen() {
        guard let visit = analyticsVisit, visit.openedUnread, !visit.hasSentReadOnOpen else { return }
        visit.hasSentReadOnOpen = true
        AnalyticsRecorder.note(.readMark(roomID: visit.roomID, action: .read, source: .open))
    }
}

extension LiveTimeline {
    /// The room's unread messages and mentions now.
    private func readCounts() -> (unread: Int, mentions: Int) {
        let info = room.sidebarRoom.roomInfo
        return (Int(info?.numUnreadMessages ?? 0), Int(info?.numUnreadMentions ?? 0))
    }

    var analyticsRoomID: AnalyticsID {
        AnalyticsID(room.id)
    }

    /// After each batch of diffs: the first rows, and the send states of the
    /// own local echoes.
    func noteTimelineChangesForAnalytics() {
        if !timelineItems.isEmpty {
            analyticsVisit?.noteRows()
        }
        guard !sendAcks.isIdle else { return }
        for resolution in sendAcks.observe(localEchoes(), at: .now) {
            report(resolution)
        }
    }

    /// A message went to the send queue of this timeline: its
    /// acknowledgement comes as a send state of its local echo.
    func noteQueuedSend(kind: AnalyticsEvent.MessageKind, length: Int?) {
        analyticsVisit?.noteSent()
        sendAcks.queued(
            AnalyticsSendAckTracker.Send(kind: kind, length: length, queuedAt: .now),
            existingEchoes: localEchoes().map(\.id)
        )
    }

    /// A send whose answer this timeline does not see as an echo (an edit,
    /// a reaction, media, a message to another thread timeline): `msToAck`
    /// is the time the SDK call took, or nil.
    func noteSend(kind: AnalyticsEvent.MessageKind, length: Int? = nil, msToAck: Int?, countsInVisit: Bool = true) {
        if countsInVisit {
            analyticsVisit?.noteSent()
        }
        AnalyticsRecorder.note(.messageSend(roomID: analyticsRoomID, kind: kind, length: length, msToAck: msToAck))
    }

    func noteSendFailed(kind: AnalyticsEvent.MessageKind, error: any Error) {
        AnalyticsRecorder.note(.messageSendFailed(roomID: analyticsRoomID, kind: kind, reason: AnalyticsErrorCode(error: error)))
    }

    /// `timeline.back_paginate`, and a back page of the visit.
    func noteBackPagination(since start: ContinuousClock.Instant, result: AnalyticsEvent.PaginateResult) {
        analyticsVisit?.noteBackPage()
        let ms = (ContinuousClock.now - start).milliseconds
        AnalyticsRecorder.note(.timelineBackPaginate(roomID: analyticsRoomID, ms: ms, result: result))
    }

    /// Runs the start of a media send, and reports a failure to start.
    func reportingMediaStartFailure<Handle>(_ start: () throws -> Handle) throws -> Handle {
        do {
            return try start()
        } catch {
            noteSendFailed(kind: .media, error: error)
            throw error
        }
    }

    /// Starts the report of one media send: call the result with nil when
    /// the upload and the send ended, or with the error. The time is the
    /// upload and the send.
    func mediaSendReport() -> @MainActor (_ error: (any Error)?) -> Void {
        analyticsVisit?.noteSent()
        let roomID = analyticsRoomID
        let started = ContinuousClock.now
        return { error in
            if let error {
                AnalyticsRecorder.note(.messageSendFailed(roomID: roomID, kind: .media, reason: AnalyticsErrorCode(error: error)))
            } else {
                let ms = (ContinuousClock.now - started).milliseconds
                AnalyticsRecorder.note(.messageSend(roomID: roomID, kind: .media, length: nil, msToAck: ms))
            }
        }
    }

    /// The kind of a text send on `route`.
    func sendKind(on route: ReplyRoute?) -> AnalyticsEvent.MessageKind {
        switch route {
        case .thread: .threadReply
        case .plain: .reply
        case nil: focusedThreadId == nil ? .text : .threadReply
        }
    }

    /// Seconds since the own message `itemId` was sent, for
    /// `message.edit_own` and `message.redact_own`. Nil if this timeline
    /// does not hold it.
    func secondsSinceSend(of itemId: MatrixRustSDK.EventOrTransactionId) -> Int? {
        let item = timelineItems.lazy.compactMap { $0.asEvent() }.last { $0.eventOrTransactionId.id == itemId.id }
        return item.map { max(0, Int(Date().timeIntervalSince($0.date))) }
    }

    /// The local echoes at the newest end, oldest first. Local echoes are
    /// always there.
    private func localEchoes() -> [AnalyticsSendAckTracker.Echo] {
        timelineItems.suffix(40).compactMap { item in
            guard let event = item.asEvent(), let state = event.sendState else { return nil }
            return AnalyticsSendAckTracker.Echo(id: event.eventOrTransactionId.id, state: state)
        }
    }

    private func report(_ resolution: AnalyticsSendAckTracker.Resolution) {
        switch resolution {
        case let .acknowledged(send, ms):
            AnalyticsRecorder.note(.messageSend(roomID: analyticsRoomID, kind: send.kind, length: send.length, msToAck: ms))
        case let .failed(send, reason):
            AnalyticsRecorder.note(.messageSendFailed(roomID: analyticsRoomID, kind: send.kind, reason: reason))
        case let .unseen(send):
            AnalyticsRecorder.note(.messageSend(roomID: analyticsRoomID, kind: send.kind, length: send.length, msToAck: nil))
        }
    }
}

extension LiveTimeline {
    /// A timeline that did not start: the log line, the `app.error`
    /// (MATRIX-330), and the message on screen.
    func configureFailed(_ error: any Error) {
        Logger.liveTimeline.error("failed to configure timeline: \(String(describing: error), privacy: .public)")
        AnalyticsRecorder.note(.error(area: .timeline, code: AnalyticsErrorCode(error: error)))
        errorMessage = error.localizedDescription
    }
}
