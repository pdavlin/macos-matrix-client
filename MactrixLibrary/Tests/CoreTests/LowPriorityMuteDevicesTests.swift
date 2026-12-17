@testable import Core
import Foundation
import MatrixRustSDK
@testable import Models
import Testing

/// MATRIX-306: the Low Priority mute record of two and three devices on one
/// server. Each device has its own local store, which changes only with
/// `sync()`.
@MainActor
struct LowPriorityMuteDevicesTests {
    private static let room = "!a:example.org"

    private let server = FakeMuteServer()

    private func device(_ kind: DeviceKind) -> (client: FakeMuteClient, controller: LowPriorityMuteController) {
        let client = FakeMuteClient(server)
        client.sync()
        return (client, LowPriorityMuteController(client: client, device: kind, waitForSync: {}))
    }

    /// The chat leaves Low Priority, and the user mutes it before the echo of
    /// the removed entry. The removal has the stamp of the entry + 1 ms, so it
    /// is as old as the entry from the start.
    @Test(arguments: [1, 29, 30, 31, 40, 365])
    func aMuteByHandBeforeTheEchoStays(days: Int64) async throws {
        let stamp = InboxRoomState.milliseconds(of: .now) - days * 24 * 60 * 60 * 1000
        server.events[LowPriorityMuteEvent.eventType(of: .mac)] =
            #"{"version":1,"rooms":{"\#(Self.room)":{"previous_mode":"all","changed_at":\#(stamp)}}}"#
        server.modes[Self.room] = .mute
        let mac = device(.mac)
        #expect(await mac.controller.setLowPriority(false, roomIds: [Self.room]).value.isEmpty)
        #expect(server.modes[Self.room] == .allMessages)
        #expect(try await !mac.controller.hasEntry(roomId: Self.room))

        // What `MatrixClient.setMuted` does.
        #expect(await mac.controller.forgetEntry(roomId: Self.room).value)
        server.modes[Self.room] = .mute
        for _ in 0 ..< 3 {
            // As the reconcile: a muted chat that is not in Low Priority.
            #expect(await mac.controller.setLowPriority(false, roomIds: [Self.room]).value.isEmpty)
        }
        #expect(server.modes[Self.room] == .mute)
        #expect(server.writes.count == 1)

        mac.client.sync()
        #expect(try await !mac.controller.hasEntry(roomId: Self.room))
        #expect(try await !device(.iphone).controller.hasEntry(roomId: Self.room))
    }

    /// Every device ends one mute before any echo: one write each, one change
    /// of the mode, and then nothing more.
    @Test(arguments: [2, 3])
    func devicesThatEndOneMuteWriteOneTimeEach(count: Int) async {
        let devices = DeviceKind.allCases.prefix(count).map(device)
        server.modes[Self.room] = .allMessages
        #expect(await devices[0].controller.setLowPriority(true, roomIds: [Self.room]).value.isEmpty)
        #expect(server.modes[Self.room] == .mute)
        for device in devices { device.client.sync() }
        (server.writes, server.modeChanges) = ([], 0)

        for _ in 0 ..< 5 {
            for device in devices {
                #expect(await device.controller.setLowPriority(false, roomIds: [Self.room]).value.isEmpty)
            }
            for device in devices { device.client.sync() }
        }
        #expect(server.writes == DeviceKind.allCases.prefix(count).map(LowPriorityMuteEvent.eventType(of:)))
        #expect(server.modeChanges == 1)
        #expect(server.modes[Self.room] == .allMessages)
    }
}

private final class FakeMuteServer: @unchecked Sendable {
    var events: [String: String] = [:]
    var modes: [String: RoomNotificationMode] = [:]
    var modeChanges = 0
    /// The event types, in the order of the writes.
    var writes: [String] = []
}

/// One device's SDK client. Its reads of account data return the local store.
private final class FakeMuteClient: Client, @unchecked Sendable {
    nonisolated(unsafe) var server: FakeMuteServer!
    private nonisolated(unsafe) var events: [String: String] = [:]

    convenience init(_ server: FakeMuteServer) {
        self.init(noHandle: .init())
        self.server = server
    }

    func sync() {
        events = server.events
    }

    override func accountData(eventType: String) async throws -> String? {
        events[eventType]
    }

    override func setAccountData(eventType: String, content: String) async throws {
        server.events[eventType] = content
        server.writes.append(eventType)
    }

    override func getRoom(roomId: String) throws -> MatrixRustSDK.Room? {
        let room = FakeMuteRoom(noHandle: .init())
        room.roomId = roomId
        return room
    }

    override func getNotificationSettings() async -> NotificationSettings {
        let settings = FakeMuteSettings(noHandle: .init())
        settings.server = server
        return settings
    }
}

private final class FakeMuteRoom: MatrixRustSDK.Room, @unchecked Sendable {
    nonisolated(unsafe) var roomId = ""

    override func id() -> String {
        roomId
    }

    override func setIsLowPriority(isLowPriority _: Bool, tagOrder _: Double?) async throws {}
}

private final class FakeMuteSettings: NotificationSettings, @unchecked Sendable {
    nonisolated(unsafe) var server: FakeMuteServer!

    override func getUserDefinedRoomNotificationMode(roomId: String) async throws -> RoomNotificationMode? {
        server.modes[roomId]
    }

    override func setRoomNotificationMode(roomId: String, mode: RoomNotificationMode) async throws {
        server.modes[roomId] = mode
        server.modeChanges += 1
    }
}
