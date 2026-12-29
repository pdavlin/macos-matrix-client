import Foundation
import OSLog
import Synchronization

/// Captures usage events, keeps them in the local store, and uploads them
/// (MATRIX-330).
///
/// Inert until `start(_:)`: a call site in a test, a fixture or an XCTest
/// host records nothing, because only the app starts the shared recorder,
/// and never under XCTest (`AnalyticsSetup` in Core).
///
/// Writes are batched: events wait in memory and go to the store 30 s after
/// the first one, at 50, and when the app goes to the background or quits.
/// No timer runs while no event waits, so an idle app does no work.
///
/// The switch `UsageDataPreferences` is read at the start and at each
/// change of the defaults. Off drops the waiting events, stops the uploads
/// and deletes the store; a feedback report that waits in the outbox stays
/// (MATRIX-331, `AnalyticsStoreQueue.deleteStore`).
public final class AnalyticsRecorder: Sendable {
    public static let shared = AnalyticsRecorder()

    public struct Timing: Sendable {
        public var flushDelay: Duration
        public var flushCount: Int
        public var uploadInterval: Duration

        public init(flushDelay: Duration = .seconds(30), flushCount: Int = 50, uploadInterval: Duration = .seconds(15 * 60)) {
            self.flushDelay = flushDelay
            self.flushCount = flushCount
            self.uploadInterval = uploadInterval
        }
    }

    /// `@unchecked`: `UserDefaults` is thread-safe, but not marked
    /// `Sendable`.
    public struct Configuration: @unchecked Sendable {
        public let fileURL: URL
        public let context: AnalyticsAppContext
        public let defaults: UserDefaults
        /// Nil: capture only, no uploads.
        public let transport: (any AnalyticsHTTPTransport)?
        public let timing: Timing

        public init(
            fileURL: URL,
            context: AnalyticsAppContext,
            defaults: UserDefaults = .standard,
            transport: (any AnalyticsHTTPTransport)?,
            timing: Timing = Timing()
        ) {
            self.fileURL = fileURL
            self.context = context
            self.defaults = defaults
            self.transport = transport
            self.timing = timing
        }
    }

    private struct Started {
        let configuration: Configuration
        let store: AnalyticsStoreQueue
        let uploader: AnalyticsUploader?
        /// MATRIX-331: the feedback reports, through the uploader.
        let feedback: FeedbackSender?
    }

    private struct State {
        var started: Started?
        var isEnabled = false
        var buffer: [AnalyticsRecord] = []
        var flushTask: Task<Void, Never>?
        var uploadLoop: Task<Void, Never>?
        var clock = AnalyticsSessionClock(renewsAfterBackground: AnalyticsPlatform.current == .ios)
        /// The signed-in session: its user owns the events that go to the
        /// store now.
        var connection: AnalyticsConnection?
        /// Counts the connection changes, so that the uploader keeps the
        /// newest when two arrive in the wrong order.
        var generation: UInt64 = 0
        /// The last upload that got a 200.
        var lastUpload: Date?
    }

    private let state = Mutex(State())
    private let now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date = { Date() }) {
        self.now = now
    }

    // MARK: - Start

    /// Starts capture, and uploads when the configuration has a transport.
    /// A second call does nothing.
    public func start(_ configuration: Configuration) {
        let store = AnalyticsStoreQueue(fileURL: configuration.fileURL)
        let uploader = configuration.transport.map {
            AnalyticsUploader(source: store, transport: $0, context: configuration.context, now: now)
        }
        let feedback = uploader.map { feedbackSender(store: store, uploader: $0) }
        let didStart = state.withLock { state in
            guard state.started == nil else { return false }
            state.started = Started(configuration: configuration, store: store, uploader: uploader, feedback: feedback)
            state.isEnabled = UsageDataPreferences.isOn(in: configuration.defaults)
            if state.isEnabled {
                store.async("start") { try $0.prune(now: Date()) }
            } else {
                store.deleteStore()
            }
            return true
        }
        guard didStart else { return }
        // The center keeps the observer for the life of the process.
        _ = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: configuration.defaults,
            queue: nil
        ) { [weak self] _ in
            self?.applySwitch()
        }
    }

    /// Whether the recorder runs and the switch is on.
    public var isEnabled: Bool {
        state.withLock { $0.started != nil && $0.isEnabled }
    }

    /// The session ID of the events now.
    public var sessionID: UUID {
        state.withLock { $0.clock.sessionID }
    }

    // MARK: - Capture

    /// Records one event. Does nothing before `start(_:)` or while the
    /// switch is off.
    public func record(_ event: AnalyticsEvent, at date: Date = Date()) {
        // The server refuses a whole batch for one bad event, so a bad
        // event never goes in the store.
        let record = AnalyticsRecord(event, at: date, sessionID: sessionID)
        if let problem = AnalyticsValidation.problem(in: record) {
            Logger.analytics.fault("dropped a \(record.name, privacy: .public) event: \(problem.rawValue, privacy: .public)")
            return
        }
        state.withLock { state in
            guard let started = state.started, state.isEnabled else { return }
            state.buffer.append(record)
            if state.buffer.count >= started.configuration.timing.flushCount {
                enqueueWaiting(&state)
                return
            }
            if state.flushTask == nil {
                let delay = started.configuration.timing.flushDelay
                state.flushTask = Task { [weak self] in
                    do {
                        try await Task.sleep(for: delay)
                    } catch {
                        return
                    }
                    self?.flush()
                }
            }
        }
    }

    /// Writes the waiting events, later, on the store's queue.
    public func flush() {
        state.withLock { enqueueWaiting(&$0) }
    }

    /// Writes the waiting events and waits for the write: for the quit, and
    /// before a background task ends.
    public func flushAndWait() {
        state.withLock { state in
            enqueueWaiting(&state)
            return state.started?.store
        }?.drain()
    }

    /// The newest stored events of the signed-in user, oldest first, after
    /// a flush. For the feedback form (MATRIX-331).
    public func recentEvents(limit: Int = 200) async -> [AnalyticsRecord] {
        await recentEvents(limit: limit, userID: state.withLock { $0.connection?.userID })
    }

    /// The newest stored events of `userID` and of no user, oldest first,
    /// after a flush. Nothing while the switch is off (MATRIX-331).
    func recentEvents(limit: Int, userID: String?) async -> [AnalyticsRecord] {
        let store = state.withLock { state -> AnalyticsStoreQueue? in
            enqueueWaiting(&state)
            guard state.isEnabled else { return nil }
            return state.started?.store
        }
        guard let store else { return [] }
        return await store.perform("read recent") { try $0.recent(limit: limit, userID: userID) } ?? []
    }

    // MARK: - Upload

    /// Sets the signed-in session for uploads. The events of no user go to
    /// its user, and it uploads at once: this is the upload at launch.
    @discardableResult
    public func connect(_ connection: AnalyticsConnection) -> Task<Void, Never> {
        let change = state.withLock { state -> (Started, UInt64)? in
            guard let started = state.started else { return nil }
            // The waiting events belong to the user before the change.
            enqueueWaiting(&state)
            state.connection = connection
            state.generation += 1
            let userID = connection.userID
            started.store.async("claim") { try $0.claimUnowned(for: userID) }
            return (started, state.generation)
        }
        guard let (started, generation) = change, let uploader = started.uploader else { return Task {} }
        let feedback = started.feedback
        return Task { [weak self] in
            await uploader.connect(connection, generation: generation)
            await self?.upload()
            // MATRIX-331: the feedback that waits for this user.
            await feedback?.connectionChanged()
        }
    }

    /// The sign-out of the session of `connectionID`: no upload uses it
    /// again. A disconnect for another connection does nothing.
    @discardableResult
    public func disconnect(_ connectionID: UUID) -> Task<Void, Never> {
        let change = state.withLock { state -> (AnalyticsUploader, UInt64)? in
            guard state.connection?.id == connectionID else { return nil }
            enqueueWaiting(&state)
            state.connection = nil
            state.generation += 1
            return state.started?.uploader.map { ($0, state.generation) }
        }
        guard let (uploader, generation) = change else { return Task {} }
        return Task { await uploader.connect(nil, generation: generation) }
    }

    /// Writes the waiting events and uploads the stored ones.
    @discardableResult
    public func upload() async -> AnalyticsUploader.Outcome {
        let target = state.withLock { state -> (AnalyticsStoreQueue, AnalyticsUploader)? in
            guard state.isEnabled, let started = state.started, let uploader = started.uploader else { return nil }
            enqueueWaiting(&state)
            return (started.store, uploader)
        }
        guard let (store, uploader) = target else { return .notConnected }
        // Waits for the write of the waiting events.
        await store.perform("flush") { _ in }
        let outcome = await uploader.upload()
        if case .uploaded = outcome {
            let date = now()
            state.withLock { $0.lastUpload = date }
        }
        return outcome
    }

    /// An upload, if the last one with a 200 was longer ago than the upload
    /// interval (or none was). The Mac calls it each time the app stops
    /// being the active app, which can be many times an hour.
    @discardableResult
    public func uploadIfDue() async -> AnalyticsUploader.Outcome? {
        let isDue = state.withLock { state -> Bool in
            guard let interval = state.started?.configuration.timing.uploadInterval else { return false }
            guard let last = state.lastUpload else { return true }
            return now().timeIntervalSince(last) >= TimeInterval(interval.components.seconds)
        }
        guard isDue else { return nil }
        return await upload()
    }

    /// Cancels the upload that runs: iOS ended the background time.
    public func cancelUpload() {
        guard let uploader = state.withLock({ $0.started?.uploader }) else { return }
        Task { await uploader.cancelRunning() }
    }

    // MARK: - Private

    private func startUploadLoop() {
        state.withLock { state in
            guard state.isEnabled, state.uploadLoop == nil, let interval = state.started?.configuration.timing.uploadInterval else {
                return
            }
            state.uploadLoop = Task { [weak self] in
                while !Task.isCancelled {
                    do {
                        try await Task.sleep(for: interval)
                    } catch {
                        return
                    }
                    await self?.upload()
                }
            }
        }
    }

    /// Enqueues the insert of the waiting events, under the lock: the
    /// queue then runs it before any later delete of the switch.
    private func enqueueWaiting(_ state: inout State) {
        state.flushTask?.cancel()
        state.flushTask = nil
        guard let store = state.started?.store, !state.buffer.isEmpty else { return }
        let records = state.buffer
        let userID = state.connection?.userID
        state.buffer = []
        store.async("insert") { try $0.insert(records, userID: userID) }
    }

    /// Applies a change of the switch.
    private func applySwitch() {
        let turnedOn = state.withLock { state -> Bool in
            guard let started = state.started else { return false }
            let isOn = UsageDataPreferences.isOn(in: started.configuration.defaults)
            guard isOn != state.isEnabled else { return false }
            state.isEnabled = isOn
            if isOn {
                started.store.turnOn()
                return true
            }
            state.flushTask?.cancel()
            state.flushTask = nil
            state.buffer = []
            state.uploadLoop?.cancel()
            state.uploadLoop = nil
            // Under the lock: after every insert that was enqueued.
            started.store.deleteStore()
            Logger.analytics.info("usage data switched off: the local store is deleted")
            return false
        }
        if turnedOn, state.withLock({ $0.clock.activeSince != nil }) {
            startUploadLoop()
        }
    }
}

public extension AnalyticsRecorder {
    // MARK: - Lifecycle

    /// The app became active: `app.foreground`, and uploads every 15
    /// minutes while it stays active.
    func appDidBecomeActive(at date: Date = Date()) {
        let activation = state.withLock { $0.clock.becameActive(at: date) }
        switch activation {
        case .repeated:
            return
        case .first:
            record(.appForeground(backgroundMs: nil), at: date)
        case let .returned(gap):
            record(.appForeground(backgroundMs: Int(gap * 1000)), at: date)
        }
        startUploadLoop()
        // MATRIX-331: also while the switch is off.
        Task { await flushFeedback() }
    }

    /// The app went to the background (on the Mac: it stopped being the
    /// active app): `app.background`, and a write. The loop's next wait
    /// stops; an upload that runs goes on. The caller uploads after it: iOS
    /// with `upload()` in a background task, the Mac with `uploadIfDue()`.
    func appDidEnterBackground(at date: Date = Date()) {
        let active = state.withLock { state -> TimeInterval? in
            state.uploadLoop?.cancel()
            state.uploadLoop = nil
            return state.clock.enteredBackground(at: date)
        }
        if let active {
            record(.appBackground(activeMs: Int(active * 1000)), at: date)
        }
        flush()
    }

    /// The app quits: writes the waiting events before the process ends.
    func appWillTerminate() {
        flushAndWait()
    }
}

public extension AnalyticsRecorder {
    // MARK: - Feedback (MATRIX-331)

    private var feedback: FeedbackSender? {
        state.withLock { $0.started?.feedback }
    }

    /// The sender of a started recorder: the switch decides on the events of
    /// a waiting report, and a send records `feedback.sent`.
    private func feedbackSender(store: AnalyticsStoreQueue, uploader: AnalyticsUploader) -> FeedbackSender {
        FeedbackSender(
            store: store,
            uploader: uploader,
            now: now,
            sharesUsageData: { [weak self] in self?.isEnabled ?? false },
            didSend: { [weak self] hasScreenshot, length in
                self?.record(.feedbackSent(hasScreenshot: hasScreenshot, length: length))
            }
        )
    }

    /// Sends a feedback report of `account`: the outbox keeps it until the
    /// server takes it. The switch does not stop feedback, which the user
    /// asks for; while it is off, `recent_events` is empty. A second send
    /// with the same `id` replaces the report.
    func sendFeedback(_ draft: FeedbackDraft, account: FeedbackAccount, id: UUID = UUID()) async -> FeedbackOutcome {
        let started = state.withLock { $0.started }
        guard let feedback = started?.feedback, let context = started?.configuration.context else { return .unavailable }
        let events = await recentEvents(limit: FeedbackPayload.maxRecentEvents, userID: account.userID)
        let envelope = FeedbackEnvelope(id: id, date: now(), account: account, app: context)
        guard let body = FeedbackPayload.body(envelope, draft: draft, recentEvents: events) else {
            return .refused(status: 400)
        }
        return await feedback.send(id: envelope.id, body: body, userID: account.userID)
    }

    /// The reports of `userID` that the server refused when no form showed
    /// the refusal, and the reports that waited too long.
    func refusedFeedback(userID: String) async -> [FeedbackRefusal] {
        await feedback?.refused(userID: userID) ?? []
    }

    /// Removes a refused report that the form showed.
    func discardFeedback(_ id: UUID) async {
        await feedback?.discard(id)
    }

    /// Posts the waiting reports. The app calls it when it becomes active.
    func flushFeedback() async {
        await feedback?.flush()
    }
}

extension AnalyticsRecorder {
    // MARK: - Tests

    /// Waits for the store's queue. For tests.
    func waitForStore() {
        state.withLock { $0.started?.store }?.drain()
    }

    /// Runs `work` on the store's queue and waits. For tests.
    func withStore<T>(_ work: (AnalyticsStore) throws -> T) -> T? {
        state.withLock { $0.started?.store }?.sync("test", work)
    }
}
