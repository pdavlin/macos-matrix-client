@testable import Core
import Foundation
@testable import Models
import Testing

/// MATRIX-306: a chat that comes back to the Inbox on the phone while the Mac
/// app does not run, and the changes of the user on the phone.
@MainActor
struct InboxReturnRuleTests {
    private static let room = "!a:example.org"
    private static let other = "!b:example.org"

    private let server = InboxFakeServer()

    /// A phone that archived the room after its newest message.
    private func phoneWithArchive() async -> InboxFakeDevice {
        server.latest(inRoom: Self.room, minutesAgo: 60)
        let phone = InboxFakeDevice(.iphone, server)
        await phone.sync()
        #expect(await phone.model.archive(roomIds: [Self.room]).value)
        await phone.sync()
        #expect(phone.placement(of: Self.room) == .archived)
        return phone
    }

    /// The phone's event on the server, without the events of the others.
    private var phoneEvent: InboxStateDocument {
        InboxStateDocument.read(server.events[InboxStateDocument.eventType(of: .iphone)]).document
    }

    // MARK: A message

    @Test(arguments: [DeviceKind.iphone, .ipad])
    func aMessageBringsTheChatBackWithTheMacOff(device: DeviceKind) async {
        let mac = InboxFakeDevice(.mac, server), phone = InboxFakeDevice(device, server)
        #expect(await mac.model.archive(roomIds: [Self.room]).value)
        #expect(await mac.model.snooze(roomIds: [Self.other], until: .distantFuture).value)
        await phone.sync()
        #expect(phone.model.hiddenRoomIds == [Self.room, Self.other])

        server.latest(inRoom: Self.room, minutesAgo: -1)
        server.latest(inRoom: Self.other, minutesAgo: -1)
        await phone.sync()
        #expect(phone.model.hiddenRoomIds.isEmpty)
        #expect(server.writes.last == InboxStateDocument.eventType(of: device))

        // The Mac starts, and has the chats in its Inbox.
        await mac.model.read()
        mac.client.sync()
        await mac.model.read()
        #expect(mac.model.hiddenRoomIds.isEmpty)
    }

    /// The store has only the newest event of a room. The chat must not go
    /// away again when the user answers.
    @Test
    func aFailedReturnStaysOnTheScreenAndIsTriedAgain() async {
        let phone = await phoneWithArchive()
        server.latest(inRoom: Self.room, minutesAgo: 1)
        phone.client.isOffline = true
        await phone.sync()
        #expect(phone.placement(of: Self.room) == .inbox)
        #expect(phoneEvent.placement(of: Self.room) == .archived)

        server.latest(inRoom: Self.room, minutesAgo: 0, isOwn: true)
        await phone.sync()
        #expect(phone.placement(of: Self.room) == .inbox)

        phone.client.isOffline = false
        await phone.sync()
        #expect(phoneEvent.placement(of: Self.room) == .inbox)
        #expect(phone.placement(of: Self.room) == .inbox)
        let writes = server.writes.count
        await phone.sync()
        #expect(server.writes.count == writes)
    }

    @Test
    func anOwnMessageBringsNothingBack() async {
        let phone = await phoneWithArchive()
        server.latest(inRoom: Self.room, minutesAgo: 1, isOwn: true)
        await phone.sync()
        #expect(phone.placement(of: Self.room) == .archived)
    }

    /// The Mac archives the chat again after the message, before the phone
    /// could write its return.
    @Test
    func aNewerArchiveOfTheMacStays() async {
        let phone = await phoneWithArchive()
        let mac = InboxFakeDevice(.mac, server)
        server.latest(inRoom: Self.room, minutesAgo: 1)
        phone.client.isOffline = true
        await phone.sync()
        #expect(phone.placement(of: Self.room) == .inbox)
        await mac.sync()
        #expect(await mac.model.archive(roomIds: [Self.room]).value)
        phone.client.isOffline = false
        await phone.sync()
        #expect(phone.placement(of: Self.room) == .archived)
        await mac.sync()
        #expect(mac.placement(of: Self.room) == .archived)
    }

    @Test
    func aMessageInOneRoomBringsTheMergedChatBack() async {
        let merge = MergedChat(id: "m", name: "Alice", rooms: [Self.room, Self.other])
        let phone = InboxFakeDevice(.iphone, server, merges: MergedChatDocument(merges: [merge]))
        #expect(await phone.model.archive(roomIds: [Self.room]).value)
        await phone.sync()
        #expect(phone.model.hiddenRoomIds == [Self.room, Self.other])
        server.latest(inRoom: Self.other, minutesAgo: -1)
        phone.client.isOffline = true
        await phone.sync()
        #expect(phone.model.hiddenRoomIds.isEmpty)
        phone.client.isOffline = false
        await phone.sync()
        #expect(phoneEvent.rooms.isEmpty)
    }

    // MARK: A change of the user

    /// The chat leaves the list before the server answers, and comes back
    /// when the server refuses.
    @Test(.timeLimit(.minutes(5)), arguments: [true, false])
    func anArchiveShowsAtOnceOnThePhone(works: Bool) async throws {
        let phone = InboxFakeDevice(.iphone, server)
        await phone.sync()
        let (silence, endSilence) = AsyncStream<Void>.makeStream()
        phone.client.silence = silence
        phone.client.isOffline = !works
        let end = Task { await phone.model.perform(.archive, roomIds: [Self.room], name: "Alice") }
        while phone.placement(of: Self.room) == .inbox {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(phone.placement(of: Self.room) == .archived)
        #expect(server.writes.isEmpty)
        // The app reads the store again. The chat stays away.
        await phone.sync()
        #expect(phone.placement(of: Self.room) == .archived)

        endSilence.finish()
        let note = await end.value
        #expect(note?.message == (works ? "Archived Alice" : "Could not archive Alice"))
        #expect((note?.undo != nil) == works)
        #expect(phone.placement(of: Self.room) == (works ? .archived : .inbox))
    }

    /// Undo of an archive changes the archive only. The Mac set the reminder
    /// after the archive, and the phone did or did not see it.
    @Test(arguments: [true, false])
    func undoKeepsAReminderFromAnotherDevice(hasSynced: Bool) async {
        let mac = InboxFakeDevice(.mac, server), phone = InboxFakeDevice(.iphone, server)
        await phone.sync()
        let note = await phone.model.perform(.archive, roomIds: [Self.room], name: "Alice")
        guard let undo = note?.undo else { Issue.record("no Undo"); return }
        await mac.sync()
        #expect(await mac.model.remind(roomIds: [Self.room], at: .distantFuture).value)
        if hasSynced { await phone.sync() }
        #expect(await phone.model.undo(undo) == nil)
        await mac.sync()
        #expect(mac.placement(of: Self.room) == .inbox)
        #expect(mac.model.remindAt(of: Self.room) != nil)

        // The other way: Undo of a reminder keeps the archive.
        let reminder = await mac.model.perform(.remind(at: .distantFuture), roomIds: [Self.room], name: "Alice")
        #expect(await mac.model.archive(roomIds: [Self.room]).value)
        guard let undo = reminder?.undo else { Issue.record("no Undo"); return }
        #expect(await mac.model.undo(undo) == nil)
        #expect(mac.placement(of: Self.room) == .archived)
    }

    /// The app reads the newest events of a room for Archive and Snooze, and
    /// not for Unarchive and Wake. The last tap still wins.
    @Test(arguments: [DeviceKind.mac, .iphone])
    func fastActionsKeepTheirOrder(device: DeviceKind) async {
        let model = InboxFakeDevice(device, server).model
        func run(_ actions: [InboxMenuAction]) async -> InboxPlacement {
            let tasks = actions.map { action in
                Task { await model.perform(action, roomIds: [Self.room], name: "Alice") }
            }
            for task in tasks {
                _ = await task.value
            }
            return model.placement(of: Self.room)
        }
        #expect(await run([.archive, .unarchive]) == .inbox)
        #expect(await run([.snooze(until: .distantFuture), .unsnooze]) == .inbox)
        #expect(await run([.archive, .unarchive, .archive]) == .archived)
        #expect(await run([.snooze(until: .distantFuture), .unsnooze, .archive]) == .archived)
    }

    /// The Mac shows a change when the server has it, as before.
    @Test
    func aChangeShowsOnTheMacWhenTheServerHasIt() async {
        let mac = InboxFakeDevice(.mac, server)
        let (silence, endSilence) = AsyncStream<Void>.makeStream()
        mac.client.silence = silence
        let write = mac.model.archive(roomIds: [Self.room])
        for _ in 0 ..< 50 { await Task.yield() }
        #expect(mac.placement(of: Self.room) == .inbox)
        endSilence.finish()
        #expect(await write.value)
        #expect(mac.placement(of: Self.room) == .archived)
    }

    /// The newest message was deleted. It must not end the archive that the
    /// user makes after that.
    @Test
    func aDeletedMessageDoesNotEndALaterArchive() async {
        let phone = await phoneWithArchive()
        server.latest(inRoom: Self.room, minutesAgo: 1)
        phone.client.isOffline = true
        await phone.sync()
        #expect(phone.placement(of: Self.room) == .inbox)
        server.latest(inRoom: Self.room, minutesAgo: 60)
        phone.client.isOffline = false
        phone.client.sync()
        #expect(await phone.model.archive(roomIds: [Self.room]).value)
        await phone.sync()
        #expect(phone.placement(of: Self.room) == .archived)
    }

    @Test
    func eachActionHasItsNote() async {
        let phone = InboxFakeDevice(.iphone, server)
        func message(_ action: InboxMenuAction) async -> String? {
            await phone.model.perform(action, roomIds: [Self.room], name: "Alice")?.message
        }
        let later = Date.now.addingTimeInterval(3600)
        let when = InboxTimeText.when(later, now: .now)
        #expect(await message(.archive) == "Archived Alice")
        #expect(await message(.unarchive) == nil)
        #expect(await message(.snooze(until: later)) == "Snoozed Alice until \(when)")
        #expect(await message(.unsnooze) == nil)
        #expect(phone.model.document.rooms.isEmpty)
        #expect(await phone.model.archiveRead(roomIds: [Self.room, Self.other], count: 2)?.undo?.states.count == 2)

        phone.client.isOffline = true
        #expect(await message(.unarchive) == "Could not unarchive Alice")
        #expect(await message(.snooze(until: later)) == "Could not snooze Alice")
        let undo = InboxUndo(part: .placement, states: [Self.room: InboxRoomState()])
        #expect(await phone.model.undo(undo)?.message == "Could not undo the change")
    }

    // MARK: Events that this build cannot write

    /// The Mac has a newer version of the app. The phone tells why, and a
    /// message still brings the chat back there.
    @Test
    func aNewerEventStopsTheWritesAndSaysWhy() async {
        let phone = await phoneWithArchive()
        server.events[InboxStateDocument.eventType(of: .mac)] = #"{"rooms":{},"version":2}"#
        server.latest(inRoom: Self.room, minutesAgo: 1)
        let writes = server.writes.count
        await phone.sync()
        #expect(phone.placement(of: Self.room) == .inbox)

        let note = await phone.model.perform(.archive, roomIds: [Self.other], name: "Alice")
        #expect(note?.message == "Could not archive Alice. Your Mac has a newer version of Round. Update Round on this iPhone.")
        #expect(note?.undo == nil)
        #expect(phone.placement(of: Self.other) == .inbox)
        #expect(server.writes.count == writes)
    }

    // MARK: Sync between the reads of one pass

    /// The removal of the phone is old and looks like the only entry. The
    /// Mac's event comes while the phone reads, and it has the archive.
    @Test
    func anEventThatComesBetweenTheReadsCounts() async throws {
        let phone = try phoneWithOldRemoval()
        var passes = 0
        phone.client.betweenReads = { [server] in
            passes += 1
            guard passes == 1 else { return }
            server.events[InboxStateDocument.eventType] = Self.oldArchive
            phone.client.sync()
        }
        #expect(await phone.model.archive(roomIds: [Self.other]).value)
        #expect(passes == 3)
        await phone.sync()
        #expect(phone.model.hiddenRoomIds == [Self.other])
    }

    /// The store changes in each pass. The write still works, and drops
    /// nothing.
    @Test
    func aStoreThatDoesNotStopToChangeCleansNothingUp() async throws {
        let phone = try phoneWithOldRemoval()
        var passes = 0
        phone.client.betweenReads = { [server] in
            passes += 1
            server.events[InboxStateDocument.eventType(of: .ipad)] = #"{"rooms":{"!c":{"archived_at":\#(passes)}},"version":1}"#
            phone.client.sync()
        }
        #expect(await phone.model.archive(roomIds: [Self.other]).value)
        #expect(passes == 5)
        #expect(phoneEvent.stamps[Self.room] != nil)

        // The next write, with a store that does not change, cleans up.
        phone.client.betweenReads = nil
        await phone.sync()
        #expect(await phone.model.unarchive(roomIds: [Self.other]).value)
        #expect(phoneEvent.stamps[Self.room] == nil)
    }

    private static let oldArchive = #"{"rooms":{"!a:example.org":{"archived_at":1000}},"stamps":{},"version":1}"#

    private func phoneWithOldRemoval() throws -> InboxFakeDevice {
        server.events[InboxStateDocument.eventType(of: .iphone)]
            = #"{"rooms":{},"stamps":{"!a:example.org":{"placement":1001}},"version":1}"#
        let phone = InboxFakeDevice(.iphone, server)
        phone.client.sync()
        return phone
    }
}
