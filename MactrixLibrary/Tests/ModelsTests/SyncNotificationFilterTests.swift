import Foundation
import Models
import Testing

/// MATRIX-316, MATRIX-317: the new messages of each chat and answer. The item
/// of a message is also its event ID.
struct SyncNotificationFilterTests {
    private typealias Batch = SyncNotificationFilter<String>.Batch

    private static let start = Date(timeIntervalSince1970: 1000)
    private var filter = SyncNotificationFilter<String>(memory: .init(start: start))

    /// - Parameter seconds: after the memory began.
    private mutating func add(_ ids: String..., thread: String? = nil, in roomId: String = "!a", at seconds: TimeInterval = 1) {
        for id in ids {
            filter.add(.init(item: id, eventId: id, threadRoot: thread, sentAt: Self.start + seconds), in: roomId)
        }
    }

    private mutating func answer() -> [[String]] {
        filter.endAnswer().map { $0.messages.map(\.item) }
    }

    @Test
    mutating func eachChatHasOneBatchForEachAnswer() {
        #expect(!filter.hasWaitingMessages)
        add("1", "2")
        add("other", in: "!b")
        add("3")
        #expect(filter.hasWaitingMessages)
        #expect(answer() == [["1", "2", "3"], ["other"]])
        #expect(!filter.hasWaitingMessages)
        #expect(answer() == [])
        add("4")
        #expect(answer() == [["4"]])
    }

    /// After a lost position the server sends the old messages again.
    @Test
    mutating func theMessagesOfAnEarlierAnswerAreOld() {
        add("1", "2", "3")
        _ = filter.endAnswer()
        add("1", "2", "3")
        #expect(answer() == [])
        add("2", "3", "4", "5")
        #expect(answer() == [["4", "5"]])
        // More new ones than the limit: the old ones are not there.
        add("21", "22")
        #expect(answer() == [["21", "22"]])
    }

    @Test
    mutating func theNextLaunchKnowsTheLastMessages() {
        add("1", "2")
        add("other", in: "!b")
        _ = filter.endAnswer()
        #expect(filter.memory == .init(start: Self.start, last: ["!a": "2", "!b": "other"]))
        filter = SyncNotificationFilter(memory: filter.memory)
        add("1", "2", "3")
        add("other", in: "!b")
        #expect(answer() == [["3"]])
    }

    // MARK: The first start

    @Test
    mutating func theMessagesFromBeforeTheMemoryAreOld() {
        add("1", "2", at: -1)
        add("old", in: "!b", at: -1)
        add("new", in: "!b", at: 0)
        #expect(answer() == [["new"]])
        // The chat is known now: also a message of a bridge with an old time.
        add("3", at: -1)
        #expect(answer() == [["3"]])
        // A chat with no message in the first start, and a new chat.
        add("first", in: "!c")
        #expect(answer() == [["first"]])
    }

    /// The first start ended after its first answer.
    @Test
    mutating func anInterruptedFirstStartGoesOn() {
        add("1", at: -1)
        _ = filter.endAnswer()
        filter = SyncNotificationFilter(memory: filter.memory)
        add("1", at: -1)
        add("while closed", at: 5)
        add("old", in: "!b", at: -1)
        add("old", in: "!c", at: -1)
        add("while closed", in: "!c", at: 5)
        #expect(answer() == [["while closed"], ["while closed"]])
    }

    // MARK: Receipts

    private mutating func unread(receipts: Set<String> = [], threadReceipts: Set<String> = []) throws -> [String] {
        try #require(filter.endAnswer().first).withoutReceipt(receipts: receipts, threadReceipts: threadReceipts).map(\.item)
    }

    @Test
    mutating func aReceiptReadsTheMessagesUpToIt() throws {
        add("1", "2")
        add("reply", thread: "$root")
        add("3")
        #expect(try unread(receipts: ["2"]) == ["reply", "3"])
        add("4")
        #expect(try unread(receipts: ["unknown"]) == ["4"])
        add("5", "6")
        #expect(try unread(receipts: ["6"]) == [])
    }

    @Test
    mutating func aThreadReceiptReadsItsThreadOnly() throws {
        add("a1", thread: "$a")
        add("1")
        add("b1", thread: "$b")
        add("a2", thread: "$a")
        add("a3", thread: "$a")
        #expect(try unread(threadReceipts: ["a2"]) == ["1", "b1", "a3"])
    }
}
