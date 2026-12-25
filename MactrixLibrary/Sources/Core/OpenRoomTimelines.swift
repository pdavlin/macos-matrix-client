import Foundation
import MatrixRustSDK

/// The room timelines that are open now, by room ID (MATRIX-326). Mark as
/// Read sends its receipt through the open timeline of a room when there is
/// one, so it does not build a second one (`MatrixClient.markAsRead`).
///
/// Only a room timeline (`.live(hideThreadedEvents: true)`) registers: its
/// receipt is for the main thread. A thread timeline sends threaded
/// receipts, so it does not register. The table holds each timeline weakly,
/// so a closed view leaves no timeline here. When two views show one room,
/// the last one to load is the entry.
@MainActor
enum OpenRoomTimelines {
    private final class Entry {
        weak var timeline: LiveTimeline?

        init(_ timeline: LiveTimeline) {
            self.timeline = timeline
        }
    }

    private static var entries: [String: Entry] = [:]

    /// Records `timeline` as the open timeline of its room. A thread
    /// timeline is not recorded.
    static func register(_ timeline: LiveTimeline) {
        guard timeline.focusedThreadId == nil else { return }
        entries = entries.filter { $0.value.timeline != nil }
        entries[timeline.room.id] = Entry(timeline)
    }

    /// The loaded SDK timeline of the room's open room view, or nil.
    ///
    /// - Parameter roomId: the room.
    static func mainTimeline(ofRoom roomId: String) -> Timeline? {
        guard let live = entries[roomId]?.timeline, live.focusedThreadId == nil else { return nil }
        return live.timeline
    }
}
