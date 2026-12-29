import Foundation

/// The `session_id` rule of the events (MATRIX-330): a new UUID at each
/// launch, and on iOS also at each return to the foreground after more than
/// 5 minutes in the background.
///
/// It also keeps the times of the last foreground and background, for
/// `app.foreground` and `app.background`.
public struct AnalyticsSessionClock: Sendable {
    /// The longest time in the background that keeps the session.
    public static let renewalGap: TimeInterval = 5 * 60

    public private(set) var sessionID: UUID
    /// Whether a long background starts a new session: true on iOS.
    public let renewsAfterBackground: Bool
    public private(set) var activeSince: Date?
    public private(set) var backgroundSince: Date?

    public init(renewsAfterBackground: Bool, sessionID: UUID = UUID()) {
        self.renewsAfterBackground = renewsAfterBackground
        self.sessionID = sessionID
    }

    /// What `becameActive(at:)` found.
    public enum Activation: Equatable, Sendable {
        /// The app was active already.
        case repeated
        /// The first foreground of the process.
        case first
        /// A return from the background after `gap` seconds.
        case returned(gap: TimeInterval)
    }

    /// The app became active.
    public mutating func becameActive(at now: Date, newSessionID: () -> UUID = UUID.init) -> Activation {
        guard activeSince == nil else { return .repeated }
        activeSince = now
        guard let backgroundSince else { return .first }
        self.backgroundSince = nil
        let gap = max(0, now.timeIntervalSince(backgroundSince))
        if renewsAfterBackground, gap > Self.renewalGap {
            sessionID = newSessionID()
        }
        return .returned(gap: gap)
    }

    /// The app went to the background (on the Mac: it stopped being the
    /// active app).
    ///
    /// - Returns: the time it was active, or nil if it was not active.
    public mutating func enteredBackground(at now: Date) -> TimeInterval? {
        guard let activeSince else { return nil }
        self.activeSince = nil
        backgroundSince = now
        return max(0, now.timeIntervalSince(activeSince))
    }
}
