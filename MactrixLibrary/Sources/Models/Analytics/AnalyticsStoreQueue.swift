import Foundation
import OSLog

/// The one serial queue that uses the store (MATRIX-330). It opens the file
/// at its first use. After `deleteStore()` it is off: no work opens or
/// makes the file again until `turnOn()`. The recorder enqueues its work in
/// the order of its lock, so work of the switch-off time never runs.
final class AnalyticsStoreQueue: @unchecked Sendable {
    let fileURL: URL
    private let queue = DispatchQueue(label: "io.davlin.matrixclient.analytics", qos: .utility)
    /// Used on `queue` only.
    private var store: AnalyticsStore?
    /// Used on `queue` only: one log line for a file that does not open.
    private var hasLoggedOpenFailure = false
    /// Used on `queue` only: the switch is off and the file is deleted.
    private var isOff = false

    init(fileURL: URL) {
        self.fileURL = fileURL
    }

    /// Runs `work` on the queue, later.
    func async(_ step: String, _ work: @escaping @Sendable (AnalyticsStore) throws -> Void) {
        queue.async { self.run(step, work) }
    }

    /// Runs `work` on the queue and waits for it.
    @discardableResult
    func sync<T>(_ step: String, _ work: (AnalyticsStore) throws -> T) -> T? {
        queue.sync { run(step, work) }
    }

    /// Runs `work` on the queue and awaits its result.
    func perform<T: Sendable>(_ step: String, _ work: @escaping @Sendable (AnalyticsStore) throws -> T) async -> T? {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.run(step, work)) }
        }
    }

    /// Closes the store and removes its file, after the work that waits.
    /// Then the queue is off.
    func deleteStore() {
        queue.async {
            self.isOff = true
            self.store = nil
            AnalyticsStore.delete(at: self.fileURL)
        }
    }

    /// The switch is on again: the next work makes a new file.
    func turnOn() {
        queue.async { self.isOff = false }
    }

    /// Waits for the work that waits on the queue.
    func drain() {
        queue.sync {}
    }

    private func run<T>(_ step: String, _ work: (AnalyticsStore) throws -> T) -> T? {
        guard !isOff else { return nil }
        do {
            if store == nil {
                store = try AnalyticsStore(fileURL: fileURL)
            }
            guard let store else { return nil }
            return try work(store)
        } catch let failure as AnalyticsStore.Failure {
            if failure.step == "open" || failure.step == "schema" {
                guard !hasLoggedOpenFailure else { return nil }
                hasLoggedOpenFailure = true
                store = nil
            }
            Logger.analytics.fault("store \(step, privacy: .public) failed at \(failure.step, privacy: .public): \(failure.code)")
            return nil
        } catch {
            Logger.analytics.fault("store \(step, privacy: .public) failed: \(AnalyticsErrorCode(error: error).rawValue, privacy: .public)")
            return nil
        }
    }
}

extension AnalyticsStoreQueue: AnalyticsEventSource {
    func pendingBatch(limit: Int, userID: String) async -> [AnalyticsRecord] {
        await perform("read pending") { try $0.pending(limit: limit, userID: userID) } ?? []
    }

    func markUploaded(_ ids: [UUID]) async {
        let now = Date()
        await perform("mark uploaded") { store in
            try store.markUploaded(ids, at: now)
            try store.prune(now: now)
        }
    }

    func drop(_ ids: [UUID]) async {
        await perform("drop") { try $0.drop(ids) }
    }
}
