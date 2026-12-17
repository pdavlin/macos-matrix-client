@testable import Core
import Foundation
import MatrixRustSDK
import Synchronization
import Testing

/// A stream task that ends when the test says so.
private final class FakeStream: TaskHandle, @unchecked Sendable {
    private struct State {
        var isCancelled = false
        var isEnded = false
        var checks = 0
    }

    private let state = Mutex(State())

    var isCancelled: Bool {
        state.withLock { $0.isCancelled }
    }

    var checks: Int {
        state.withLock { $0.checks }
    }

    func end() {
        state.withLock { $0.isEnded = true }
    }

    override func cancel() {
        state.withLock { $0.isCancelled = true }
    }

    override func isFinished() -> Bool {
        state.withLock {
            $0.checks += 1
            return $0.isEnded
        }
    }
}

private final class FakeEntries: RoomListEntriesWithDynamicAdaptersResult, @unchecked Sendable {
    nonisolated(unsafe) var stream: FakeStream!

    override func entriesStream() -> TaskHandle {
        stream
    }
}

/// MATRIX-311: the SDK's stream task reads memory that only the result object
/// keeps alive, also for a moment after the cancel.
@Suite(.timeLimit(.minutes(1)))
struct RoomListSubscriptionTests {
    private let stream = FakeStream(noHandle: .init())

    /// Opens and closes a room list. Returns its result object.
    private func close(checkLimit: Int) -> () -> FakeEntries? {
        let entries = FakeEntries(noHandle: .init())
        entries.stream = stream
        _ = RoomListSubscription(entries, checkInterval: .milliseconds(1), checkLimit: checkLimit)
        return { [weak entries] in entries }
    }

    /// Records `name` when the condition does not occur in 25 seconds, so two
    /// waits end before the time limit of the suite.
    private func wait(
        for name: Comment,
        sourceLocation: SourceLocation = #_sourceLocation,
        until condition: () -> Bool
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(25)
        while !condition() {
            try #require(ContinuousClock.now < deadline, name, sourceLocation: sourceLocation)
            try await Task.sleep(for: .milliseconds(1))
        }
    }

    @Test func theResultStaysUntilTheTaskIsFinished() async throws {
        let result = close(checkLimit: .max)
        #expect(stream.isCancelled)

        try await wait(for: "the closed list checks its task again and again") { stream.checks > 20 }
        #expect(result() != nil)

        stream.end()
        try await wait(for: "the result goes after the end of the task") { result() == nil }
    }

    @Test func theResultGoesAtOnceWhenTheTaskIsFinished() {
        stream.end()
        let result = close(checkLimit: .max)
        #expect(stream.isCancelled)
        #expect(result() == nil)
    }

    @Test func theResultStaysWhenTheTaskDoesNotFinish() async throws {
        let result = close(checkLimit: 5)
        // The first check, and six in the task.
        try await wait(for: "the checks come to the limit") { stream.checks == 7 }
        try await Task.sleep(for: .milliseconds(100))
        #expect(stream.checks == 7)
        #expect(result() != nil)
    }
}
