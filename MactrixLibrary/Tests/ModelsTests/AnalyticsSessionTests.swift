import Foundation
@testable import Models
import Testing

/// MATRIX-330: the session ID rule, the room visit, and the send
/// acknowledgements.
@MainActor
struct AnalyticsSessionTests {
    // MARK: - Session ID

    private let start = Date(timeIntervalSince1970: 1_000_000)

    @Test func theMacKeepsItsSessionInTheBackground() {
        var clock = AnalyticsSessionClock(renewsAfterBackground: false)
        let first = clock.sessionID
        #expect(clock.becameActive(at: start) == .first)
        #expect(clock.enteredBackground(at: start.addingTimeInterval(10)) == 10)
        #expect(clock.becameActive(at: start.addingTimeInterval(3600)) == .returned(gap: 3590))
        #expect(clock.sessionID == first)
    }

    /// iOS: a new session after more than 5 minutes in the background.
    @Test func iOSRenewsAfterFiveMinutes() {
        var clock = AnalyticsSessionClock(renewsAfterBackground: true)
        let first = clock.sessionID
        _ = clock.becameActive(at: start)
        _ = clock.enteredBackground(at: start)
        _ = clock.becameActive(at: start.addingTimeInterval(300))
        #expect(clock.sessionID == first)
        _ = clock.enteredBackground(at: start.addingTimeInterval(300))
        _ = clock.becameActive(at: start.addingTimeInterval(601))
        #expect(clock.sessionID != first)
    }

    @Test func aRepeatedActivationCountsOnce() {
        var clock = AnalyticsSessionClock(renewsAfterBackground: true)
        #expect(clock.becameActive(at: start) == .first)
        #expect(clock.becameActive(at: start) == .repeated)
        #expect(clock.enteredBackground(at: start) == 0)
        #expect(clock.enteredBackground(at: start) == nil)
    }

    /// Each launch has a new session: two recorders, two IDs.
    @Test func eachLaunchHasANewSession() {
        #expect(AnalyticsRecorder().sessionID != AnalyticsRecorder().sessionID)
    }

    // MARK: - Room visit

    private final class Events {
        var list: [AnalyticsEvent] = []
    }

    private final class FakeClock {
        var now = ContinuousClock.now
    }

    private func visit(
        _ events: Events,
        _ clock: FakeClock,
        registry: AnalyticsVisitRegistry? = nil
    ) -> AnalyticsRoomVisit {
        AnalyticsRoomVisit(
            roomID: AnalyticsID("!a:x"),
            source: .sidebar,
            network: .signal,
            unread: 4,
            mentions: 1,
            readCounts: { (0, 0) },
            registry: registry,
            record: { events.list.append($0) },
            now: { clock.now }
        )
    }

    @Test func aVisitSendsOpenAtTheFirstRowsAndCloseAtTheEnd() {
        let events = Events()
        let clock = FakeClock()
        let visit = visit(events, clock)
        clock.now += .milliseconds(150)
        visit.noteRows()
        visit.noteRows()
        visit.noteSent()
        visit.noteBackPage()
        visit.noteBackPage()
        clock.now += .seconds(10)
        visit.end()
        visit.end()
        visit.noteSent()
        let room = AnalyticsID("!a:x")
        let id = visit.visitID
        #expect(events.list == [
            .roomOpen(roomID: room, visitID: id, source: .sidebar, network: .signal, unread: 4, mentions: 1, msToFirstRows: 150),
            .roomClose(roomID: room, visitID: id, dwellMs: 10150, sent: 1, backPages: 2),
        ])
    }

    /// iOS: the background closes the segment with the dwell so far; the
    /// foreground opens a new segment with the source `resume`, the counts
    /// of that time and no load time. Both segments have the visit's ID.
    @Test func theIOSBackgroundSplitsAVisit() {
        let events = Events()
        let clock = FakeClock()
        let registry = AnalyticsVisitRegistry()
        let visit = visit(events, clock, registry: registry)
        visit.noteRows()
        visit.noteSent()
        clock.now += .seconds(5)
        registry.appDidEnterBackground(platform: .ios)
        clock.now += .seconds(3600)
        registry.appDidEnterBackground(platform: .ios)
        registry.appDidBecomeActive(platform: .ios)
        clock.now += .seconds(2)
        visit.end()
        visit.end()
        registry.appDidBecomeActive(platform: .ios)
        let room = AnalyticsID("!a:x")
        let id = visit.visitID
        #expect(events.list == [
            .roomOpen(roomID: room, visitID: id, source: .sidebar, network: .signal, unread: 4, mentions: 1, msToFirstRows: 0),
            .roomClose(roomID: room, visitID: id, dwellMs: 5000, sent: 1, backPages: 0),
            .roomOpen(roomID: room, visitID: id, source: .resume, network: .signal, unread: 0, mentions: 0, msToFirstRows: nil),
            .roomClose(roomID: room, visitID: id, dwellMs: 2000, sent: 0, backPages: 0),
        ])
        #expect(events.list[2].props["ms_to_first_rows"] == nil)
        #expect(events.list[2].props["visit_id"] == .string(id.uuidString.lowercased()))
    }

    /// Mac: a deactivation sends nothing. The dwell counts only the active
    /// time, and the sends and back-paginations count across the pause.
    @Test func aMacDeactivationPausesTheDwell() {
        let events = Events()
        let clock = FakeClock()
        let registry = AnalyticsVisitRegistry()
        let visit = visit(events, clock, registry: registry)
        visit.noteRows()
        visit.noteSent()
        clock.now += .seconds(5)
        registry.appDidEnterBackground(platform: .mac)
        clock.now += .seconds(600)
        registry.appDidEnterBackground(platform: .mac)
        #expect(events.list.map(\.name) == [.roomOpen])
        registry.appDidBecomeActive(platform: .mac)
        clock.now += .seconds(3)
        registry.appDidBecomeActive(platform: .mac)
        visit.noteSent()
        visit.noteBackPage()
        clock.now += .seconds(1)
        visit.end()
        let room = AnalyticsID("!a:x")
        let id = visit.visitID
        #expect(events.list == [
            .roomOpen(roomID: room, visitID: id, source: .sidebar, network: .signal, unread: 4, mentions: 1, msToFirstRows: 0),
            .roomClose(roomID: room, visitID: id, dwellMs: 9000, sent: 2, backPages: 1),
        ])
    }

    /// Mac: a visit that ends while the app is not active counts the dwell
    /// to the pause only.
    @Test func aMacVisitThatEndsWhilePausedCountsTheActiveTime() {
        let events = Events()
        let clock = FakeClock()
        let registry = AnalyticsVisitRegistry()
        let visit = visit(events, clock, registry: registry)
        visit.noteRows()
        clock.now += .seconds(4)
        registry.appDidEnterBackground(platform: .mac)
        clock.now += .seconds(60)
        visit.end()
        registry.appDidBecomeActive(platform: .mac)
        #expect(events.list.map(\.name) == [.roomOpen, .roomClose])
        #expect(events.list.last?.props["dwell_ms"] == .integer(4000))
    }

    /// The registry reaches only the visits that did not end.
    @Test func anEndedVisitLeavesTheRegistry() {
        let events = Events()
        let clock = FakeClock()
        let registry = AnalyticsVisitRegistry()
        let ended = visit(events, clock, registry: registry)
        let open = visit(events, clock, registry: registry)
        ended.end()
        events.list.removeAll()
        registry.appDidEnterBackground(platform: .ios)
        #expect(events.list.count == 2)
        #expect(events.list.allSatisfy { $0.props["visit_id"] == .string(open.visitID.uuidString.lowercased()) })
    }

    /// A visit that ends while the app is in the background sent its
    /// `room.close` at the background already.
    @Test func aVisitThatEndsInTheBackgroundClosesOnce() {
        let events = Events()
        let clock = FakeClock()
        let visit = visit(events, clock)
        visit.noteRows()
        visit.suspend()
        visit.end()
        visit.resume()
        #expect(events.list.map(\.name) == [.roomOpen, .roomClose])
    }

    @Test func aVisitWithNoRowsSendsOpenWithNoTimeAtTheEnd() {
        let events = Events()
        let clock = FakeClock()
        let visit = visit(events, clock)
        clock.now += .seconds(2)
        visit.end()
        visit.noteRows()
        #expect(events.list.map(\.name) == [.roomOpen, .roomClose])
        #expect(events.list.first?.props["ms_to_first_rows"] == nil)
    }

    // MARK: - Send acknowledgements

    private func send(_ kind: AnalyticsEvent.MessageKind, at instant: ContinuousClock.Instant) -> AnalyticsSendAckTracker.Send {
        AnalyticsSendAckTracker.Send(kind: kind, length: 5, queuedAt: instant)
    }

    @Test func aSendIsAcknowledgedWhenItsEchoIsSent() {
        var tracker = AnalyticsSendAckTracker()
        let t0 = ContinuousClock.now
        let send = send(.text, at: t0)
        tracker.queued(send, existingEchoes: ["old"])
        #expect(!tracker.isIdle)
        // An old echo is never the send's.
        #expect(tracker.observe([.init(id: "old", state: .sending), .init(id: "new", state: .sending)], at: t0 + .milliseconds(5)).isEmpty)
        let resolved = tracker.observe([.init(id: "new", state: .sent)], at: t0 + .milliseconds(300))
        #expect(resolved == [.acknowledged(send, ms: 300)])
        #expect(tracker.isIdle)
    }

    /// The server's event can replace the echo before a `sent` state shows.
    @Test func anEchoThatGoesAwayIsAcknowledged() {
        var tracker = AnalyticsSendAckTracker()
        let t0 = ContinuousClock.now
        let send = send(.reply, at: t0)
        tracker.queued(send, existingEchoes: [])
        _ = tracker.observe([.init(id: "echo", state: .sending)], at: t0)
        #expect(tracker.observe([], at: t0 + .milliseconds(90)) == [.acknowledged(send, ms: 90)])
    }

    @Test func aFailedEchoIsAFailureWithACode() {
        var tracker = AnalyticsSendAckTracker()
        let t0 = ContinuousClock.now
        let send = send(.text, at: t0)
        tracker.queued(send, existingEchoes: [])
        _ = tracker.observe([.init(id: "echo", state: .sending)], at: t0)
        let resolved = tracker.observe([.init(id: "echo", state: .sendingFailed(message: "secret", isRecoverable: true))], at: t0)
        #expect(resolved == [.failed(send, reason: AnalyticsErrorCode(AnalyticsSendAckTracker.FailureCode.recoverable))])
    }

    /// A new ID that is sent already (an echo with its event ID) is not a
    /// waiting send's echo.
    @Test func aNewSentIDIsNotAnEcho() {
        var tracker = AnalyticsSendAckTracker()
        let t0 = ContinuousClock.now
        let send = send(.text, at: t0)
        tracker.queued(send, existingEchoes: [])
        #expect(tracker.observe([.init(id: "$event", state: .sent)], at: t0).isEmpty)
        #expect(!tracker.isIdle)
    }

    /// Two sends take their echoes in order.
    @Test func sendsTakeEchoesInOrder() {
        var tracker = AnalyticsSendAckTracker()
        let t0 = ContinuousClock.now
        let first = send(.text, at: t0)
        let second = send(.reply, at: t0 + .milliseconds(10))
        tracker.queued(first, existingEchoes: [])
        tracker.queued(second, existingEchoes: [])
        _ = tracker.observe([.init(id: "a", state: .sending), .init(id: "b", state: .sending)], at: t0)
        let resolved = tracker.observe([.init(id: "a", state: .sending), .init(id: "b", state: .sent)], at: t0 + .milliseconds(110))
        #expect(resolved == [.acknowledged(second, ms: 100)])
        #expect(tracker.drain() == [.unseen(first)])
        #expect(tracker.isIdle)
    }
}
