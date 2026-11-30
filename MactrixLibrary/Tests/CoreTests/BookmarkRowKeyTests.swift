@testable import Core
import MatrixRustSDK
import Models
import Testing

/// MATRIX-254: the bookmark key of a timeline row's event, which the Mac row
/// and the iOS row both read for the bookmark mark (MATRIX-208).
struct BookmarkRowKeyTests {
    @Test func aSentEventHasAKeyInItsRoom() {
        let key = BookmarksModel.key(roomId: "!room:davlin.io", item: .eventId(eventId: "$event"))
        #expect(key == BookmarkKey(roomId: "!room:davlin.io", eventId: "$event"))
    }

    /// A local echo has a transaction ID only, and is never bookmarked.
    @Test func aLocalEchoHasNoKey() {
        #expect(BookmarksModel.key(roomId: "!room:davlin.io", item: .transactionId(transactionId: "txn1")) == nil)
    }

    /// A transaction ID that looks like an event ID is still not one.
    @Test func aTransactionIdNeverActsAsAnEventId() {
        #expect(BookmarksModel.key(roomId: "!room:davlin.io", item: .transactionId(transactionId: "$event")) == nil)
    }
}
