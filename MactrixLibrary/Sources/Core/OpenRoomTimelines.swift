import Foundation
import MatrixRustSDK

/// The room timelines that are open now, by room ID (MATRIX-326). Mark as
/// Read sends its receipt through the open timeline of a room when there is
/// one, so it does not build a second one (`MatrixClient.markAsRead`).
///
/// Only a room timeline (`.live(hideThreadedEvents: true)`) is an entry: its
/// receipt is for the main thread. A thread timeline sends threaded
/// receipts, so it is never an entry. The table holds each timeline weakly,
/// so a closed view leaves no timeline here. When two views show one room,
/// the last one to load is the entry. When that view closes, Mark as Read
/// builds a new send-only timeline, also when the other view of the room
/// stays open.
///
/// A sign-out (`MatrixClient.reset()`) empties the table, so Mark as Read
/// does not use a timeline that was open at the sign-out. A timeline load
/// that ends after the reset can still add an entry. Mark as Read through
/// it then fails and logs the failure; it sends no wrong receipt.
@MainActor
enum OpenRoomTimelines {
    private final class Entry {
        weak var timeline: Timeline?

        init(_ timeline: Timeline) {
            self.timeline = timeline
        }
    }

    private static var entries: [String: Entry] = [:]

    /// Records the loaded SDK timeline of a room view as the open timeline
    /// of its room. A thread timeline is not recorded.
    ///
    /// - Parameter timeline: the view's timeline.
    static func register(_ timeline: LiveTimeline) {
        guard let sdkTimeline = timeline.timeline else { return }
        register(sdkTimeline, roomId: timeline.room.id, isThread: timeline.focusedThreadId != nil)
    }

    /// Records `timeline` as the open timeline of `roomId`, unless it is a
    /// thread timeline. The tests call it with fake timelines.
    ///
    /// - Parameters:
    ///   - timeline: the SDK timeline. The table holds it weakly.
    ///   - roomId: its room.
    ///   - isThread: whether its focus is a thread.
    static func register(_ timeline: Timeline, roomId: String, isThread: Bool) {
        guard !isThread else { return }
        entries = entries.filter { $0.value.timeline != nil }
        entries[roomId] = Entry(timeline)
    }

    /// The open room timeline of the room, or nil.
    ///
    /// - Parameter roomId: the room.
    static func mainTimeline(ofRoom roomId: String) -> Timeline? {
        entries[roomId]?.timeline
    }

    /// Forgets every entry: the session ends (`MatrixClient.reset()`).
    static func removeAll() {
        entries = [:]
    }
}
