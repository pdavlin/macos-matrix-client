import Foundation
@testable import Models
import Testing

/// MATRIX-330: the local event store, the batched writes of the recorder,
/// the retention, and the delete when the switch goes off.
struct AnalyticsStoreTests {
    static let user = "@patrick:davlin.io"

    private let session = UUID()

    func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory
            .appending(component: "AnalyticsStoreTests-\(UUID().uuidString)")
            .appending(component: "Analytics")
            .appending(component: "analytics.sqlite")
    }

    private func record(_ index: Int, at date: Date) -> AnalyticsRecord {
        AnalyticsRecord(.searchOpenResult(index: index), at: date, sessionID: session)
    }

    @Test func insertAndReadPendingInOrder() throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let store = try AnalyticsStore(fileURL: url)
        let now = Date()
        let records = (0 ..< 3).map { record($0, at: now.addingTimeInterval(Double($0))) }
        try store.insert(records.reversed(), userID: Self.user)
        // A repeated ID is kept once.
        try store.insert([records[0]], userID: Self.user)
        #expect(try store.pending(limit: 10, userID: Self.user) == records)
        #expect(try store.pending(limit: 2, userID: Self.user) == Array(records.prefix(2)))
        #expect(try store.counts().total == 3)
    }

    @Test func uploadedEventsAreNotPending() throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let store = try AnalyticsStore(fileURL: url)
        let records = (0 ..< 3).map { record($0, at: Date()) }
        try store.insert(records, userID: Self.user)
        try store.markUploaded([records[0].id], at: Date())
        #expect(try store.pending(limit: 10, userID: Self.user).map(\.id) == [records[1].id, records[2].id])
        #expect(try store.counts() == (total: 3, pending: 2))
        // The recent list keeps uploaded events, for a feedback report.
        #expect(try store.recent(limit: 10).count == 3)
    }

    /// A refused batch goes: it never blocks the events after it, and it
    /// does not come back at the next launch.
    @Test func refusedEventsAreDropped() throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let store = try AnalyticsStore(fileURL: url)
        let records = (0 ..< 2).map { record($0, at: Date()) }
        try store.insert(records, userID: Self.user)
        try store.drop([records[0].id])
        #expect(try store.pending(limit: 10, userID: Self.user).map(\.id) == [records[1].id])
        let reopened = try AnalyticsStore(fileURL: url)
        #expect(try reopened.counts() == (total: 1, pending: 1))
    }

    /// A row that does not decode is deleted, so that it never fills a
    /// batch.
    @Test func aRowThatDoesNotDecodeIsDeleted() throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let store = try AnalyticsStore(fileURL: url)
        let records = (0 ..< 3).map { record($0, at: Date().addingTimeInterval(TimeInterval($0))) }
        try store.insert(records, userID: Self.user)
        try store.corruptProps(of: records[0].id)
        #expect(try store.pending(limit: 10, userID: Self.user).map(\.id) == [records[1].id, records[2].id])
        #expect(try store.counts() == (total: 2, pending: 2))
    }

    /// Uploaded events stay 7 days, other events 30 days.
    @Test func retention() throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let store = try AnalyticsStore(fileURL: url)
        let now = Date()
        let day: TimeInterval = 24 * 60 * 60
        let uploadedOld = record(0, at: now.addingTimeInterval(-8 * day))
        let uploadedNew = record(1, at: now.addingTimeInterval(-6 * day))
        let pendingOld = record(2, at: now.addingTimeInterval(-31 * day))
        let pendingNew = record(3, at: now.addingTimeInterval(-29 * day))
        try store.insert([uploadedOld, uploadedNew, pendingOld, pendingNew], userID: Self.user)
        try store.markUploaded([uploadedOld.id, uploadedNew.id], at: now)
        try store.prune(now: now)
        #expect(try Set(store.recent(limit: 10).map(\.id)) == [uploadedNew.id, pendingNew.id])
    }

    @Test func recentIsTheNewestOldestFirst() throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let store = try AnalyticsStore(fileURL: url)
        let now = Date()
        let records = (0 ..< 5).map { record($0, at: now.addingTimeInterval(Double($0))) }
        try store.insert(records, userID: Self.user)
        #expect(try store.recent(limit: 2) == Array(records.suffix(2)))
    }

    @Test func storedPropsReadBack() throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let store = try AnalyticsStore(fileURL: url)
        let event = AnalyticsRecord(
            .syncState(state: .offline, previous: nil, msInPrevious: 250),
            at: Date(),
            sessionID: session
        )
        try store.insert([event], userID: Self.user)
        #expect(try store.pending(limit: 1, userID: Self.user) == [event])
    }

    // MARK: - The recorder's writes

    func recorder(
        file: URL,
        defaults: UserDefaults,
        transport: (any AnalyticsHTTPTransport)? = nil,
        timing: AnalyticsRecorder.Timing = .init()
    ) -> AnalyticsRecorder {
        let recorder = AnalyticsRecorder()
        recorder.start(AnalyticsRecorder.Configuration(
            fileURL: file,
            context: AnalyticsAppContext(platform: .mac, appVersion: "1.0", build: "1", osVersion: "27.0"),
            defaults: defaults,
            transport: transport,
            timing: timing
        ))
        return recorder
    }

    func fileExists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
    }

    func isolatedDefaults(_ name: String) throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: "AnalyticsStoreTests.\(name)"))
        defaults.removePersistentDomain(forName: "AnalyticsStoreTests.\(name)")
        return defaults
    }

    @Test func aRecorderThatDidNotStartRecordsNothing() {
        let recorder = AnalyticsRecorder()
        recorder.record(.searchOpenResult(index: 0))
        #expect(!recorder.isEnabled)
        #expect(recorder.withStore { try $0.counts().total } == nil)
    }

    /// Events wait in memory until 50, then go to the store in one write.
    @Test func theRecorderWritesAtFifty() throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let recorder = try recorder(file: url, defaults: isolatedDefaults("fifty"))
        for index in 0 ..< 49 {
            recorder.record(.searchOpenResult(index: index))
        }
        recorder.waitForStore()
        #expect(recorder.withStore { try $0.counts().total } == 0)
        recorder.record(.searchOpenResult(index: 49))
        recorder.waitForStore()
        #expect(recorder.withStore { try $0.counts().total } == 50)
    }

    /// An event that the server would refuse never goes in the store, so
    /// it cannot cause a 400 for its batch.
    @Test func anInvalidEventIsDroppedBeforeTheStore() throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let recorder = try recorder(file: url, defaults: isolatedDefaults("invalid"))
        let longID = AnalyticsID("!" + String(repeating: "x", count: 256))
        recorder.record(.roomClose(roomID: longID, visitID: UUID(), dwellMs: 1, sent: 0, backPages: 0))
        recorder.record(.searchOpenResult(index: 0), at: Date(timeIntervalSince1970: 0))
        recorder.record(.searchOpenResult(index: 1))
        recorder.flushAndWait()
        let stored = recorder.withStore { try $0.recent(limit: 10) }
        #expect(stored?.map(\.name) == ["search.open_result"])
        #expect(stored?.first?.props["index"] == .integer(1))
    }

    /// The timer writes the events that wait, after the flush delay.
    @Test func theRecorderWritesAfterTheDelay() async throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let recorder = try recorder(
            file: url,
            defaults: isolatedDefaults("delay"),
            timing: AnalyticsRecorder.Timing(flushDelay: .milliseconds(50))
        )
        recorder.record(.searchOpenResult(index: 0))
        recorder.waitForStore()
        #expect(recorder.withStore { try $0.counts().total } == 0)
        for _ in 0 ..< 100 {
            try await Task.sleep(for: .milliseconds(20))
            if recorder.withStore({ try $0.counts().total }) == 1 { break }
        }
        #expect(recorder.withStore { try $0.counts().total } == 1)
    }

    /// The quit writes the events that wait before it returns.
    @Test func theQuitWritesTheWaitingEvents() throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let recorder = try recorder(file: url, defaults: isolatedDefaults("quit"))
        recorder.record(.searchOpenResult(index: 0))
        recorder.appWillTerminate()
        #expect(recorder.withStore { try $0.counts().total } == 1)
    }

    /// Off stops the capture and deletes the store. On captures again.
    @Test func theSwitchOffDeletesTheStore() throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let defaults = try isolatedDefaults("switch")
        let recorder = recorder(file: url, defaults: defaults)
        recorder.record(.searchOpenResult(index: 0))
        recorder.flushAndWait()
        #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))

        recorder.record(.searchOpenResult(index: 1))
        defaults.set(false, forKey: UsageDataPreferences.storageKey)
        recorder.waitForStore()
        #expect(!recorder.isEnabled)
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        recorder.record(.searchOpenResult(index: 2))
        recorder.flushAndWait()
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))

        defaults.set(true, forKey: UsageDataPreferences.storageKey)
        recorder.record(.searchOpenResult(index: 3))
        recorder.flushAndWait()
        #expect(recorder.withStore { try $0.recent(limit: 10).map(\.props) } == [["index": .integer(3)]])
    }

    /// A switch that is off at the start deletes a store from before.
    @Test func aSwitchOffAtTheStartDeletesTheStore() throws {
        let url = temporaryFile()
        defer { AnalyticsStore.delete(at: url) }
        let store = try AnalyticsStore(fileURL: url)
        try store.insert([record(0, at: Date())], userID: Self.user)
        let defaults = try isolatedDefaults("offAtStart")
        defaults.set(false, forKey: UsageDataPreferences.storageKey)
        let recorder = recorder(file: url, defaults: defaults)
        recorder.waitForStore()
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        recorder.record(.searchOpenResult(index: 1))
        recorder.flushAndWait()
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }
}
