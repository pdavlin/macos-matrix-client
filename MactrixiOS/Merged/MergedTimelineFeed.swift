import Core
import MatrixRustSDK
import Models

/// Adapts a merged chat's `MergedLiveTimeline` to the iOS container's feed
/// (MATRIX-280), as `LiveTimelineFeed` adapts one room's timeline.
///
/// The rows are the shared merge (`MergedTimelineMerger`,
/// `MergedTimelineRowBuilder`): every member room's events by time, the
/// source notes that name each run's network, the day dividers, the merged
/// read marker, and the timeline start once every member reached its start.
/// The feed adds no SDK calls: back-pagination, the bottom state, and the
/// retry go to the merged timeline, which pages every member that holds the
/// boundary, as on the Mac.
@MainActor
final class MergedTimelineFeed: TimelineFeed {
    let timeline: MergedLiveTimeline

    init(timeline: MergedLiveTimeline) {
        self.timeline = timeline
    }

    var displayRows: [TimelineRow] {
        timeline.rows
    }

    func drainRowChanges() -> [TimelineRowChange] {
        timeline.drainRowChanges().map { update in
            TimelineRowChange(change: update.change, rows: update.rows)
        }
    }

    /// The merged timeline publishes `rows` with each batch of row changes,
    /// so one read covers the rows.
    func touchObservedState() {
        _ = timeline.rows
        _ = timeline.typingUserIds
        _ = timeline.isPaginating
        _ = timeline.paginationFailure
        _ = timeline.scrollToBottomRequests
        _ = timeline.focusedEvent
    }

    var typingNames: [String] { timeline.typingNames }
    var isPaginating: Bool { timeline.isPaginating }
    var paginationFailure: String? { timeline.paginationFailure }
    var isAtBottom: Bool { timeline.isAtBottom }
    var unseenArrivals: Int { timeline.unseenArrivals }
    var scrollToBottomRequests: Int { timeline.scrollToBottomRequests }

    /// The room and the event: the same event ID can be in two member rooms.
    var focusRequestId: String? {
        timeline.focusedEvent.map { "\($0.roomId) \($0.eventId.id)" }
    }

    func itemIndexOfFocusRequest() -> Int? {
        guard let focus = timeline.focusedEvent,
              let rowId = timeline.rowId(ofEvent: focus.eventId, inRoom: focus.roomId)
        else { return nil }
        return timeline.rows.firstIndex { $0.uniqueId == rowId }
    }

    func setAtBottom(_ atBottom: Bool) {
        timeline.setAtBottom(atBottom)
    }

    func requestScrollToBottom() {
        timeline.requestScrollToBottom()
    }

    func fetchOlderMessages() async {
        await timeline.paginateBackwards()
    }

    func retryPagination() {
        timeline.retryPagination()
    }
}
