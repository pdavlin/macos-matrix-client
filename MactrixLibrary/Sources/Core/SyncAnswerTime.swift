import Foundation

// MATRIX-313: how new the data of a sync answer is. Times of the wall clock,
// because the due times and the stamps of the other devices are too.

/// Tells when the request of each room list answer started.
///
/// The SDK sends one request at a time and sets a state after each answer. So
/// the request of an answer started when the state before it came. The answer
/// itself can be old: after a wake, the first one can belong to a request from
/// before the sleep.
struct SyncRequestTime {
    private var lastState: Date?

    /// Notes a state that came at `now`.
    ///
    /// - Returns: when the request of its answer started, or nil for the first
    ///   state.
    mutating func request(ofStateAt now: Date) -> Date? {
        defer { lastState = now }
        return lastState
    }
}

/// The states have every change that the server got before this time.
///
/// A time later than now comes from a clock that was ahead. It says nothing
/// about the data, so it does not count.
struct SyncedThrough {
    private var date: Date?

    /// Notes a read of the store after an answer. Answers can come here in
    /// another order: the newest request counts.
    mutating func note(requestedAt: Date?, now: Date) {
        date = [date, requestedAt].compactMap(\.self).filter { $0 <= now }.max()
    }

    /// Nil when no answer counts.
    mutating func date(at now: Date) -> Date? {
        note(requestedAt: nil, now: now)
        return date
    }
}
