import Models
import Testing

/// MATRIX-255: the wait of an iOS notification reply for its send.
struct LocalEchoSendWatchTests {
    private typealias Echo = LocalEchoSendWatch.Echo

    private let earlierFailure = Echo(id: "old", state: .sendingFailed(message: "Too large", isRecoverable: false), body: "hi")

    /// The first update holds the items from before the send.
    private func watch(after earlier: [Echo] = []) -> LocalEchoSendWatch {
        var watch = LocalEchoSendWatch(text: "hi")
        #expect(watch.update(echoes: earlier, isSendQueueEnabled: true) == nil)
        return watch
    }

    @Test func theNewEchoThatIsSentEndsTheWait() {
        var watch = watch()
        #expect(watch.update(echoes: [Echo(id: "txn", state: .sending, body: "hi")], isSendQueueEnabled: true) == nil)
        #expect(watch.update(echoes: [Echo(id: "txn", state: .sent, body: "hi")], isSendQueueEnabled: true) == .sent)
    }

    @Test func aFailedSendEndsTheWaitWithItsMessage() {
        var watch = watch()
        let failed = Echo(id: "txn", state: .sendingFailed(message: "No network", isRecoverable: true), body: "hi")
        #expect(watch.update(echoes: [failed], isSendQueueEnabled: false) == .failed(message: "No network"))
    }

    /// A failed message from before the send is not this send.
    @Test func anEarlierFailedEchoIsNotTheSend() {
        var watch = watch(after: [earlierFailure])
        #expect(watch.update(echoes: [earlierFailure], isSendQueueEnabled: true) == nil)
        let echoes = [earlierFailure, Echo(id: "txn", state: .sending, body: "hi")]
        #expect(watch.update(echoes: echoes, isSendQueueEnabled: true) == nil)
        #expect(watch.update(echoes: [earlierFailure, Echo(id: "txn", state: .sent, body: "hi")], isSendQueueEnabled: true) == .sent)
    }

    /// The SDK stopped the queue for an earlier message: the echo stays
    /// pending with no failure of its own.
    @Test func aPendingEchoInAStoppedQueueFails() {
        var watch = watch()
        let pending = [Echo(id: "txn", state: .sending, body: "hi")]
        #expect(watch.update(echoes: pending, isSendQueueEnabled: false) == .failed(message: LocalEchoSendWatch.stoppedQueueMessage))
    }

    /// A sync's remote echo replaced the local echo.
    @Test func anEchoThatGoesAwayWasSent() {
        var watch = watch()
        #expect(watch.update(echoes: [Echo(id: "txn", state: .sending, body: "hi")], isSendQueueEnabled: true) == nil)
        #expect(watch.update(echoes: [], isSendQueueEnabled: true) == .sent)
    }

    /// A second Reply to the same room at the same time, or an older queued
    /// message that the SDK adds late: a new echo with another text is not
    /// this send.
    @Test func aNewEchoWithAnotherTextIsNotTheSend() {
        var watch = watch()
        let other = Echo(id: "other", state: .sendingFailed(message: "No network", isRecoverable: true), body: "later")
        #expect(watch.update(echoes: [other], isSendQueueEnabled: false) == nil)
        let echoes = [other, Echo(id: "txn", state: .sending, body: "hi")]
        #expect(watch.update(echoes: echoes, isSendQueueEnabled: true) == nil)
        #expect(watch.update(echoes: [other, Echo(id: "txn", state: .sent, body: "hi")], isSendQueueEnabled: true) == .sent)
    }

    /// Two new echoes with the text: the last one is this send's.
    @Test func twoNewEchoesWithTheTextTakeTheLast() {
        var watch = watch()
        let first = Echo(id: "first", state: .sent, body: "hi")
        let echoes = [first, Echo(id: "txn", state: .sending, body: "hi")]
        #expect(watch.update(echoes: echoes, isSendQueueEnabled: true) == nil)
        let failed = Echo(id: "txn", state: .sendingFailed(message: "No network", isRecoverable: true), body: "hi")
        #expect(watch.update(echoes: [first, failed], isSendQueueEnabled: false) == .failed(message: "No network"))
    }

    /// The SDK took the quote out of the start of the body.
    @Test func aBodyWithoutTheQuoteAtItsStartMatches() {
        var watch = LocalEchoSendWatch(text: "> quote\nhi")
        #expect(watch.update(echoes: [earlierFailure], isSendQueueEnabled: true) == nil)
        let changed = Echo(id: "txn", state: .sending, body: "hi")
        #expect(watch.update(echoes: [earlierFailure, changed], isSendQueueEnabled: true) == nil)
        #expect(watch.update(echoes: [earlierFailure, Echo(id: "txn", state: .sent, body: "hi")], isSendQueueEnabled: true) == .sent)
    }

    /// A body that is the end of the last line only is not the send.
    @Test func theEndOfALineIsNoMatch() {
        var watch = LocalEchoSendWatch(text: "haha lol")
        #expect(watch.update(echoes: [], isSendQueueEnabled: true) == nil)
        let echoes = [Echo(id: "a", state: .sent, body: "lol"), Echo(id: "b", state: .sent, body: "ol")]
        #expect(watch.update(echoes: echoes, isSendQueueEnabled: true) == nil)
    }

    /// No body is the text or its last lines: no echo is taken.
    @Test func twoNewEchoesWithAnotherTextAreNotTheSend() {
        var watch = LocalEchoSendWatch(text: "> quote\nhi")
        #expect(watch.update(echoes: [], isSendQueueEnabled: true) == nil)
        let echoes = [Echo(id: "a", state: .sent, body: "x"), Echo(id: "b", state: .sent, body: "y")]
        #expect(watch.update(echoes: echoes, isSendQueueEnabled: true) == nil)
    }

    /// No echo yet: the send queue did not report the message.
    @Test func noNewEchoKeepsTheWait() {
        var watch = watch(after: [earlierFailure])
        #expect(watch.update(echoes: [earlierFailure], isSendQueueEnabled: false) == nil)
        #expect(watch.update(echoes: [], isSendQueueEnabled: true) == nil)
    }
}
