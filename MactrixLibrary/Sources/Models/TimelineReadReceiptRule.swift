import Foundation

/// The read receipts that Round sends (MATRIX-265, MATRIX-326). The SDK
/// makes each receipt: the app calls `Timeline.markAsRead(receiptType:)`
/// and the SDK picks the event and the receipt thread from the timeline's
/// focus.
///
/// MATRIX-326: Round sends only main-thread and threaded `m.read`
/// receipts (MSC3771), never an unthreaded one. With threads on, the SDK's
/// unread count ignores a receipt whose target is a thread reply. On a cold
/// start it loads a stored unthreaded receipt before the main receipt, so
/// an unthreaded receipt on a thread reply makes the count stick
/// (MATRIX-328 is the SDK fix).
///
/// - While a view shows, `.read` on the latest event of its timeline. On a
///   room timeline (`.live(hideThreadedEvents: true)`) the SDK sends a
///   receipt for the main thread. On a thread timeline (`.thread`) it sends a
///   threaded receipt with the thread root as `thread_id`, so the thread is
///   read on the other devices too. A timeline with
///   `.live(hideThreadedEvents: false)` would send an unthreaded receipt:
///   Round sends no receipt through one.
/// - Mark as Read (the room menu, the merged chat menu, the chat list, the
///   notification action) sends `.read` through a room timeline, so the
///   receipt is for the main thread, and then clears the marked-unread flag.
/// - When a view closes, `.fullyRead` (the room's `m.fully_read` marker)
///   only from a room timeline. The SDK always sends that marker unthreaded,
///   and that is correct: it is account data, not an `m.read` receipt. On a
///   thread timeline its target is the newest thread reply. That reply can
///   be older than the newest main-timeline message, and the SDK compares
///   the old marker only with the events of the thread timeline, so the
///   marker could move back. The marker belongs to the main timeline.
/// - A notification's Mark as Read also reads the notified event when Round
///   can lack it or when it is in a thread: see
///   `notifiedEventReceipt(threadRoot:isInStore:storedThreadRoot:)`.
///
/// MATRIX-336: the timelines that may send `.read` are in
/// `sendsReadReceipt(through:)`. An unthreaded `m.read` on a thread reply
/// that the server has for the account does not come from Round. The known
/// source is a bridge echo: mautrix-slack posts `read_markers` in the room
/// a moment after Round's main receipt, and the server stores that as an
/// unthreaded `m.read`. On 2026-12-28 all four such receipts on the server
/// came from mautrix-slack.
public enum TimelineReadReceiptRule {
    /// The focus of a timeline, for its `.read` receipts (MATRIX-336). The
    /// SDK picks the receipt thread from the focus
    /// (matrix-sdk-ui `src/timeline/controller/mod.rs`,
    /// `TimelineFocusKind::receipt_thread`, at the pinned SDK commit
    /// 5e0a2b8): a thread root gives a threaded receipt, a focus that hides
    /// the events of threads gives a main receipt, and every other focus
    /// gives an unthreaded receipt. `Room.markAsRead` builds a timeline with
    /// the default focus, a live timeline that shows the events of threads
    /// (matrix-sdk-ui `src/timeline/builder.rs`, `TimelineBuilder::new`).
    public enum ReceiptFocus: Equatable, Sendable {
        /// A live room timeline. `hidesThreadEvents` is the SDK's
        /// `hideThreadedEvents`.
        case room(hidesThreadEvents: Bool)
        /// A thread timeline.
        case thread(root: String)
        /// A timeline around one event (a permalink).
        case event
        /// The pinned events.
        case pinnedEvents
    }

    /// Whether Round may send `.read` (or `.readPrivate`) through a timeline
    /// with this focus: only a room timeline that hides the events of
    /// threads (a main receipt) and a thread timeline (a threaded receipt).
    /// Every other focus can give an unthreaded receipt, which can be on a
    /// thread reply. `.fullyRead` is not a read receipt and is not in this
    /// rule.
    ///
    /// ```swift
    /// TimelineReadReceiptRule.sendsReadReceipt(through: .room(hidesThreadEvents: false))
    /// // false
    /// ```
    ///
    /// - Parameter focus: the focus of the timeline.
    /// - Returns: True if the timeline may send `.read`.
    public static func sendsReadReceipt(through focus: ReceiptFocus) -> Bool {
        switch focus {
        case let .room(hidesThreadEvents):
            hidesThreadEvents
        case .thread:
            true
        case .event, .pinnedEvents:
            false
        }
    }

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

    /// The receipt thread of a receipt on one notified event (MATRIX-255,
    /// MATRIX-326).
    public enum NotifiedEventReceipt: Equatable, Sendable {
        /// A threaded receipt with this thread root as `thread_id`.
        case thread(root: String)
        /// A receipt for the main thread.
        case main
    }

    /// The receipt that a notification's Mark as Read sends on the notified
    /// event, after the chat's main receipt (`MatrixClient.markAsRead`).
    ///
    /// - The thread root is known (from the notification, else from the
    ///   event in the store): a threaded receipt on the event, also when
    ///   the store has the event. The chat's main receipt does not read a
    ///   thread reply. A receipt does not move back on the server, so an
    ///   older event changes nothing.
    /// - No thread root, and the store has the event: no receipt. The
    ///   event is in the main timeline, and the chat's main receipt is on
    ///   it or on a newer event.
    /// - No thread root, and the store does not have the event (a push that
    ///   the extension did not resolve, with no sync): a main receipt. The
    ///   app cannot tell the thread. If the event is a thread reply, the
    ///   server refuses the main receipt, the failure is logged, and the
    ///   reply stays unread. Round does not send an unthreaded receipt in
    ///   its place (see the type's doc comment).
    ///
    /// The Mac syncs, so it calls this only for an event in a thread.
    ///
    /// - Parameters:
    ///   - threadRoot: the thread root that the notification has, or nil.
    ///   - isInStore: whether a timeline of the room that shows the events
    ///     of threads has the event.
    ///   - storedThreadRoot: the thread root of the stored event, or nil.
    /// - Returns: The receipt, or nil for no receipt.
    ///
    /// ```swift
    /// TimelineReadReceiptRule.notifiedEventReceipt(threadRoot: "$root", isInStore: true, storedThreadRoot: nil)
    /// // .thread(root: "$root")
    /// ```
    public static func notifiedEventReceipt(threadRoot: String?, isInStore: Bool, storedThreadRoot: String?) -> NotifiedEventReceipt? {
        if let root = threadRoot ?? storedThreadRoot {
            return .thread(root: root)
        }
        return isInStore ? nil : .main
    }
}
