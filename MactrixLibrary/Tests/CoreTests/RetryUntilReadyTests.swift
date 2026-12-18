@testable import Core
import Testing

/// MATRIX-309: the session verification controller loads only when the SDK
/// has the own identity, so its load is tried again.
@MainActor
struct RetryUntilReadyTests {
    private struct NotYet: Error {}

    private final class Log {
        var loads = 0
        var pauses: [Duration] = []
    }

    private func value(failures: Int, pauses: [Duration], log: Log, isOver: @MainActor () -> Bool = { false }) async -> String? {
        await RetryUntilReady.value(
            of: "test",
            pauses: pauses,
            isOver: isOver,
            sleep: { log.pauses.append($0) },
            load: {
                log.loads += 1
                if log.loads <= failures { throw NotYet() }
                return "ready"
            }
        )
    }

    @Test func aFailureIsTriedAgainAfterItsPause() async {
        let log = Log()
        let result = await value(failures: 4, pauses: [.seconds(1), .seconds(2)], log: log)
        #expect(result == "ready")
        #expect(log.loads == 5)
        // After the end of the list, the last pause again.
        #expect(log.pauses == [.seconds(1), .seconds(2), .seconds(2), .seconds(2)])
    }

    @Test func aLoadThatWorksAtOnceDoesNotWait() async {
        let log = Log()
        #expect(await value(failures: 0, pauses: [.seconds(1)], log: log) == "ready")
        #expect(log.pauses.isEmpty)
    }

    @Test func anEndedSessionLoadsNothing() async {
        let log = Log()
        #expect(await value(failures: 0, pauses: [.seconds(1)], log: log, isOver: { true }) == nil)
        #expect(log.loads == 0)
    }

    /// The session ended during the load: its value is not used.
    @Test func aSessionThatEndsDuringTheLoadGetsNoValue() async {
        let log = Log()
        #expect(await value(failures: 0, pauses: [.seconds(1)], log: log, isOver: { log.loads > 0 }) == nil)
        #expect(log.loads == 1)
    }

    @Test func aSessionThatEndsDuringAPauseStopsTheTries() async {
        let log = Log()
        #expect(await value(failures: 10, pauses: [.seconds(1)], log: log, isOver: { log.pauses.count >= 2 }) == nil)
        #expect(log.loads == 2)
    }

    @Test func aCancelledPauseStopsTheTries() async {
        let log = Log()
        let result: String? = await RetryUntilReady.value(
            of: "test",
            pauses: [.seconds(1)],
            isOver: { false },
            sleep: { _ in throw CancellationError() },
            load: {
                log.loads += 1
                throw NotYet()
            }
        )
        #expect(result == nil)
        #expect(log.loads == 1)
    }

    /// A new sync start cancelled the task during the load: the value of
    /// the old start is not used.
    @Test func aTaskCancelledDuringTheLoadGetsNoValue() async {
        let log = Log()
        // A task of its own: the cancel does not reach the test.
        let start = Task {
            await RetryUntilReady.value(
                of: "test",
                pauses: [.seconds(1)],
                isOver: { false },
                sleep: { log.pauses.append($0) },
                load: {
                    log.loads += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                    return "ready"
                }
            )
        }
        #expect(await start.value == nil)
        #expect(log.loads == 1)
    }
}
