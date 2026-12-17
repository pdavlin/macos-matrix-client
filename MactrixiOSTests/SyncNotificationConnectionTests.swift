@testable import Core
import MatrixRustSDK
import Models
import XCTest

/// MATRIX-317: the notifications of sync go through `SyncNotificationQueue`,
/// which asks the app's client. Only the Mac registers the listener. The test
/// is here because the notification center needs an app.
@MainActor
final class SyncNotificationConnectionTests: XCTestCase {
    func testTheListenerOfTheAppUsesTheQueue() async throws {
        let name = "SyncNotificationConnectionTests-\(UUID())"
        let settings = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { settings.removePersistentDomain(forName: name) }
        let key = "syncNotificationMemory"
        func lastEvents() -> [String: String]? {
            settings.data(forKey: key).flatMap { try? JSONDecoder().decode(SyncNotificationMemory.self, from: $0) }?.last
        }
        let client = ReadClient(noHandle: .init())

        // Damaged: the memory begins again.
        settings.set(Data("damaged".utf8), forKey: key)

        let notifications = MatrixNotifications(settingsStore: settings)
        notifications.client = { client }
        notifications.syncQueue.start(at: Date(timeIntervalSince1970: 1000))
        XCTAssertEqual(lastEvents(), [:])
        notifications.onNotification(notification: .reply("$1"), roomId: "!a")
        notifications.syncQueue.onUpdate(state: .running)
        // The client has a receipt on the message, so nothing shows.
        while client.receiptReads.count < 6 {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(Set(client.receiptReads), [.unthreaded, .main, .thread(threadRootEventId: "$root")])
        XCTAssertEqual(lastEvents(), ["!a": "$1"])

        // The next launch knows the message: no read for it.
        let next = MatrixNotifications(settingsStore: settings)
        next.client = { client }
        next.syncQueue.start()
        next.onNotification(notification: .reply("$1"), roomId: "!a")
        next.onNotification(notification: .reply("$1"), roomId: "!b")
        next.syncQueue.onUpdate(state: .running)
        while client.receiptReads.count < 12 {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(client.rooms, ["!a", "!b"])
        XCTAssertEqual(lastEvents(), ["!a": "$1", "!b": "$1"])

        // The sign-out.
        next.syncQueue.close()
        XCTAssertNil(settings.data(forKey: key))
    }
}

private final class ReadClient: Client, @unchecked Sendable {
    private final class ReadRoom: MatrixRustSDK.Room, @unchecked Sendable {
        nonisolated(unsafe) var client: ReadClient!

        @MainActor
        override func loadUserReceipt(receiptType _: ReceiptType, thread: ReceiptThread, userId _: String) async throws -> UserReceipt? {
            client.receiptReads.append(thread)
            return UserReceipt(eventId: "$1", receipt: Receipt(timestamp: nil))
        }
    }

    nonisolated(unsafe) var receiptReads: [ReceiptThread] = []
    /// The rooms in the order of their first read.
    nonisolated(unsafe) var rooms: [String] = []

    override func userId() throws -> String {
        "@me:example.org"
    }

    override func getRoom(roomId: String) throws -> MatrixRustSDK.Room? {
        if !rooms.contains(roomId) { rooms.append(roomId) }
        let room = ReadRoom(noHandle: .init())
        room.client = self
        return room
    }
}

private final class ReplyEvent: TimelineEvent, @unchecked Sendable {
    nonisolated(unsafe) var id = ""

    override func eventId() -> String {
        id
    }

    override func threadRootEventId() -> String? {
        "$root"
    }

    override func timestamp() -> Timestamp {
        2_000_000
    }
}

private extension NotificationItem {
    static func reply(_ id: String) -> NotificationItem {
        let event = ReplyEvent(noHandle: .init())
        event.id = id
        return NotificationItem(
            event: .timeline(event: event),
            rawEvent: "",
            senderInfo: NotificationSenderInfo(displayName: nil, avatarUrl: nil, isNameAmbiguous: false),
            roomInfo: NotificationRoomInfo(
                displayName: "", avatarUrl: nil, canonicalAlias: nil, topic: nil, joinRule: nil, joinedMembersCount: 2,
                activeServiceMembersCount: 0, serviceMembers: [], isEncrypted: false, isDirect: false, isSpace: false, isDm: false
            ),
            isNoisy: nil, hasMention: nil, threadId: nil, actions: nil
        )
    }
}
