import Models
import Testing

/// MATRIX-265: the receipts of the room chat and of the thread panel.
struct TimelineReadReceiptRuleTests {
    @Test func roomTimelineSendsReadAndFullyRead() {
        #expect(TimelineReadReceiptRule.sendsReadReceipt(isThreadTimeline: false))
        #expect(TimelineReadReceiptRule.sendsFullyReadMarker(isThreadTimeline: false))
    }

    @Test func threadTimelineSendsReadOnly() {
        #expect(TimelineReadReceiptRule.sendsReadReceipt(isThreadTimeline: true))
        #expect(!TimelineReadReceiptRule.sendsFullyReadMarker(isThreadTimeline: true))
    }
}
