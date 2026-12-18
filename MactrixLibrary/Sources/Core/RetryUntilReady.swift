import Foundation
import OSLog

/// MATRIX-309: a setup step that the SDK can do only later, called again
/// until it works.
///
/// The session verification controller needs the account's own identity in
/// the crypto store. After a new sign-in that identity comes with the SDK's
/// encryption setup, and on a launch with no network that never synced it
/// comes with the first sync. Before that the SDK throws "Failed retrieving
/// user identity". A local read, so another try costs nothing.
enum RetryUntilReady {
    /// Calls `load` until it returns a value. After the failure of try n it
    /// waits `pauses[n]`, or the last pause after the end of the list.
    ///
    /// - Returns: the value, or nil when `isOver` becomes true, `sleep`
    ///   throws (the task was cancelled), or `pauses` is empty after a failure.
    @MainActor
    static func value<Value>(
        of name: String,
        pauses: [Duration],
        isOver: @MainActor () -> Bool,
        sleep: @MainActor (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        load: @MainActor () async throws -> Value
    ) async -> Value? {
        var failures = 0
        while !Task.isCancelled, !isOver() {
            do {
                let value = try await load()
                // A cancelled task (a new sync start) or an ended session
                // does not use the value.
                return isOver() || Task.isCancelled ? nil : value
            } catch {
                let reason = String(describing: error)
                let attempt = failures + 1
                Logger.matrixClient.error("\(name, privacy: .public): try \(attempt, privacy: .public) failed: \(reason, privacy: .public)")
            }
            guard let pause = pauses.isEmpty ? nil : pauses[min(failures, pauses.count - 1)] else { return nil }
            failures += 1
            do {
                try await sleep(pause)
            } catch {
                return nil
            }
        }
        return nil
    }
}
