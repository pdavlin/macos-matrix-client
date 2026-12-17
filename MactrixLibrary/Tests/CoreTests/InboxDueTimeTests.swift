@testable import Core
import Foundation
@testable import Models
import Testing

/// MATRIX-306: the end of a snooze and a due reminder, on the phone and on a
/// Mac that slept at that time.
@MainActor
struct InboxDueTimeTests {
    private static let room = "!a:example.org"
    private static let other = "!b:example.org"

    private let server = InboxFakeServer()

    /// The phone shows the chat at the time, with no sync and no write. The
    /// Mac later resolves the snooze and notifies.
    ///
    /// The clock of the phone stops just before the end and goes on when the
    /// test says so, so a slow machine changes nothing.
    @Test(.timeLimit(.minutes(5)))
    func theEndOfASnoozeShowsTheChatAndWritesNothing() async throws {
        let mac = InboxFakeDevice(.mac, server), phone = InboxFakeDevice(.iphone, server)
        let end = Date.now.addingTimeInterval(3600)
        var time = end.addingTimeInterval(-0.1)
        phone.model.dueClock.now = { time }
        #expect(await mac.model.snooze(roomIds: [Self.room], until: end).value)
        await phone.sync()
        #expect(phone.placement(of: Self.room) == .snoozed)

        time = end.addingTimeInterval(1)
        #expect(phone.placement(of: Self.room) == .snoozed)
        while phone.placement(of: Self.room) == .snoozed {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(phone.placement(of: Self.room) == .inbox)
        await phone.sync()
        #expect(phone.placement(of: Self.room) == .inbox)
        #expect(server.writes == [InboxStateDocument.eventType(of: .mac)])

        var notes = 0
        mac.model.dueNotify = { _, _, _ in notes += 1 }
        await mac.sync()
        #expect(mac.placement(of: Self.room) == .snoozed)
        await mac.model.resolveDue(now: time)
        #expect(mac.placement(of: Self.room) == .inbox)
        #expect(notes == 1)
    }

    /// A due reminder shows an archived chat. When the user archives it
    /// again, the chat goes away and stays away. The reminder stays for the
    /// Mac, which slept at that time: it still notifies. Undo works.
    @Test(arguments: [nil, 600.0])
    func aChatWithADueReminderCanBeArchivedAgain(newestMessage minutesAgo: Double?) async {
        // With a message, the new archive has the archive time of the old one.
        let seen = minutesAgo.map { server.latest(inRoom: Self.room, minutesAgo: $0) } ?? .now.addingTimeInterval(-36000)
        var document = InboxStateDocument()
        document.archive([Self.room], at: InboxStateDocument.seenTime(latestActivity: seen, now: .now))
        document.remind([Self.room], at: .now.addingTimeInterval(-60), setAt: .now.addingTimeInterval(-7200))
        server.events[InboxStateDocument.eventType(of: .mac)] = try? document.jsonString()
        let phone = InboxFakeDevice(.iphone, server), mac = InboxFakeDevice(.mac, server)
        await phone.sync()
        #expect(phone.placement(of: Self.room) == .inbox)
        #expect(server.writes.isEmpty)

        let note = await phone.model.perform(.archive, roomIds: [Self.room], name: "Alice")
        #expect(phone.placement(of: Self.room) == .archived)
        await phone.sync()
        #expect(phone.placement(of: Self.room) == .archived)

        guard let undo = note?.undo else { Issue.record("no Undo"); return }
        #expect(await phone.model.undo(undo) == nil)
        await phone.sync()
        #expect(phone.placement(of: Self.room) == .inbox)
        #expect(await phone.model.archive(roomIds: [Self.room]).value)
        await phone.sync()

        var notes = 0
        mac.model.dueNotify = { _, _, _ in notes += 1 }
        await mac.sync()
        await mac.model.resolveDue(now: .now)
        #expect(notes == 1)
        #expect(server.unreadMarks == [Self.room])
        #expect(mac.model.stored.state(of: Self.room).remindAt == nil)
        for device in [mac, phone] {
            await device.sync()
            #expect(device.placement(of: Self.room) == .archived)
        }
    }

    /// The archive came before the due time: the reminder brings the chat
    /// back on both devices.
    @Test
    func aReminderEndsAnArchiveFromBeforeItsTime() async {
        var reminder = InboxStateDocument(), archive = InboxStateDocument()
        reminder.remind([Self.room], at: .now.addingTimeInterval(-60), setAt: .now.addingTimeInterval(-7200))
        archive.archive([Self.room], at: .now.addingTimeInterval(-7200))
        archive.markPlaced([Self.room], at: .now.addingTimeInterval(-120))
        server.events[InboxStateDocument.eventType(of: .mac)] = try? reminder.jsonString()
        server.events[InboxStateDocument.eventType(of: .iphone)] = try? archive.jsonString()
        let mac = InboxFakeDevice(.mac, server), phone = InboxFakeDevice(.iphone, server)
        await phone.sync()
        #expect(phone.placement(of: Self.room) == .inbox)
        #expect(phone.model.stored.placement(of: Self.room) == .archived)
        mac.model.dueNotify = { _, _, _ in }
        await mac.sync()
        await mac.model.resolveDue(now: .now)
        #expect(mac.placement(of: Self.room) == .inbox)
        await phone.sync()
        #expect(phone.model.stored.placement(of: Self.room) == .inbox)
    }

    /// A snooze by the user on a chat with a due reminder, and a merged chat.
    @Test(arguments: [InboxMenuAction.archive, .snooze(until: .distantFuture)])
    func aDueReminderDoesNotEndANewerActionOnAMergedChat(action: InboxMenuAction) async {
        let merges = MergedChatDocument(merges: [MergedChat(id: "m", name: "Alice", rooms: [Self.room, Self.other])])
        var document = InboxStateDocument()
        document.archive([Self.room, Self.other], at: .now.addingTimeInterval(-7200))
        document.remind([Self.room, Self.other], at: .now.addingTimeInterval(-60), setAt: .now.addingTimeInterval(-7200))
        server.events[InboxStateDocument.eventType(of: .mac)] = try? document.jsonString()
        let phone = InboxFakeDevice(.iphone, server, merges: merges), mac = InboxFakeDevice(.mac, server, merges: merges)
        await phone.sync()
        #expect(phone.model.hiddenRoomIds.isEmpty)
        #expect(await phone.model.perform(action, roomIds: [Self.room], name: "Alice")?.isFailure == false)
        var notes = 0
        mac.model.dueNotify = { _, _, _ in notes += 1 }
        await mac.sync()
        await mac.model.resolveDue(now: .now)
        #expect(notes == 1)
        for device in [mac, phone] {
            await device.sync()
            #expect(device.model.hiddenRoomIds == [Self.room, Self.other])
            #expect(device.placement(of: Self.other) == (action == .archive ? .archived : .snoozed))
        }
    }

    /// The end of a snooze shows the chat. After an archive and Undo the Mac
    /// still notifies for the end.
    @Test
    func undoKeepsTheEndOfASnoozeForTheMac() async {
        var document = InboxStateDocument()
        document.snooze([Self.room], until: .now.addingTimeInterval(-60), at: .now.addingTimeInterval(-7200))
        server.events[InboxStateDocument.eventType(of: .mac)] = try? document.jsonString()
        let phone = InboxFakeDevice(.iphone, server), mac = InboxFakeDevice(.mac, server)
        await phone.sync()
        let note = await phone.model.perform(.archive, roomIds: [Self.room], name: "Alice")
        guard let undo = note?.undo else { Issue.record("no Undo"); return }
        #expect(await phone.model.undo(undo) == nil)
        #expect(phone.placement(of: Self.room) == .inbox)
        var notes = 0
        mac.model.dueNotify = { _, _, _ in notes += 1 }
        await mac.sync()
        await mac.model.resolveDue(now: .now)
        #expect(notes == 1)
        #expect(mac.placement(of: Self.room) == .inbox)
    }
}
