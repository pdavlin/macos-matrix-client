import Foundation
@testable import MactrixiOS
import Models
import UI

/// The timeline of `TimelineComposerInsetTests`: text messages of one and two
/// lines, newest first, that arrive when the test says so.
@MainActor
final class InsetFeed: TimelineFeed {
    private(set) var displayRows: [TimelineRow] = []
    private var pending: [TimelineRowChange] = []
    private var sequence = 0
    let typingNames: [String] = []
    let isPaginating = false
    let paginationFailure: String? = nil
    private(set) var isAtBottom = true
    let unseenArrivals = 0
    private(set) var scrollToBottomRequests = 0
    var focusRequestId: String? { nil }

    /// `tallMessage` is the index of a message that is taller than a phone.
    init(count: Int, tallMessage: Int? = nil) {
        for index in (0 ..< count).reversed() {
            displayRows.insert(nextRow(isTall: index == tallMessage), at: 0)
        }
    }

    var ids: [String] { displayRows.map(\.uniqueId) }
    var newestId: String { displayRows[0].uniqueId }

    private func nextRow(isTall: Bool = false) -> TimelineRow {
        sequence += 1
        let bodies = [
            "Short.",
            "A message that is long enough to take two lines at the width of a phone, and one line in landscape.",
            "The train leaves at 18:04 from platform 7.",
        ]
        return TimelineFixtureEvent(
            sender: "@ada:fixture",
            name: "Ada",
            date: Date(timeIntervalSince1970: TimeInterval(sequence * 60)),
            body: isTall ? String(repeating: bodies[1] + " ", count: 30) : bodies[sequence % bodies.count],
            reactionPills: []
        ).row
    }

    func arrive() {
        let row = nextRow()
        displayRows.insert(row, at: 0)
        pending.append(TimelineRowChange(change: .insert(index: 0, count: 1), rows: [row]))
    }

    func drainRowChanges() -> [TimelineRowChange] {
        defer { pending.removeAll() }
        return pending
    }

    func touchObservedState() {}
    func itemIndexOfFocusRequest() -> Int? {
        nil
    }

    func setAtBottom(_ atBottom: Bool) {
        isAtBottom = atBottom
    }

    func requestScrollToBottom() {
        scrollToBottomRequests += 1
    }

    func fetchOlderMessages() async {}
    func retryPagination() {}
}

@MainActor
extension TimelineRowContext {
    static var insetTests: TimelineRowContext {
        TimelineRowContext(
            timeline: nil,
            imageLoader: nil,
            ownUserId: "@me:fixture",
            showsReadReceipts: false,
            typography: .default,
            retryPagination: {}
        )
    }
}
