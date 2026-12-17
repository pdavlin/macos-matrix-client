import MatrixRustSDK
import OSLog

/// One open view of the SDK room list, the only owner of its
/// `RoomListEntriesWithDynamicAdaptersResult` (MATRIX-311). To close the view,
/// release this object.
///
/// The SDK's stream task borrows the room list through unsafe code, and only
/// the result keeps the list alive. `TaskHandle.cancel()` does not wait for a
/// poll that runs on the SDK thread, and that poll can still read the list. A
/// release of the result at that moment crashed the app. So the close keeps
/// the result until the task is finished: tokio drops the stream before
/// `isFinished()` is true. Nobody waits for this.
final class RoomListSubscription {
    private let result: RoomListEntriesWithDynamicAdaptersResult
    private let checkInterval: Duration
    private let checkLimit: Int

    /// - Parameters:
    ///   - checkInterval: the time between two checks of the cancelled task.
    ///   - checkLimit: the checks before the result stays in memory for good.
    ///     A count and not a deadline: while iOS suspends the app no check
    ///     runs, and the SDK thread does not run either.
    init(
        _ result: RoomListEntriesWithDynamicAdaptersResult,
        checkInterval: Duration = .milliseconds(20),
        checkLimit: Int = 1500
    ) {
        self.result = result
        self.checkInterval = checkInterval
        self.checkLimit = checkLimit
    }

    convenience init(to roomList: RoomList, pageSize: UInt32, listener: RoomListEntriesListener) {
        self.init(roomList.entriesWithDynamicAdapters(pageSize: pageSize, listener: listener))
    }

    /// The filter and the pages of the view. It does not borrow the list.
    var controller: RoomListDynamicEntriesController {
        result.controller()
    }

    deinit {
        let stream = result.entriesStream()
        stream.cancel()
        guard !stream.isFinished() else { return }
        Task.detached { [result, checkInterval, checkLimit] in
            var checks = 0
            while !stream.isFinished() {
                guard checks < checkLimit else {
                    Logger.matrixClient.fault("a closed room list did not finish, so its memory stays in use")
                    // The result also holds the SDK client with its open
                    // stores until the app quits. That is better than a crash.
                    _ = Unmanaged.passRetained(result)
                    return
                }
                checks += 1
                try? await Task.sleep(for: checkInterval)
            }
            // Not before this line: the compiler can release a value after
            // its last use.
            withExtendedLifetime(result) {}
        }
    }
}
