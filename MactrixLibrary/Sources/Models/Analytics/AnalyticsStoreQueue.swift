import Foundation
import OSLog

/// The one serial queue that uses the store (MATRIX-330). It opens the file
/// at its first use. After `deleteStore()` it is off: no event work opens or
/// makes the file again until `turnOn()`. The recorder enqueues its work in
/// the order of its lock, so work of the switch-off time never runs.
///
/// MATRIX-331: the feedback outbox is no usage data, and the switch does not
/// stop feedback. Its work (`outbox`) runs while the queue is off too, and
/// the switch-off keeps the outbox's rows.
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

    /// Runs outbox work on the queue and awaits its result, also while the
    /// queue is off (MATRIX-331). While it is off, an empty outbox after the
    /// work deletes the file again.
    ///
    /// - Parameter writes: The work adds a report. Other work finds no
    ///   report when the file does not exist, and does not make it.
    func outbox<T: Sendable>(
        _ step: String,
        writes: Bool = false,
        _ work: @escaping @Sendable (AnalyticsStore) throws -> T
    ) async -> T? {
        await withCheckedContinuation { continuation in
            queue.async {
                guard writes || self.store != nil || FileManager.default.fileExists(atPath: self.fileURL.path(percentEncoded: false))
                else {
                    continuation.resume(returning: nil)
                    return
                }
                let result = self.run(step, evenIfOff: true, work)
                if self.isOff, self.run("count feedback", evenIfOff: true, { try $0.feedbackCount() }) == 0 {
                    self.store = nil
                    AnalyticsStore.delete(at: self.fileURL)
                }
                continuation.resume(returning: result)
            }
        }
    }

    /// Deletes the usage data, after the work that waits. Then the queue is
    /// off. With an empty outbox the store closes and its file goes. With
    /// feedback in the outbox (MATRIX-331) the events go, also the events
    /// in each report, and the file is compacted. When the outbox cannot be
    /// read, the file stays: it can hold feedback.
    func deleteStore() {
        queue.async {
            self.isOff = true
            guard FileManager.default.fileExists(atPath: self.fileURL.path(percentEncoded: false)) else {
                self.store = nil
                AnalyticsStore.delete(at: self.fileURL)
                return
            }
            switch self.run("count feedback", evenIfOff: true, { try $0.feedbackCount() }) {
            case 0:
                self.store = nil
                AnalyticsStore.delete(at: self.fileURL)
            case nil:
                Logger.analytics.fault("the switch-off could not read the feedback outbox: the store file stays")
            default:
                // The runs log a failure. The reports stay either way.
                _ = self.run("strip feedback events", evenIfOff: true) { try $0.removeRecentEventsFromFeedback() }
                _ = self.run("delete events", evenIfOff: true) { try $0.deleteEvents() }
            }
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

    private func run<T>(_ step: String, evenIfOff: Bool = false, _ work: (AnalyticsStore) throws -> T) -> T? {
        guard evenIfOff || !isOff else { return nil }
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
