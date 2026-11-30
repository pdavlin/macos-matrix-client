@testable import Core
import Foundation
import Models
import Testing

/// MATRIX-244: the App Group copy of the app icon badge state that the
/// Notification Service Extension reads.
struct AppIconBadgeStoreTests {
    private let suiteName = "AppIconBadgeStoreTests.\(UUID().uuidString)"

    private func withStore(_ body: (AppIconBadgeStore, UserDefaults) throws -> Void) throws {
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        try body(AppIconBadgeStore(defaults: defaults), defaults)
    }

    /// Before the app writes a count, a push leaves the badge as it is.
    @Test func noSnapshotGivesNoBadge() throws {
        try withStore { store, _ in
            #expect(store.load() == nil)
            #expect(store.badgeForPush(roomID: "!a") == nil)
            #expect(store.load() == nil)
        }
    }

    @Test func saveThenLoad() throws {
        try withStore { store, _ in
            let snapshot = AppIconBadgeSnapshot(unreadChatIDs: ["!a"], chatIDByRoomID: ["!b": "m"], excludedRoomIDs: ["!c"])
            store.save(snapshot)
            #expect(store.load() == snapshot)
        }
    }

    /// A push saves its chat, so the next push of the same chat adds nothing.
    @Test func pushIsSaved() throws {
        try withStore { store, _ in
            store.save(AppIconBadgeSnapshot(unreadChatIDs: ["!a"]))
            #expect(store.badgeForPush(roomID: "!b") == 2)
            #expect(store.badgeForPush(roomID: "!b") == 2)
            #expect(store.load()?.unreadChatIDs == ["!a", "!b"])
        }
    }

    /// Sign-out or a badge turned off removes the snapshot.
    @Test func saveNilRemoves() throws {
        try withStore { store, _ in
            store.save(AppIconBadgeSnapshot(unreadChatIDs: ["!a"]))
            store.save(nil)
            #expect(store.load() == nil)
            #expect(store.badgeForPush(roomID: "!a") == nil)
        }
    }

    @Test func unreadableSnapshotGivesNoBadge() throws {
        try withStore { store, defaults in
            defaults.set(Data("not json".utf8), forKey: AppIconBadgeStore.storageKey)
            #expect(store.load() == nil)
            #expect(store.badgeForPush(roomID: "!a") == nil)
        }
    }
}
