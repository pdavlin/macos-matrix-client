import MatrixRustSDK

/// One read of the account data events that the devices merge (MATRIX-306).
///
/// The SDK reads one event at a time, and sync can come between two reads.
/// The events can then be from different times.
struct AccountDataRead: Equatable {
    /// The content of each event that is set, by its type.
    var events: [String: String]
    /// The store had all the events at one time.
    var isOneState: Bool
}

@MainActor
extension ClientProtocol {
    /// Reads the events again until two reads are equal: the store then had
    /// all of them at the start of the second read.
    ///
    /// - Parameters:
    ///   - last: the events of an earlier read, the first of the two. Most
    ///     reads find no change, and then need only one pass.
    ///   - tries: the limit when the events do not stop to change.
    func accountData(eventTypes: [String], last: [String: String]?, tries: Int = 5) async throws -> AccountDataRead {
        var last = last
        for _ in 0 ..< tries {
            var events: [String: String] = [:]
            for type in eventTypes {
                events[type] = try await accountData(eventType: type)
            }
            if events == last { return AccountDataRead(events: events, isOneState: true) }
            last = events
        }
        return AccountDataRead(events: last ?? [:], isOneState: false)
    }
}
