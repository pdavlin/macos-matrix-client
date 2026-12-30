import MatrixRustSDK
import Models

public extension MatrixRustSDK.TimelineFocus {
    /// The focus for `TimelineReadReceiptRule.sendsReadReceipt(through:)`
    /// (MATRIX-336). An event focus maps to `.event` for each thread mode:
    /// Round builds no event-focused timeline, and the rule refuses one.
    var receiptFocus: TimelineReadReceiptRule.ReceiptFocus {
        switch self {
        case let .live(hideThreadedEvents):
            .room(hidesThreadEvents: hideThreadedEvents)
        case let .thread(rootEventId):
            .thread(root: rootEventId)
        case .event:
            .event
        case .pinnedEvents:
            .pinnedEvents
        }
    }
}
