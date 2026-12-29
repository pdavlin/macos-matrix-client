import Foundation

/// One visit of a room's timeline on screen (MATRIX-330): `room.open` and
/// `room.close`.
///
/// The screen that shows the room makes the visit and ends it when the room
/// goes away; the room's `LiveTimeline` tells it the first rows, the sends
/// and the back-paginations. `room.open` goes out at the first rows, so it
/// carries the load time; a room that closes before its first rows sends it
/// at the end with no load time.
///
/// The time in the background is not part of a visit's dwell:
/// - Mac (the background is the time the app is not active): the dwell
///   clock pauses, and continues at the next activation. No events.
/// - iOS (which can kill the app in the background): each open visit sends
///   its `room.close` at the background, and a `room.open` with the source
///   `resume` at the next foreground. Each segment has the visit's
///   `visit_id`, so that the review can join them.
@MainActor
public final class AnalyticsRoomVisit {
    public let roomID: AnalyticsID
    /// The ID of the visit, the same in each segment.
    public let visitID = UUID()
    public private(set) var source: AnalyticsEvent.RoomOpenSource
    private let network: ChatListNetwork?
    private var unread: Int
    private var mentions: Int
    /// The start of the visit, or of its iOS segment: for the load time.
    private var openedAt: ContinuousClock.Instant
    /// The active dwell before the running part.
    private var dwell: Duration = .zero
    /// The start of the running part of the dwell, or nil while paused.
    private var runningSince: ContinuousClock.Instant?
    private let readCounts: (@MainActor () -> (unread: Int, mentions: Int))?
    private let record: @MainActor (AnalyticsEvent) -> Void
    private let now: @MainActor () -> ContinuousClock.Instant
    private weak var registry: AnalyticsVisitRegistry?

    public private(set) var sent = 0
    public private(set) var backPages = 0
    private var hasSentOpen = false
    public private(set) var hasEnded = false
    /// iOS: the segment is closed while the app is in the background.
    public private(set) var isSuspended = false
    /// The visit sent its `read.mark` with the source `open`.
    public var hasSentReadOnOpen = false

    /// The room had unread messages or mentions when it opened.
    public var openedUnread: Bool {
        unread > 0 || mentions > 0
    }

    /// - Parameters:
    ///   - unread: the room's unread count when it opened.
    ///   - mentions: the room's unread mentions when it opened.
    ///   - readCounts: the room's counts now, for the `room.open` after a
    ///     return from the iOS background. Nil: 0 and 0.
    ///   - registry: the visits that the app's background and foreground
    ///     reach. Nil: none.
    public init(
        roomID: AnalyticsID,
        source: AnalyticsEvent.RoomOpenSource,
        network: ChatListNetwork?,
        unread: Int,
        mentions: Int,
        readCounts: (@MainActor () -> (unread: Int, mentions: Int))? = nil,
        registry: AnalyticsVisitRegistry? = .shared,
        record: @escaping @MainActor (AnalyticsEvent) -> Void = { AnalyticsRecorder.shared.record($0) },
        now: @escaping @MainActor () -> ContinuousClock.Instant = { .now }
    ) {
        self.roomID = roomID
        self.source = source
        self.network = network
        self.unread = unread
        self.mentions = mentions
        self.readCounts = readCounts
        self.record = record
        self.now = now
        self.registry = registry
        openedAt = now()
        runningSince = openedAt
        registry?.add(self)
    }

    /// The timeline has rows. The first call sends `room.open`.
    public func noteRows() {
        guard !hasSentOpen, !hasEnded, !isSuspended else { return }
        sendOpen(msToFirstRows: (now() - openedAt).milliseconds)
    }

    /// An own message went to the send queue from this room.
    public func noteSent() {
        guard !hasEnded else { return }
        sent += 1
    }

    /// A back-pagination ran.
    public func noteBackPage() {
        guard !hasEnded else { return }
        backPages += 1
    }

    /// The room went away: `room.close`. Only the first call counts.
    public func end() {
        registry?.remove(self)
        guard !hasEnded else { return }
        hasEnded = true
        guard !isSuspended else { return }
        sendClose()
    }

    /// Mac: the app stopped being active. The dwell clock stops.
    public func pause() {
        guard !hasEnded, let runningSince else { return }
        dwell += now() - runningSince
        self.runningSince = nil
    }

    /// Mac: the app is active again. The dwell clock goes on.
    public func continueDwell() {
        guard !hasEnded, !isSuspended, runningSince == nil else { return }
        runningSince = now()
    }

    /// iOS: the app went to the background. `room.close` with the dwell and
    /// the counts of the segment.
    public func suspend() {
        guard !hasEnded, !isSuspended else { return }
        sendClose()
        isSuspended = true
        runningSince = nil
    }

    /// iOS: the app came back. A `room.open` of a new segment with the
    /// source `resume` and no load time, then a new dwell.
    public func resume() {
        guard !hasEnded, isSuspended else { return }
        isSuspended = false
        source = .resume
        (unread, mentions) = readCounts?() ?? (0, 0)
        openedAt = now()
        runningSince = openedAt
        dwell = .zero
        sent = 0
        backPages = 0
        sendOpen(msToFirstRows: nil)
    }

    private func sendClose() {
        if !hasSentOpen {
            sendOpen(msToFirstRows: nil)
        }
        let total = dwell + (runningSince.map { now() - $0 } ?? .zero)
        record(.roomClose(roomID: roomID, visitID: visitID, dwellMs: total.milliseconds, sent: sent, backPages: backPages))
    }

    private func sendOpen(msToFirstRows: Int?) {
        hasSentOpen = true
        record(.roomOpen(
            roomID: roomID,
            visitID: visitID,
            source: source,
            network: network,
            unread: unread,
            mentions: mentions,
            msToFirstRows: msToFirstRows
        ))
    }
}

/// The room visits that did not end, for the app's background and
/// foreground (MATRIX-330). The app uses `shared`; a test makes its own.
@MainActor
public final class AnalyticsVisitRegistry {
    public static let shared = AnalyticsVisitRegistry()

    private var visits: [ObjectIdentifier: WeakVisit] = [:]

    private struct WeakVisit {
        weak var visit: AnalyticsRoomVisit?
    }

    public init() {}

    func add(_ visit: AnalyticsRoomVisit) {
        visits[ObjectIdentifier(visit)] = WeakVisit(visit: visit)
    }

    func remove(_ visit: AnalyticsRoomVisit) {
        visits[ObjectIdentifier(visit)] = nil
    }

    /// The app went to the background: on the Mac each visit's dwell
    /// pauses; on iOS each visit closes its segment.
    public func appDidEnterBackground(platform: AnalyticsPlatform = .current) {
        for visit in openVisits() {
            switch platform {
            case .mac: visit.pause()
            case .ios: visit.suspend()
            }
        }
    }

    /// The app became active: on the Mac each dwell goes on; on iOS each
    /// visit opens a new segment.
    public func appDidBecomeActive(platform: AnalyticsPlatform = .current) {
        for visit in openVisits() {
            switch platform {
            case .mac: visit.continueDwell()
            case .ios: visit.resume()
            }
        }
    }

    private func openVisits() -> [AnalyticsRoomVisit] {
        visits = visits.filter { $0.value.visit != nil }
        return visits.values.compactMap(\.visit)
    }
}
