import Foundation
import SQLite3

/// The local event store (MATRIX-330): one SQLite file through the system
/// `SQLite3` module, apart from the SDK stores.
///
/// Not thread-safe: `AnalyticsRecorder` uses it on its one serial queue.
///
/// Retention: an uploaded event stays 7 days, so that a feedback report can
/// attach the last 200 (MATRIX-331). An event that is not uploaded stays 30
/// days. An event that the server refused (400) is deleted.
///
/// The `feedback_outbox` table (MATRIX-331) keeps each feedback report from
/// before its first post until the server takes it, so that no feedback is
/// lost. `prune` never touches it. The switch-off deletes the events only,
/// and the file only when the outbox is empty
/// (`AnalyticsStoreQueue.deleteStore`).
///
/// Each event keeps the user of the session that recorded it (an MXID,
/// which the content rule allows), so that only that user's token uploads
/// it. An event recorded with no session gets the next user that connects.
public final class AnalyticsStore {
    public static let uploadedRetention: TimeInterval = 7 * 24 * 60 * 60
    public static let pendingRetention: TimeInterval = 30 * 24 * 60 * 60

    public let fileURL: URL
    private var database: OpaquePointer?

    public struct Failure: Error, Equatable {
        /// The SQLite result code.
        public let code: Int32
        /// The statement that failed, for the log. Never a value.
        public let step: String
    }

    /// Opens the store, and makes the file and its folder when they are
    /// missing.
    public init(fileURL: URL) throws {
        self.fileURL = fileURL
        try FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let result = sqlite3_open_v2(fileURL.path(percentEncoded: false), &handle, flags, nil)
        guard result == SQLITE_OK else {
            sqlite3_close(handle)
            throw Failure(code: result, step: "open")
        }
        database = handle
        // Version 1 adds the user. A store of an older build is local test
        // data only, so it starts again.
        if try userVersion() < Self.schemaVersion {
            try execute("DROP TABLE IF EXISTS events", step: "schema")
        }
        try execute(
            """
            CREATE TABLE IF NOT EXISTS events (
                id TEXT PRIMARY KEY,
                ts INTEGER NOT NULL,
                session_id TEXT NOT NULL,
                name TEXT NOT NULL,
                props TEXT NOT NULL,
                user_id TEXT,
                uploaded_at INTEGER
            );
            CREATE INDEX IF NOT EXISTS events_by_state ON events (uploaded_at, user_id, ts);
            CREATE INDEX IF NOT EXISTS events_by_time ON events (ts);
            CREATE TABLE IF NOT EXISTS feedback_outbox (
                id TEXT PRIMARY KEY,
                user_id TEXT NOT NULL,
                created_at INTEGER NOT NULL,
                body BLOB NOT NULL,
                refused_status INTEGER
            );
            PRAGMA user_version = \(Self.schemaVersion);
            """,
            step: "schema"
        )
    }

    /// MATRIX-331 adds the `feedback_outbox` table with `IF NOT EXISTS`
    /// and keeps the version: a higher version would drop the events of a
    /// store of MATRIX-330.
    static let schemaVersion: Int32 = 1

    private func userVersion() throws -> Int32 {
        let statement = try prepare("PRAGMA user_version", step: "schema")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw Failure(code: sqlite3_errcode(database), step: "schema") }
        return sqlite3_column_int(statement, 0)
    }

    deinit {
        sqlite3_close(database)
    }

    /// Removes the store's file and SQLite's side files.
    public static func delete(at fileURL: URL) {
        for suffix in ["", "-journal", "-wal", "-shm"] {
            let url = URL(filePath: fileURL.path(percentEncoded: false) + suffix)
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Writes

    /// Adds events of `userID`, or of no user yet. An ID that is in the
    /// store already is kept as it is.
    public func insert(_ records: [AnalyticsRecord], userID: String? = nil) throws {
        guard !records.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try transaction {
            let statement = try prepare(
                "INSERT OR IGNORE INTO events (id, ts, session_id, name, props, user_id) VALUES (?, ?, ?, ?, ?, ?)",
                step: "insert"
            )
            defer { sqlite3_finalize(statement) }
            for record in records {
                let props = try String(bytes: encoder.encode(record.props), encoding: .utf8) ?? "{}"
                bind(record.id.uuidString.lowercased(), at: 1, in: statement)
                sqlite3_bind_int64(statement, 2, record.ts)
                bind(record.sessionID.uuidString.lowercased(), at: 3, in: statement)
                bind(record.name, at: 4, in: statement)
                bind(props, at: 5, in: statement)
                if let userID {
                    bind(userID, at: 6, in: statement)
                } else {
                    sqlite3_bind_null(statement, 6)
                }
                try stepDone(statement, step: "insert")
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
            }
        }
    }

    /// Marks events as uploaded. Only a 200 from the server calls this.
    public func markUploaded(_ ids: [UUID], at date: Date) throws {
        let uploadedAt = AnalyticsRecord.unixMilliseconds(date)
        try update(ids, sql: "UPDATE events SET uploaded_at = \(uploadedAt) WHERE id = ?", step: "mark uploaded")
    }

    /// Gives the events of no user to `userID`: the user that connects
    /// after them.
    public func claimUnowned(for userID: String) throws {
        let statement = try prepare("UPDATE events SET user_id = ? WHERE user_id IS NULL", step: "claim")
        defer { sqlite3_finalize(statement) }
        bind(userID, at: 1, in: statement)
        try stepDone(statement, step: "claim")
    }

    /// Removes events that the server refused, so that they never go again.
    public func drop(_ ids: [UUID]) throws {
        try update(ids, sql: "DELETE FROM events WHERE id = ?", step: "drop")
    }

    /// Removes uploaded events older than 7 days and other events older
    /// than 30 days.
    public func prune(now: Date) throws {
        let uploadedCutoff = AnalyticsRecord.unixMilliseconds(now.addingTimeInterval(-Self.uploadedRetention))
        let pendingCutoff = AnalyticsRecord.unixMilliseconds(now.addingTimeInterval(-Self.pendingRetention))
        try execute(
            """
            DELETE FROM events WHERE uploaded_at IS NOT NULL AND ts < \(uploadedCutoff);
            DELETE FROM events WHERE ts < \(pendingCutoff);
            """,
            step: "prune"
        )
    }

    // MARK: - Reads

    /// The columns that `records` reads.
    private static let columns = "SELECT rowid, id, ts, session_id, name, props FROM events"

    /// The oldest events of `userID` that wait for an upload.
    public func pending(limit: Int, userID: String) throws -> [AnalyticsRecord] {
        try records(
            "\(Self.columns) WHERE uploaded_at IS NULL AND user_id = ? ORDER BY ts, rowid LIMIT ?",
            userID: userID,
            limit: limit
        )
    }

    /// The newest `limit` events, uploaded or not, oldest first: of
    /// `userID` and of no user, or of every user when `userID` is nil.
    public func recent(limit: Int, userID: String? = nil) throws -> [AnalyticsRecord] {
        if let userID {
            return try records(
                "\(Self.columns) WHERE user_id = ? OR user_id IS NULL ORDER BY ts DESC, rowid DESC LIMIT ?",
                userID: userID,
                limit: limit
            ).reversed()
        }
        return try records(
            "\(Self.columns) ORDER BY ts DESC, rowid DESC LIMIT ?",
            userID: nil,
            limit: limit
        ).reversed()
    }

    /// Writes props that do not decode. For tests.
    func corruptProps(of id: UUID) throws {
        try update([id], sql: "UPDATE events SET props = 'not json' WHERE id = ?", step: "corrupt")
    }

    /// The user of each stored event, by ID. For tests.
    func users() throws -> [UUID: String?] {
        let statement = try prepare("SELECT id, user_id FROM events", step: "users")
        defer { sqlite3_finalize(statement) }
        var result: [UUID: String?] = [:]
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = UUID(uuidString: text(statement, 0)) else { continue }
            result[id] = sqlite3_column_type(statement, 1) == SQLITE_NULL ? String?.none : text(statement, 1)
        }
        return result
    }

    /// The number of events, and of those that wait for an upload.
    public func counts() throws -> (total: Int, pending: Int) {
        let statement = try prepare(
            "SELECT COUNT(*), COALESCE(SUM(uploaded_at IS NULL), 0) FROM events",
            step: "count"
        )
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw Failure(code: sqlite3_errcode(database), step: "count") }
        return (Int(sqlite3_column_int64(statement, 0)), Int(sqlite3_column_int64(statement, 1)))
    }

    // MARK: - SQLite

    /// The rows of `sql` (rowid, id, ts, session_id, name, props). A row
    /// that does not decode is deleted, so that it never fills a batch.
    private func records(_ sql: String, userID: String?, limit: Int) throws -> [AnalyticsRecord] {
        let statement = try prepare(sql, step: "select")
        var index: Int32 = 1
        if let userID {
            bind(userID, at: index, in: statement)
            index += 1
        }
        sqlite3_bind_int64(statement, index, Int64(limit))
        let decoder = JSONDecoder()
        var result: [AnalyticsRecord] = []
        var undecodable: [Int64] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else {
                sqlite3_finalize(statement)
                throw Failure(code: code, step: "select")
            }
            guard let id = UUID(uuidString: text(statement, 1)),
                  let sessionID = UUID(uuidString: text(statement, 3)),
                  let props = try? decoder.decode([String: AnalyticsValue].self, from: Data(text(statement, 5).utf8))
            else {
                undecodable.append(sqlite3_column_int64(statement, 0))
                continue
            }
            result.append(AnalyticsRecord(
                id: id,
                ts: sqlite3_column_int64(statement, 2),
                sessionID: sessionID,
                name: text(statement, 4),
                props: props
            ))
        }
        sqlite3_finalize(statement)
        if !undecodable.isEmpty {
            let rowIDs = undecodable.map(String.init).joined(separator: ",")
            try execute("DELETE FROM events WHERE rowid IN (\(rowIDs))", step: "delete undecodable")
        }
        return result
    }

    private func update(_ ids: [UUID], sql: String, step: String) throws {
        guard !ids.isEmpty else { return }
        try transaction {
            let statement = try prepare(sql, step: step)
            defer { sqlite3_finalize(statement) }
            for id in ids {
                bind(id.uuidString.lowercased(), at: 1, in: statement)
                try stepDone(statement, step: step)
                sqlite3_reset(statement)
            }
        }
    }

    private func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE", step: "begin")
        do {
            try body()
            try execute("COMMIT", step: "commit")
        } catch {
            try? execute("ROLLBACK", step: "rollback")
            throw error
        }
    }

    private func execute(_ sql: String, step: String) throws {
        let result = sqlite3_exec(database, sql, nil, nil, nil)
        guard result == SQLITE_OK else { throw Failure(code: result, step: step) }
    }

    private func prepare(_ sql: String, step: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
        guard result == SQLITE_OK else {
            sqlite3_finalize(statement)
            throw Failure(code: result, step: step)
        }
        return statement
    }

    private func stepDone(_ statement: OpaquePointer?, step: String) throws {
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE else { throw Failure(code: result, step: step) }
    }

    /// SQLite copies the text before the call returns.
    private func bind(_ value: String, at index: Int32, in statement: OpaquePointer?) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, index, value, -1, transient)
    }

    private func text(_ statement: OpaquePointer?, _ column: Int32) -> String {
        guard let pointer = sqlite3_column_text(statement, column) else { return "" }
        return String(cString: pointer)
    }
}

extension AnalyticsStore {
    /// Removes every event and compacts the file, so that no deleted row
    /// stays in the file's free pages. The outbox stays.
    func deleteEvents() throws {
        try execute("DELETE FROM events; VACUUM;", step: "delete events")
    }

    // MARK: - Feedback outbox (MATRIX-331)

    /// Adds a report, or replaces the row of its ID.
    func saveFeedback(_ row: FeedbackOutboxRow) throws {
        let statement = try prepare(
            "INSERT OR REPLACE INTO feedback_outbox (id, user_id, created_at, body, refused_status) VALUES (?, ?, ?, ?, ?)",
            step: "save feedback"
        )
        defer { sqlite3_finalize(statement) }
        bind(row.id.uuidString.lowercased(), at: 1, in: statement)
        bind(row.userID, at: 2, in: statement)
        sqlite3_bind_int64(statement, 3, row.createdAt)
        bindBlob(row.body, at: 4, in: statement)
        if let status = row.refusedStatus {
            sqlite3_bind_int64(statement, 5, Int64(status))
        } else {
            sqlite3_bind_null(statement, 5)
        }
        try stepDone(statement, step: "save feedback")
    }

    /// The reports of `userID`, oldest first: those that wait for a post,
    /// or those that the server refused.
    func feedback(userID: String, refused: Bool) throws -> [FeedbackOutboxRow] {
        let condition = refused ? "refused_status IS NOT NULL" : "refused_status IS NULL"
        let statement = try prepare(
            """
            SELECT id, user_id, created_at, body, refused_status FROM feedback_outbox
            WHERE user_id = ? AND \(condition) ORDER BY created_at, rowid
            """,
            step: "read feedback"
        )
        defer { sqlite3_finalize(statement) }
        bind(userID, at: 1, in: statement)
        var rows: [FeedbackOutboxRow] = []
        while true {
            let code = sqlite3_step(statement)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw Failure(code: code, step: "read feedback") }
            guard let id = UUID(uuidString: text(statement, 0)) else { continue }
            let count = Int(sqlite3_column_bytes(statement, 3))
            let body = sqlite3_column_blob(statement, 3).map { Data(bytes: $0, count: count) } ?? Data()
            let status = sqlite3_column_type(statement, 4) == SQLITE_NULL ? nil : Int(sqlite3_column_int64(statement, 4))
            rows.append(FeedbackOutboxRow(
                id: id,
                userID: text(statement, 1),
                createdAt: sqlite3_column_int64(statement, 2),
                body: body,
                refusedStatus: status
            ))
        }
        return rows
    }

    /// Marks a report that the server refused: it stays, so that the form
    /// can show it, and is not posted again.
    func markFeedbackRefused(_ id: UUID, status: Int) throws {
        let statement = try prepare("UPDATE feedback_outbox SET refused_status = ? WHERE id = ?", step: "refuse feedback")
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_int64(statement, 1, Int64(status))
        bind(id.uuidString.lowercased(), at: 2, in: statement)
        try stepDone(statement, step: "refuse feedback")
    }

    /// Empties `recent_events` in every report of the outbox, and keeps
    /// each report's ID: the switch-off deletes the usage data that a
    /// waiting report holds (MATRIX-331).
    func removeRecentEventsFromFeedback() throws {
        let select = try prepare("SELECT id, body FROM feedback_outbox", step: "read feedback bodies")
        defer { sqlite3_finalize(select) }
        var rows: [(id: String, body: Data)] = []
        while true {
            let code = sqlite3_step(select)
            if code == SQLITE_DONE { break }
            guard code == SQLITE_ROW else { throw Failure(code: code, step: "read feedback bodies") }
            let count = Int(sqlite3_column_bytes(select, 1))
            let body = sqlite3_column_blob(select, 1).map { Data(bytes: $0, count: count) } ?? Data()
            rows.append((text(select, 0), body))
        }
        try transaction {
            let update = try prepare("UPDATE feedback_outbox SET body = ? WHERE id = ?", step: "strip feedback events")
            defer { sqlite3_finalize(update) }
            for row in rows {
                guard let stripped = FeedbackPayload.removingRecentEvents(from: row.body) else { continue }
                bindBlob(stripped, at: 1, in: update)
                bind(row.id, at: 2, in: update)
                try stepDone(update, step: "strip feedback events")
                sqlite3_reset(update)
                sqlite3_clear_bindings(update)
            }
        }
    }

    func removeFeedback(_ id: UUID) throws {
        try update([id], sql: "DELETE FROM feedback_outbox WHERE id = ?", step: "remove feedback")
    }

    /// The number of reports in the outbox, of every user.
    func feedbackCount() throws -> Int {
        let statement = try prepare("SELECT COUNT(*) FROM feedback_outbox", step: "count feedback")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw Failure(code: sqlite3_errcode(database), step: "count feedback") }
        return Int(sqlite3_column_int64(statement, 0))
    }

    /// SQLite copies the bytes before the call returns.
    private func bindBlob(_ value: Data, at index: Int32, in statement: OpaquePointer?) {
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        _ = value.withUnsafeBytes { buffer in
            sqlite3_bind_blob(statement, index, buffer.baseAddress, Int32(buffer.count), transient)
        }
    }
}
