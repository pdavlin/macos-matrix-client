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

/// MATRIX-326: the receipt on a notified event. Round sends no unthreaded
/// receipt.
struct NotifiedEventReceiptRuleTests {
    @Test func aThreadEventInTheStoreGetsAThreadedReceipt() {
        let receipt = TimelineReadReceiptRule.notifiedEventReceipt(threadRoot: "$root", isInStore: true, storedThreadRoot: "$root")
        #expect(receipt == .thread(root: "$root"))
    }

    @Test func aThreadEventThatIsNotInTheStoreGetsAThreadedReceipt() {
        let receipt = TimelineReadReceiptRule.notifiedEventReceipt(threadRoot: "$root", isInStore: false, storedThreadRoot: nil)
        #expect(receipt == .thread(root: "$root"))
    }

    /// A push that the extension did not resolve has no root: the stored
    /// event tells it.
    @Test func theStoredEventGivesTheRootThatThePushLacks() {
        let receipt = TimelineReadReceiptRule.notifiedEventReceipt(threadRoot: nil, isInStore: true, storedThreadRoot: "$root")
        #expect(receipt == .thread(root: "$root"))
    }

    @Test func aMainEventInTheStoreGetsNoReceipt() {
        #expect(TimelineReadReceiptRule.notifiedEventReceipt(threadRoot: nil, isInStore: true, storedThreadRoot: nil) == nil)
    }

    @Test func anEventWithNoKnownThreadThatIsNotInTheStoreGetsAMainReceipt() {
        #expect(TimelineReadReceiptRule.notifiedEventReceipt(threadRoot: nil, isInStore: false, storedThreadRoot: nil) == .main)
    }
}

/// MATRIX-336: the timelines that may send `.read`. Only those whose SDK
/// receipt is main or threaded, never unthreaded.
struct ReadReceiptFocusRuleTests {
    @Test(arguments: [
        (TimelineReadReceiptRule.ReceiptFocus.room(hidesThreadEvents: true), true),
        (.thread(root: "$root"), true),
        (.room(hidesThreadEvents: false), false),
        (.event, false),
        (.pinnedEvents, false),
    ])
    func onlyAMainOrAThreadTimelineSendsRead(focus: TimelineReadReceiptRule.ReceiptFocus, sends: Bool) {
        #expect(TimelineReadReceiptRule.sendsReadReceipt(through: focus) == sends)
    }
}
