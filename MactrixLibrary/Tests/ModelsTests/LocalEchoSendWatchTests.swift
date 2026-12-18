import Models
import Testing

/// MATRIX-255: the wait of an iOS notification reply for its send.
struct LocalEchoSendWatchTests {
    private typealias Echo = LocalEchoSendWatch.Echo

    private let earlierFailure = Echo(id: "old", state: .sendingFailed(message: "Too large", isRecoverable: false))

    /// The first update holds the items from before the send.
    private func watch(after earlier: [Echo] = []) -> LocalEchoSendWatch {
        var watch = LocalEchoSendWatch()
        #expect(watch.update(echoes: earlier, isSendQueueEnabled: true) == nil)
        return watch
    }

    @Test func theNewEchoThatIsSentEndsTheWait() {
        var watch = watch()
        #expect(watch.update(echoes: [Echo(id: "txn", state: .sending)], isSendQueueEnabled: true) == nil)
        #expect(watch.update(echoes: [Echo(id: "txn", state: .sent)], isSendQueueEnabled: true) == .sent)
    }

    @Test func aFailedSendEndsTheWaitWithItsMessage() {
        var watch = watch()
        let failed = Echo(id: "txn", state: .sendingFailed(message: "No network", isRecoverable: true))
        #expect(watch.update(echoes: [failed], isSendQueueEnabled: false) == .failed(message: "No network"))
    }

    /// A failed message from before the send is not this send.
    @Test func anEarlierFailedEchoIsNotTheSend() {
        var watch = watch(after: [earlierFailure])
        #expect(watch.update(echoes: [earlierFailure], isSendQueueEnabled: true) == nil)
        let echoes = [earlierFailure, Echo(id: "txn", state: .sending)]
        #expect(watch.update(echoes: echoes, isSendQueueEnabled: true) == nil)
        #expect(watch.update(echoes: [earlierFailure, Echo(id: "txn", state: .sent)], isSendQueueEnabled: true) == .sent)
    }

    /// The SDK stopped the queue for an earlier message: the echo stays
    /// pending with no failure of its own.
    @Test func aPendingEchoInAStoppedQueueFails() {
        var watch = watch()
        let pending = [Echo(id: "txn", state: .sending)]
        #expect(watch.update(echoes: pending, isSendQueueEnabled: false) == .failed(message: LocalEchoSendWatch.stoppedQueueMessage))
    }

    /// A sync's remote echo replaced the local echo.
    @Test func anEchoThatGoesAwayWasSent() {
        var watch = watch()
        #expect(watch.update(echoes: [Echo(id: "txn", state: .sending)], isSendQueueEnabled: true) == nil)
        #expect(watch.update(echoes: [], isSendQueueEnabled: true) == .sent)
    }

    /// No echo yet: the send queue did not report the message.
    @Test func noNewEchoKeepsTheWait() {
        var watch = watch(after: [earlierFailure])
        #expect(watch.update(echoes: [earlierFailure], isSendQueueEnabled: false) == nil)
        #expect(watch.update(echoes: [], isSendQueueEnabled: true) == nil)
    }
}
