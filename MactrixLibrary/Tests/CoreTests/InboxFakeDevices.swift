@testable import Core
import Foundation
import MatrixRustSDK
import Models

// MATRIX-306: two and three devices on one server, for the tests of the inbox
// states.

/// One device. Its local store changes only with `sync()`.
@MainActor
struct InboxFakeDevice {
    let client: InboxFakeClient
    let model: InboxStateModel

    init(_ kind: DeviceKind, _ server: InboxFakeServer, merges: MergedChatDocument = MergedChatDocument()) {
        client = InboxFakeClient(server)
        model = InboxStateModel(client: client, device: kind) { merges }
    }

    func placement(of roomId: String) -> InboxPlacement {
        model.placement(of: roomId)
    }

    /// One sync response, and what the app does after it.
    func sync() async {
        client.sync()
        await model.refresh()
    }
}

final class InboxFakeServer: @unchecked Sendable {
    struct Latest {
        var date: Date
        var isOwn: Bool
    }

    var events: [String: String] = [:]
    var latest: [String: Latest] = [:]
    /// The event types, in the order of the writes.
    var writes: [String] = []
    /// The rooms that a device marked as unread.
    var unreadMarks: [String] = []

    /// The newest message of the room, from another person.
    @discardableResult
    func latest(inRoom roomId: String, minutesAgo: Double, isOwn: Bool = false) -> Date {
        let date = Date.now.addingTimeInterval(-minutesAgo * 60)
        latest[roomId] = Latest(date: date, isOwn: isOwn)
        return date
    }
}

/// One device's SDK client. Its reads return the local store.
final class InboxFakeClient: Client, @unchecked Sendable {
    struct NoNetwork: Error {}
    struct StoreIsBroken: Error {}

    nonisolated(unsafe) var server: InboxFakeServer!
    nonisolated(unsafe) var isOffline = false
    /// The server takes the writes, and the answer does not come: each write
    /// fails at the end of `silence`.
    nonisolated(unsafe) var losesAnswers = false
    /// Each read of the store fails.
    nonisolated(unsafe) var isStoreBroken = false
    /// The next read of the iPad's event, the last of the three, waits for
    /// it. The events of the read are then older than the store.
    nonisolated(unsafe) var hold: AsyncStream<Void>?
    /// The server answers the writes when it ends.
    nonisolated(unsafe) var silence: AsyncStream<Void>?
    /// Runs after the read of the Mac's event, the first of the three.
    nonisolated(unsafe) var betweenReads: (@MainActor () -> Void)?
    private nonisolated(unsafe) var events: [String: String] = [:]
    private nonisolated(unsafe) var latest: [String: InboxFakeServer.Latest] = [:]

    convenience init(_ server: InboxFakeServer) {
        self.init(noHandle: .init())
        self.server = server
    }

    func sync() {
        events = server.events
        latest = server.latest
    }

    @MainActor
    override func accountData(eventType: String) async throws -> String? {
        guard !isStoreBroken else { throw StoreIsBroken() }
        let event = events[eventType]
        if eventType == InboxStateDocument.eventType(of: .mac) {
            betweenReads?()
        }
        if let hold, eventType == InboxStateDocument.eventType(of: .ipad) {
            self.hold = nil
            for await _ in hold {}
        }
        return event
    }

    @MainActor
    override func setAccountData(eventType: String, content: String) async throws {
        if losesAnswers { take(eventType, content) }
        if let silence {
            for await _ in silence {}
        }
        guard !isOffline, !losesAnswers else { throw NoNetwork() }
        take(eventType, content)
    }

    private func take(_ eventType: String, _ content: String) {
        server.events[eventType] = content
        server.writes.append(eventType)
    }

    override func getRoom(roomId: String) throws -> MatrixRustSDK.Room? {
        let room = InboxFakeRoom(noHandle: .init())
        room.latest = latest[roomId]
        room.markUnread = { [server] in server?.unreadMarks.append(roomId) }
        return room
    }
}

private final class InboxFakeRoom: MatrixRustSDK.Room, @unchecked Sendable {
    nonisolated(unsafe) var latest: InboxFakeServer.Latest?
    nonisolated(unsafe) var markUnread: () -> Void = {}

    override func latestEvent() async -> LatestEventValue {
        guard let latest else { return .none }
        return .remote(
            timestamp: UInt64(latest.date.timeIntervalSince1970 * 1000),
            sender: "",
            isOwn: latest.isOwn,
            profile: .unavailable,
            content: .callInvite
        )
    }

    override func displayName() -> String? {
        nil
    }

    override func setUnreadFlag(newValue: Bool) async throws {
        if newValue { markUnread() }
    }
}
