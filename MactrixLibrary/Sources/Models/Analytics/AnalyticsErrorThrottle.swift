import Foundation
import Synchronization

/// At most one `app.error` for each area and code in a minute (MATRIX-330):
/// an offline launch fails every image, and a new device can fail to
/// decrypt hundreds of events at once.
public final class AnalyticsErrorThrottle: Sendable {
    public static let shared = AnalyticsErrorThrottle()

    public static let interval: Duration = .seconds(60)

    private let lastNoted = Mutex<[String: ContinuousClock.Instant]>([:])

    public init() {}

    /// Whether an event for `area` and `code` may go now. A yes starts the
    /// wait for the next one.
    public func allows(area: AnalyticsEvent.ErrorArea, code: AnalyticsErrorCode, now: ContinuousClock.Instant = .now) -> Bool {
        let key = "\(area.rawValue).\(code.rawValue)"
        return lastNoted.withLock { lastNoted in
            if let last = lastNoted[key], now - last < Self.interval { return false }
            lastNoted[key] = now
            return true
        }
    }
}
