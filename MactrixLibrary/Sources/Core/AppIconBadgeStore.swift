import Foundation
import Models
import OSLog

/// The App Group copy of the iOS app icon badge state (MATRIX-244).
///
/// The app writes `AppIconBadgeSnapshot` each time its count changes, and
/// the Notification Service Extension reads it to badge a push
/// (`badgeForPush(roomID:)`). The Mac app does not use it.
///
/// A lock makes each read-modify-write of one process atomic: the extension
/// can handle two pushes at the same time. The app and the extension are
/// separate processes, so a write of one can replace a write of the other.
/// The app's write is the true state, and the app writes it again when a
/// scene becomes active (`DockBadgeController.reapply()`).
public final class AppIconBadgeStore: @unchecked Sendable {
    /// The store in the App Group defaults. Only iOS processes use it. Nil
    /// if Foundation refuses the suite name.
    public static let shared: AppIconBadgeStore? = UserDefaults(suiteName: AppGroup.identifier).map(AppIconBadgeStore.init)

    /// `shared` on iOS. Nil on macOS, so the Mac app never opens the App
    /// Group defaults.
    public static var platformDefault: AppIconBadgeStore? {
        #if os(iOS)
            shared
        #else
            nil
        #endif
    }

    static let storageKey = "io.davlin.matrixclient.appIconBadge"

    private let defaults: UserDefaults
    private let lock = NSLock()

    public init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    /// The last snapshot, or nil if no app wrote one or it cannot be read.
    public func load() -> AppIconBadgeSnapshot? {
        lock.withLock { read() }
    }

    /// Replaces the snapshot. Nil removes it: the app is signed out or the
    /// badge is off, and the extension then leaves the badge as it is.
    public func save(_ snapshot: AppIconBadgeSnapshot?) {
        lock.withLock { write(snapshot) }
    }

    /// The badge for a push from `roomID`, by
    /// `AppIconBadgeSnapshot.badgeAfterPush(roomID:)`. Saves the snapshot
    /// with the pushed chat, so a second push from the same chat adds
    /// nothing.
    ///
    /// - Returns: the badge number, or nil when there is no snapshot. Then
    ///   the push does not change the badge.
    public func badgeForPush(roomID: String) -> Int? {
        lock.withLock {
            guard var snapshot = read() else { return nil }
            let badge = snapshot.badgeAfterPush(roomID: roomID)
            write(snapshot)
            return badge
        }
    }

    private func read() -> AppIconBadgeSnapshot? {
        guard let data = defaults.data(forKey: Self.storageKey) else { return nil }
        do {
            return try JSONDecoder().decode(AppIconBadgeSnapshot.self, from: data)
        } catch {
            Logger.notification.error("app icon badge: unreadable snapshot: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private func write(_ snapshot: AppIconBadgeSnapshot?) {
        guard let snapshot else {
            defaults.removeObject(forKey: Self.storageKey)
            return
        }
        do {
            try defaults.set(JSONEncoder().encode(snapshot), forKey: Self.storageKey)
        } catch {
            Logger.notification.error("app icon badge: snapshot not written: \(String(describing: error), privacy: .public)")
        }
    }
}
