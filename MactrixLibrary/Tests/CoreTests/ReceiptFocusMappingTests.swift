@testable import Core
import MatrixRustSDK
import Models
import Testing

/// MATRIX-336: the SDK timeline focus, mapped for the `.read` rule, and the
/// focus of each timeline through which Round sends `.read`.
struct ReceiptFocusMappingTests {
    @Test(arguments: [
        (TimelineFocus.live(hideThreadedEvents: true), TimelineReadReceiptRule.ReceiptFocus.room(hidesThreadEvents: true)),
        (.live(hideThreadedEvents: false), .room(hidesThreadEvents: false)),
        (.thread(rootEventId: "$root"), .thread(root: "$root")),
        (.event(eventId: "$e", numContextEvents: 20, threadMode: .forceThread), .event),
        (.event(eventId: "$e", numContextEvents: 20, threadMode: .automatic(hideThreadedEvents: true)), .event),
        (.pinnedEvents, .pinnedEvents),
    ])
    func eachFocusMaps(focus: TimelineFocus, expected: TimelineReadReceiptRule.ReceiptFocus) {
        #expect(focus.receiptFocus == expected)
    }

    /// The send-only timeline of Mark as Read.
    @Test @MainActor func theSendOnlyTimelineMaySendRead() {
        let focus = MatrixClient.forwardTimelineConfiguration.focus
        #expect(TimelineReadReceiptRule.sendsReadReceipt(through: focus.receiptFocus))
    }

    /// The lookup timeline of a notification's Mark as Read shows the
    /// events of threads, so it must send no `.read`.
    @Test @MainActor func theNotificationLookupTimelineMayNotSendRead() {
        let focus = MatrixClient.notifiedEventLookupConfiguration.focus
        #expect(focus == .live(hideThreadedEvents: false))
        #expect(!TimelineReadReceiptRule.sendsReadReceipt(through: focus.receiptFocus))
    }
}
