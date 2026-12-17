@testable import Core
import Foundation
import MatrixRustSDK
@testable import Models
import Testing

/// MATRIX-306: the inbox states of two and three devices on one server. Each
/// device has its own local store, which changes only with `sync()`.
@MainActor
struct InboxStateDevicesTests {
    private static let room = "!a:example.org"
    private static let other = "!b:example.org"

    private let server = FakeServer()

    // MARK: Both orders

    @Test(arguments: [[DeviceKind.iphone, .mac], [.mac, .iphone]])
    func theLaterChangeWinsInBothOrders(order: [DeviceKind]) async {
        let first = Device(order[0], server), second = Device(order[1], server)
        #expect(await first.model.archive(roomIds: [Self.room]).value)
        await second.sync()
        #expect(second.placement == .archived)
        #expect(await second.model.unarchive(roomIds: [Self.room]).value)
        await first.sync()
        await second.sync()
        #expect(first.placement == .inbox)
        #expect(second.placement == .inbox)
    }

    /// Both devices change before either sees the other's change. Nothing of
    /// another chat is lost.
    @Test
    func changesAtTheSameTimeKeepTheOtherChats() async {
        let mac = Device(.mac, server), phone = Device(.iphone, server)
        #expect(await mac.model.archive(roomIds: [Self.room]).value)
        #expect(await phone.model.archive(roomIds: [Self.other]).value)
        for device in [mac, phone] {
            await device.sync()
            #expect(device.model.hiddenRoomIds == [Self.room, Self.other])
        }
    }

    @Test(arguments: [[DeviceKind.iphone, .mac], [.mac, .iphone]])
    func aDeviceThatWasOfflineOverwritesNothing(order: [DeviceKind]) async {
        let offline = Device(order[0], server), online = Device(order[1], server)
        #expect(await offline.model.archive(roomIds: [Self.room]).value)
        await offline.sync()
        await online.sync()

        offline.client.isOffline = true
        #expect(await online.model.unarchive(roomIds: [Self.room]).value)
        // The chat stays as it was, and the caller knows.
        #expect(await !offline.model.archive(roomIds: [Self.other]).value)
        #expect(offline.model.hiddenRoomIds == [Self.room])

        offline.client.isOffline = false
        // Before its sync it still has the old state.
        #expect(await offline.model.archive(roomIds: [Self.other]).value)
        await offline.sync()
        await online.sync()
        #expect(offline.model.hiddenRoomIds == [Self.other])
        #expect(online.model.hiddenRoomIds == [Self.other])
    }

    // MARK: The store

    /// The app stops before the sync echo, and starts again with the old
    /// store. The first write waits for the sync.
    @Test
    func aWriteAfterARelaunchKeepsTheLastWriteBefore() async {
        let client = FakeDeviceClient(server)
        let before = InboxStateModel(client: client, device: .mac) { MergedChatDocument() }
        #expect(await before.archive(roomIds: [Self.room]).value)

        let after = InboxStateModel(client: client, device: .mac, waitForFirstSync: {
            client.sync()
            return true
        }, mergedChats: { MergedChatDocument() })
        await after.read()
        #expect(after.hiddenRoomIds.isEmpty)
        #expect(await after.archive(roomIds: [Self.other]).value)
        #expect(after.hiddenRoomIds == [Self.room, Self.other])
    }

    @Test
    func aWriteWithNoFirstSyncFails() async {
        let client = FakeDeviceClient(server)
        let model = InboxStateModel(client: client, device: .mac, waitForFirstSync: { false }, mergedChats: { MergedChatDocument() })
        #expect(await !model.archive(roomIds: [Self.room]).value)
        #expect(server.writes.isEmpty)
        #expect(model.hiddenRoomIds.isEmpty)
    }

    /// No time limit: the write stays on the screen until the store has it.
    @Test
    func twoWritesBeforeTheEchoKeepBothChanges() async {
        let mac = Device(.mac, server)
        #expect(await mac.model.archive(roomIds: [Self.room]).value)
        await mac.model.refresh()
        #expect(mac.placement == .archived)
        #expect(await mac.model.archive(roomIds: [Self.other]).value)
        await mac.sync()
        #expect(mac.model.hiddenRoomIds == [Self.room, Self.other])
    }

    /// Two reads overlap, and the one that started first ends last.
    @Test
    func aSlowReadDoesNotBringOlderEventsBack() async {
        let mac = Device(.mac, server), phone = Device(.iphone, server)
        let (hold, release) = AsyncStream<Void>.makeStream()
        mac.client.hold = hold
        let slow = Task { await mac.model.read() }
        while mac.client.hold != nil { await Task.yield() }

        #expect(await phone.model.archive(roomIds: [Self.room]).value)
        await mac.sync()
        #expect(mac.placement == .archived)
        release.finish()
        #expect(await slow.value)
        #expect(mac.placement == .archived)
    }

    // MARK: First launch

    /// The event of today's Mac app, with no stamps: the same chats show and
    /// no device writes.
    @Test
    func theFirstLaunchShowsTheSameChatsAndWritesNothing() async throws {
        let newest = server.latest(inRoom: Self.room, minutesAgo: 600)
        var today = InboxStateDocument()
        today.archive([Self.room], at: newest.addingTimeInterval(60))
        today.snooze([Self.other], until: .now.addingTimeInterval(3600), at: .now)
        today.remind([Self.room], at: .now.addingTimeInterval(3600), setAt: .now)
        #expect(today.stamps.isEmpty)
        server.events[InboxStateDocument.eventType] = try today.jsonString()

        let devices = DeviceKind.allCases.map { Device($0, server) }
        for _ in 0 ..< 3 {
            for device in devices {
                await device.sync()
                #expect(device.model.document.rooms == today.rooms)
            }
        }
        await devices[0].model.resolveDue(now: .now)
        #expect(server.writes.isEmpty)
    }

    // MARK: What the user saw

    /// The phone opens with an old list: the message came an hour ago, and
    /// this device does not have it yet. The user archives the chat.
    @Test
    func aMessageThatTheDeviceDidNotShowBringsTheChatBack() async {
        server.latest(inRoom: Self.room, minutesAgo: 120)
        let mac = Device(.mac, server)
        await mac.sync()
        server.latest(inRoom: Self.room, minutesAgo: 60)
        #expect(await mac.model.archive(roomIds: [Self.room]).value)
        #expect(mac.placement == .archived)
        await mac.sync()
        #expect(mac.placement == .inbox)
    }

    /// Archive All Read: the newest message of one chat says nothing about
    /// another chat.
    @Test
    func eachRoomHasItsOwnArchiveTime() async {
        server.latest(inRoom: Self.room, minutesAgo: 120)
        server.latest(inRoom: Self.other, minutesAgo: 1)
        let mac = Device(.mac, server)
        await mac.sync()
        #expect(await mac.model.archive(roomIds: [Self.room, Self.other]).value)
        server.latest(inRoom: Self.room, minutesAgo: 60)
        await mac.sync()
        #expect(mac.model.hiddenRoomIds == [Self.other])
    }

    // MARK: The number of writes

    /// A message ends an archive and a snooze, and every device applies the
    /// rule before it sees the write of another one. Each writes one time.
    @Test(arguments: [2, 3])
    func theActivityRuleWritesOneTimeOnEachDevice(count: Int) async {
        server.latest(inRoom: Self.room, minutesAgo: 120)
        server.latest(inRoom: Self.other, minutesAgo: 120)
        let devices = DeviceKind.allCases.prefix(count).map { Device($0, server) }
        for device in devices { await device.sync() }
        #expect(await devices[0].model.archive(roomIds: [Self.room]).value)
        #expect(await devices[1].model.snooze(roomIds: [Self.other], until: .distantFuture).value)
        for device in devices { await device.sync() }
        server.writes = []

        server.latest(inRoom: Self.room, minutesAgo: 1)
        server.latest(inRoom: Self.other, minutesAgo: 1)
        // Every device reads the old events and the new message.
        for device in devices { device.client.sync() }
        for device in devices { await device.model.refresh() }
        #expect(server.writes.count == count)
        for _ in 0 ..< 5 {
            for device in devices { await device.sync() }
        }
        #expect(server.writes.count == count)
        for device in devices {
            #expect(device.model.hiddenRoomIds.isEmpty)
        }
    }

    /// The same for a due time. A cleanup is never a write of its own.
    @Test(arguments: [2, 3])
    func aDueTimeWritesOneTimeOnEachDevice(count: Int) async {
        let devices = DeviceKind.allCases.prefix(count).map { Device($0, server) }
        #expect(await devices[0].model.snooze(roomIds: [Self.room], until: .now.addingTimeInterval(60)).value)
        for device in devices { await device.sync() }
        server.writes = []
        let later = Date.now.addingTimeInterval(120)
        for device in devices { await device.model.resolveDue(now: later) }
        for _ in 0 ..< 5 {
            for device in devices {
                await device.sync()
                await device.model.resolveDue(now: later)
            }
        }
        #expect(server.writes.count == count)
        #expect(devices.allSatisfy { $0.placement == .inbox })
    }

    /// Each user action is one write, and the devices agree after it.
    @Test(arguments: [2, 3])
    func eachActionIsOneWrite(count: Int) async {
        let devices = DeviceKind.allCases.prefix(count).map { Device($0, server) }
        for round in 0 ..< 12 {
            let device = devices[round % count]
            let action = round.isMultiple(of: 2)
                ? await device.model.archive(roomIds: [Self.room])
                : device.model.unarchive(roomIds: [Self.room])
            #expect(await action.value)
            for device in devices { await device.sync() }
            #expect(devices.allSatisfy { $0.placement == (round.isMultiple(of: 2) ? .archived : .inbox) })
            #expect(server.writes.count == round + 1)
        }
    }

    /// A snooze that another device set again before this one saw it stays.
    @Test
    func aDueTimeKeepsANewerSnoozeThatItDidNotSee() async {
        let mac = Device(.mac, server), phone = Device(.iphone, server)
        #expect(await mac.model.snooze(roomIds: [Self.room], until: .now.addingTimeInterval(60)).value)
        await mac.sync()
        await phone.sync()
        let tomorrow = Date.now.addingTimeInterval(86400)
        #expect(await phone.model.snooze(roomIds: [Self.room], until: tomorrow).value)
        await mac.model.resolveDue(now: .now.addingTimeInterval(120))
        #expect(mac.placement == .inbox)
        await mac.sync()
        await phone.sync()
        #expect(mac.placement == .snoozed)
        #expect(phone.placement == .snoozed)
    }

    /// Undo after the other device saw the archive.
    @Test
    func undoPutsTheChatBackOnEveryDevice() async {
        let mac = Device(.mac, server), phone = Device(.iphone, server)
        let before = phone.model.states(of: [Self.room])
        #expect(await phone.model.archive(roomIds: [Self.room]).value)
        await mac.sync()
        #expect(mac.placement == .archived)
        #expect(await phone.model.restore(before).value)
        await mac.sync()
        #expect(mac.placement == .inbox)
        #expect(phone.placement == .inbox)
    }
}

extension InboxStateDevicesTests {
    @MainActor
    private struct Device {
        let client: FakeDeviceClient
        let model: InboxStateModel

        init(_ kind: DeviceKind, _ server: FakeServer) {
            client = FakeDeviceClient(server)
            model = InboxStateModel(client: client, device: kind) { MergedChatDocument() }
        }

        var placement: InboxPlacement {
            model.placement(of: room)
        }

        /// One sync response, and what the app does after it.
        func sync() async {
            client.sync()
            await model.refresh()
        }
    }
}

// MARK: The end of an old entry

/// What ends an entry with no action of the user.
enum InboxAutomaticEnd: CaseIterable {
    case reminderIsDue, snoozeIsDue, messageEndsArchive, messageEndsSnooze, messageDropsReminder

    var isDue: Bool {
        self == .reminderIsDue || self == .snoozeIsDue
    }

    /// The state with its start at `start`.
    func start(_ roomId: String, at start: Date, in document: inout InboxStateDocument) {
        let (past, future) = (Date.now.addingTimeInterval(-5), Date.now.addingTimeInterval(86400))
        switch self {
        case .reminderIsDue: document.remind([roomId], at: past, setAt: start)
        case .snoozeIsDue: document.snooze([roomId], until: past, at: start)
        case .messageEndsArchive: document.archive([roomId], at: start)
        case .messageEndsSnooze: document.snooze([roomId], until: future, at: start)
        case .messageDropsReminder: document.remind([roomId], at: future, setAt: start)
        }
    }
}

extension InboxStateDevicesTests {
    /// The removal has the stamp of the entry + 1 ms, so it is as old as the
    /// entry from the start. It must hold before the echo, on the server,
    /// after a relaunch, and on the other device.
    @Test(arguments: InboxAutomaticEnd.allCases, [1.0, 29, 30, 31, 40, 365])
    func anOldEntryEndsOneTime(end: InboxAutomaticEnd, days: Double) async throws {
        for owner in [DeviceKind.mac, .iphone] {
            let server = FakeServer()
            var document = InboxStateDocument()
            end.start(Self.room, at: .now.addingTimeInterval(-days * 86400), in: &document)
            server.events[InboxStateDocument.eventType(of: owner)] = try document.jsonString()
            let mac = Device(.mac, server), phone = Device(.iphone, server)
            await phone.sync()
            await mac.sync()
            #expect(!mac.model.document.rooms.isEmpty)
            var notes = 0
            mac.model.dueNotify = { _, _, _ in notes += 1 }
            if !end.isDue {
                server.latest(inRoom: Self.room, minutesAgo: 1)
                mac.client.sync()
            }

            // No echo yet: the store still has the old entry.
            for _ in 0 ..< 5 {
                await mac.model.refresh()
                await mac.model.resolveDue(now: .now)
                #expect(mac.model.document.rooms.isEmpty)
            }
            #expect(server.writes == [InboxStateDocument.eventType(of: .mac)])
            #expect(notes == (end.isDue ? 1 : 0))
            #expect(server.unreadMarks == (end.isDue ? [Self.room] : []))

            // The next write before the echo does not bring it back.
            #expect(await mac.model.archive(roomIds: [Self.other]).value)
            let relaunched = Device(.mac, server)
            for device in [mac, phone, relaunched] {
                await device.sync()
                await device.model.resolveDue(now: .now)
                #expect(Set(device.model.document.rooms.keys) == [Self.other])
            }
            #expect(notes == (end.isDue ? 1 : 0))
            #expect(server.writes.count == 2)
        }
    }
}

private final class FakeServer: @unchecked Sendable {
    var events: [String: String] = [:]
    var latest: [String: Date] = [:]
    /// The event types, in the order of the writes.
    var writes: [String] = []
    /// The rooms that a device marked as unread.
    var unreadMarks: [String] = []

    /// The newest message of the room, from another person.
    @discardableResult
    func latest(inRoom roomId: String, minutesAgo: Double) -> Date {
        let date = Date.now.addingTimeInterval(-minutesAgo * 60)
        latest[roomId] = date
        return date
    }
}

/// One device's SDK client. Its reads return the local store.
private final class FakeDeviceClient: Client, @unchecked Sendable {
    struct NoNetwork: Error {}

    nonisolated(unsafe) var server: FakeServer!
    nonisolated(unsafe) var isOffline = false
    /// The next read of the iPad's event, the last of the three, waits for
    /// it. The events of the read are then older than the store.
    nonisolated(unsafe) var hold: AsyncStream<Void>?
    private nonisolated(unsafe) var events: [String: String] = [:]
    private nonisolated(unsafe) var latest: [String: Date] = [:]

    convenience init(_ server: FakeServer) {
        self.init(noHandle: .init())
        self.server = server
    }

    func sync() {
        events = server.events
        latest = server.latest
    }

    @MainActor
    override func accountData(eventType: String) async throws -> String? {
        let event = events[eventType]
        if let hold, eventType == InboxStateDocument.eventType(of: .ipad) {
            self.hold = nil
            for await _ in hold {}
        }
        return event
    }

    @MainActor
    override func setAccountData(eventType: String, content: String) async throws {
        guard !isOffline else { throw NoNetwork() }
        server.events[eventType] = content
        server.writes.append(eventType)
    }

    override func getRoom(roomId: String) throws -> MatrixRustSDK.Room? {
        let room = FakeLatestEventRoom(noHandle: .init())
        room.latest = latest[roomId]
        room.markUnread = { [server] in server?.unreadMarks.append(roomId) }
        return room
    }
}

private final class FakeLatestEventRoom: MatrixRustSDK.Room, @unchecked Sendable {
    nonisolated(unsafe) var latest: Date?
    nonisolated(unsafe) var markUnread: () -> Void = {}

    override func latestEvent() async -> LatestEventValue {
        guard let latest else { return .none }
        return .remoteInvite(timestamp: UInt64(latest.timeIntervalSince1970 * 1000), inviter: nil, inviterProfile: .unavailable)
    }

    override func displayName() -> String? {
        nil
    }

    override func setUnreadFlag(newValue: Bool) async throws {
        if newValue { markUnread() }
    }
}
