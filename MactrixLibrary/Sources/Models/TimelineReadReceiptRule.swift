import Foundation

/// The read receipts that a Mac timeline view sends (MATRIX-265). The SDK
/// makes each receipt: the app calls `Timeline.markAsRead(receiptType:)`
/// and the SDK picks the event and the receipt thread.
///
/// - While the view shows, `.read` on the latest event of its timeline. On a
///   room timeline (`.live(hideThreadedEvents: true)`) the SDK sends a
///   receipt for the main thread. On a thread timeline (`.thread`) it sends a
///   threaded receipt with the thread root as `thread_id` (MSC3771), so the
///   thread is read on the other devices too.
/// - When the view closes, `.fullyRead` (the room's `m.fully_read` marker)
///   only from a room timeline. The SDK always sends that marker unthreaded,
///   and on a thread timeline its target is the newest thread reply. That
///   reply can be older than the newest main-timeline message, and the SDK
///   compares the old marker only with the events of the thread timeline,
///   so the marker could move back. The marker belongs to the main timeline.
public enum TimelineReadReceiptRule {
    /// Whether the view sends `.read` while it shows: always. A thread
    /// timeline gets a threaded receipt.
    public static func sendsReadReceipt(isThreadTimeline _: Bool) -> Bool {
        true
    }

    /// Whether the view sends `.fullyRead` when it closes: only for a room
    /// timeline.
    public static func sendsFullyReadMarker(isThreadTimeline: Bool) -> Bool {
        !isThreadTimeline
    }
}
