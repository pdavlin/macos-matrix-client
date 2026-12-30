@testable import Core
import Foundation
import MatrixRustSDK
@testable import Models
import Testing

/// The chats after the app was closed: the server sends the last events of
/// each one (`RoomListEvents`, MATRIX-316). So an archived chat comes back
/// when something follows the new message, the unread count is correct up to
/// about 20, and the Mac gives one notification for each chat. With a local
/// Synapse and throwaway users (`LocalServer`), never with an account of a
/// person.
@MainActor
@Suite(.enabled(if: LocalServer.url != nil), .serialized)
struct MissingEventsLocalTests {
    /// What follows the new message while the app is closed.
    enum Follower: String, CaseIterable {
        case nothing, reaction, topic, name
        /// Not a message, and encrypted in an encrypted room. The SDK never
        /// encrypts a reaction, but a bridge can.
        case custom
    }

    @Test(.timeLimit(.minutes(5)), arguments: [DeviceKind.mac, .iphone], [false, true])
    func anArchivedChatComesBack(on kind: DeviceKind, encrypted: Bool) async throws {
        let (me, other) = try await (LocalUser.register("me"), LocalUser.register("other"))
        // The sender has an SDK client: only the SDK can encrypt.
        let sender = try await LocalDevice(other)
        var closed = try await LocalDevice(me, kind)
        try await sender.start()
        try await closed.start()

        var rooms: [Follower: String] = [:]
        for follower in Follower.allCases {
            let room = try await other.room(follower.rawValue, with: me, encrypted: encrypted)
            rooms[follower] = room
            #expect(await sender.waits { (try? $0.client.getRoom(roomId: room)) != nil })
            try await sender.text("old", in: room)
            #expect(try await closed.waits { try await $0.lastText(of: room) == "old" })
        }
        await closed.archive(Array(rooms.values))
        await closed.stop()

        for (follower, room) in rooms {
            let event = try await sender.text("new", in: room)
            switch follower {
            case .nothing: break
            case .reaction: try await other.react("a", to: event, in: room)
            case .topic: try await other.setTopic("topic", in: room)
            case .name: try await other.rename(to: "New name", in: room)
            case .custom: try await sender.send("io.davlin.test", #"{"key":"a"}"#, in: room)
            }
        }

        closed = try await LocalDevice(me, kind, after: closed)
        _ = await closed.model.read()
        #expect(closed.model.roomIds(in: .archived) == Set(rooms.values))
        try await closed.start()
        for (follower, room) in rooms {
            #expect(try await closed.waits { try await $0.lastText(of: room) == "new" }, "\(follower)")
            #expect(await closed.waits { $0.model.placement(of: room) == .inbox }, "\(follower)")
        }
        await closed.end()
        await sender.end()
    }

    /// The phone, with the Mac off: each way that sync starts or starts again.
    @Test(.timeLimit(.minutes(5)))
    func anArchivedChatComesBackAtEachStart() async throws {
        let (me, other) = try await (LocalUser.register("me"), LocalUser.register("other"))
        let room = try await other.room("room", with: me)
        try await other.text("old", in: room)
        var phone = try await LocalDevice(me, .iphone)
        try await phone.start()
        #expect(try await phone.waits { try await $0.lastText(of: room) == "old" })

        func archiveAndMiss(_ text: String) async throws {
            await phone.archive([room])
            await phone.pause()
            let event = try await other.text(text, in: room)
            try await other.react("a", to: event, in: room)
        }
        func expectBack(_ text: String) async throws {
            #expect(await phone.waits { $0.model.placement(of: room) == .inbox }, "\(text)")
            #expect(try await phone.lastText(of: room) == text)
        }

        try await archiveAndMiss("foreground")
        await phone.resume()
        try await expectBack("foreground")

        // The builds before MATRIX-316 asked for one event. They left a gap in
        // the store, and the first start of this build gets the events.
        await phone.stop()
        phone = try await LocalDevice(me, .iphone, after: phone)
        try await phone.start(limit: 1)
        try await archiveAndMiss("after the update")
        await phone.resume()
        try await Task.sleep(for: .seconds(1))
        #expect(phone.model.placement(of: room) == .archived)
        await phone.stop()
        phone = try await LocalDevice(me, .iphone, after: phone)
        try await phone.start()
        try await expectBack("after the update")

        // The Mac archives while the phone is closed. The phone learns it from
        // the answer that has the new events.
        await phone.pause()
        let mac = try await LocalDevice(me)
        try await mac.start()
        #expect(try await mac.waits { try await $0.lastText(of: room) == "after the update" })
        await mac.archive([room])
        await mac.end()
        let event = try await other.text("from the Mac", in: room)
        try await other.react("a", to: event, in: room)
        await phone.resume()
        #expect(try await phone.waits { try await $0.lastText(of: room) == "from the Mac" })
        #expect(await phone.waits { $0.model.placement(of: room) == .inbox })
        await phone.end()
    }

    /// An answer has many messages of a chat, and after the update also old
    /// ones. The SDK reports each of them to the Mac (MATRIX-317).
    @Test(.timeLimit(.minutes(5)), arguments: [false, true])
    func eachChatWithNewsGivesOneNotification(encrypted: Bool) async throws {
        let (me, other) = try await (LocalUser.register("me"), LocalUser.register("other"))
        let sender = try await LocalDevice(other)
        var mac = try await LocalDevice(me)
        try await sender.start()
        try await mac.start(limit: 1)
        let names = ["archived", "inbox", "read", "old unread", "own last", "seen", "seen, reaction", "answered"]
        var rooms: [String: String] = [:]
        for name in names {
            let room = try await other.room(name, with: me, encrypted: encrypted)
            rooms[name] = room
            #expect(await sender.waits { (try? $0.client.getRoom(roomId: room)) != nil })
            for number in 1 ... 5 {
                try await sender.text("old \(number)", in: room)
            }
            #expect(try await mac.waits { try await $0.lastText(of: room) == "old 5" })
            if name == "own last" {
                try await me.text("own", in: room)
                #expect(try await mac.waits { try await $0.lastText(of: room) == "own" })
            } else if name != "old unread" {
                await mac.markAsRead(room)
            }
        }
        func room(_ name: String) throws -> String {
            try #require(rooms[name])
        }
        try await mac.archive([room("archived"), room("read")])
        await mac.stop()
        for name in ["archived", "inbox"] {
            for number in 1 ... 45 {
                try await sender.text("new \(number)", in: room(name))
            }
        }
        let seen = try await sender.text("seen", in: room("seen"))
        try await me.read(seen, in: room("seen"))
        let event = try await sender.text("seen", in: room("seen, reaction"))
        try await me.read(other.react("a", to: event, in: room("seen, reaction")), in: room("seen, reaction"))
        try await sender.text("seen", in: room("answered"))
        try await me.text("answer", in: room("answered"))

        // The first start with this limit: the server sends all rooms again.
        mac = try await LocalDevice(me, after: mac)
        try await mac.start()
        #expect(await mac.waits { $0.shown.count >= 2 })
        try await Task.sleep(for: .seconds(3))
        #expect(try mac.shown.sorted() == [room("archived"), room("inbox")].map { "\($0) new 45" }.sorted())
        for number in 1 ... 3 {
            for name in ["archived", "inbox", "own last"] {
                try await sender.text("live \(number)", in: room(name))
            }
        }
        #expect(await mac.waits { $0.shown.count == 11 }, "\(mac.shown)")

        // A short network loss: one answer has all the messages.
        await mac.pause()
        for number in 1 ... 10 {
            try await sender.text("later \(number)", in: room("inbox"))
        }
        await mac.resume()
        let last = try "\(room("inbox")) later 10"
        #expect(await mac.waits { $0.shown.last == last })
        #expect(mac.shown.count == 12)
        await mac.stop()

        mac = try await LocalDevice(me, after: mac)
        try await mac.start()
        #expect(await mac.waits { $0.hasRun })
        try await Task.sleep(for: .seconds(2))
        #expect(mac.shown.isEmpty)
        await mac.end()
        await sender.end()
    }
}

/// The first launch with no remembered messages (MATRIX-317).
extension MissingEventsLocalTests {
    @Test(.timeLimit(.minutes(5)), arguments: [false, true])
    func theFirstStartIsSilentForOldMessages(signIn: Bool) async throws {
        let (me, other) = try await (LocalUser.register("me"), LocalUser.register("other"))
        var mac = try await LocalDevice(me)
        try await mac.start(limit: 1)
        var rooms: [String] = []
        for number in 0 ..< 6 {
            let room = try await other.room("\(number)", with: me)
            rooms.append(room)
            for number in 1 ... 5 {
                try await other.text("old \(number)", in: room)
            }
            #expect(try await mac.waits { try await $0.lastText(of: room) == "old 5" })
        }
        // No message: the app remembers nothing for it after the first start.
        try await rooms.append(other.room("empty", with: me))
        await mac.stop()

        // Interrupted at once. No wait for an answer.
        mac = signIn ? try await LocalDevice(me) : try await LocalDevice(me, after: mac, forgetsMessages: true)
        try await mac.start()
        await mac.stop()
        #expect(mac.shown.isEmpty)
        try await other.text("while closed", in: rooms[0])

        mac = try await LocalDevice(me, after: mac)
        try await mac.start()
        try await other.text("live", in: rooms[1])
        try await other.text("live", in: rooms[6])
        let expected = ["\(rooms[0]) while closed", "\(rooms[1]) live", "\(rooms[6]) live"]
        #expect(await mac.waits { Set($0.shown).isSuperset(of: expected) }, "\(mac.shown)")
        for room in rooms {
            #expect(try await mac.waits { try await $0.unread(in: room) > 0 })
        }
        try await Task.sleep(for: .seconds(1))
        #expect(mac.shown.sorted() == expected.sorted())
        await mac.end()
    }
}

/// The unread number of a chat after the app was closed (MATRIX-316).
extension MissingEventsLocalTests {
    /// The SDK counts the unread messages from the events that it has.
    @Test(.timeLimit(.minutes(5)), arguments: [DeviceKind.mac, .iphone], [false, true])
    func theUnreadCountsAfterTheAppWasClosed(on kind: DeviceKind, encrypted: Bool) async throws {
        let (me, other) = try await (LocalUser.register("me"), LocalUser.register("other"))
        let sender = try await LocalDevice(other)
        var closed = try await LocalDevice(me, kind)
        try await sender.start()
        try await closed.start()
        let expected = [10, 30, 100].flatMap { [(news: $0, reaction: true), (news: $0, reaction: false)] }
        var rooms: [String] = []
        for (news, reaction) in expected {
            let room = try await other.room("\(news) \(reaction)", with: me, encrypted: encrypted)
            rooms.append(room)
            #expect(await sender.waits { (try? $0.client.getRoom(roomId: room)) != nil })
            try await sender.text("old", in: room)
            #expect(try await closed.waits { try await $0.lastText(of: room) == "old" })
            await closed.markAsRead(room)
        }
        await closed.stop()
        for (room, (news, reaction)) in zip(rooms, expected) {
            var last = ""
            for number in 1 ... news {
                last = try await sender.text("new \(number)", in: room)
            }
            if reaction {
                try await other.react("a", to: last, in: room)
            }
        }

        // The server sends the last 20 events, and a reaction is one of them.
        // The Mac can load the others (MATRIX-312). Never more than there are.
        func expectCounts(adding more: UInt64, _ when: String) async throws {
            for (room, (news, reaction)) in zip(rooms, expected) {
                let right = UInt64(min(news, 19)) + more ... UInt64(news) + more
                let isRight = try await closed.waits(5) { try await right.contains($0.unread(in: room)) }
                let shown = try await closed.unread(in: room)
                #expect(isRight, "\(when): \(news) \(reaction): \(shown)")
            }
        }
        closed = try await LocalDevice(me, kind, after: closed)
        try await closed.start()
        try await expectCounts(adding: 0, "start")
        await closed.stop()
        closed = try await LocalDevice(me, kind, after: closed)
        try await closed.start()
        try await expectCounts(adding: 0, "second start")
        for room in rooms {
            try await sender.text("live", in: room)
        }
        try await expectCounts(adding: 1, "live message")

        // Read: the numbers go away at once, and they stay away.
        for room in rooms {
            await closed.markAsRead(room)
            #expect(try await closed.waits(2) { try await $0.unread(in: room) == 0 })
        }
        await closed.stop()
        closed = try await LocalDevice(me, kind, after: closed)
        try await closed.start()
        #expect(await closed.waits { $0.hasRun })
        try await Task.sleep(for: .seconds(1))
        for room in rooms {
            #expect(try await closed.unread(in: room) == 0)
            try await sender.text("after", in: room)
            #expect(try await closed.waits { try await $0.unread(in: room) == 1 })
        }
        await closed.end()
        await sender.end()
    }

    /// The user reads on another device while this one is closed, marks a chat
    /// as unread, or has no network.
    @Test(.timeLimit(.minutes(5)), arguments: [DeviceKind.mac, .iphone])
    func theUnreadCountFollowsTheOtherDevice(on kind: DeviceKind) async throws {
        let (me, other) = try await (LocalUser.register("me"), LocalUser.register("other"))
        var closed = try await LocalDevice(me, kind)
        try await closed.start()
        let names = ["read to 10", "read to the end", "answered at 10", "answered at the end"]
        var rooms: [String: String] = [:]
        for name in names {
            let room = try await other.room(name, with: me)
            rooms[name] = room
            let old = try await other.text("old", in: room)
            try await me.read(old, in: room)
            #expect(try await closed.waits { try await $0.lastText(of: room) == "old" })
        }
        await closed.stop()
        for (name, room) in rooms {
            var events: [String] = []
            for number in 1 ... 15 {
                try await events.append(other.text("new \(number)", in: room))
                if name == "answered at 10", number == 10 {
                    try await me.text("answer", in: room)
                }
            }
            switch name {
            case "read to 10": try await me.read(events[9], in: room)
            case "read to the end": try await me.read(events[14], in: room)
            case "answered at the end": try await me.text("answer", in: room)
            default: break
            }
        }
        closed = try await LocalDevice(me, kind, after: closed)
        try await closed.start()
        for (name, room) in rooms {
            let count: UInt64 = name.hasSuffix("end") ? 0 : 5
            #expect(try await closed.waits(5) { try await $0.unread(in: room) == count }, "\(name)")
        }

        // By hand: the mark has no number, and a read removes it.
        let room = try #require(rooms["read to the end"])
        try await closed.client.getRoom(roomId: room)?.setUnreadFlag(newValue: true)
        #expect(try await closed.waits { try await $0.client.getRoom(roomId: room)?.roomInfo().isMarkedUnread == true })
        #expect(try await closed.unread(in: room) == 0)
        await closed.markAsRead(room)
        #expect(try await closed.waits { try await $0.client.getRoom(roomId: room)?.roomInfo().isMarkedUnread == false })
        #expect(try await closed.unread(in: room) == 0)
        await closed.end()
    }
}

extension LocalDevice {
    /// Archives the rooms, and waits until the store has it too: the next
    /// launch must not start with no archived chat.
    func archive(_ roomIds: [String]) async {
        #expect(await model.archive(roomIds: roomIds).value)
        let isStored = await waits { device in
            _ = await device.model.read()
            let archived = device.model.roomIds(in: .archived)
            let stored = await device.storedInbox()
            return roomIds.allSatisfy { archived.contains($0) && stored.contains($0) }
        }
        #expect(isStored)
    }

    /// Marks the chat as read with the step of the app's Mark as Read for
    /// one room (`MatrixClient.markAsRead(_:)`): a main receipt through a
    /// room timeline, then the marked-unread flag cleared. MATRIX-336: not
    /// `Room.markAsRead`, whose receipt is unthreaded and can be on a thread
    /// reply. Known limit: `OpenRoomTimelines` is one table for the process,
    /// so two local devices that opened the same room would share an entry.
    /// These tests open no room view, so no entry exists.
    func markAsRead(_ roomId: String) async {
        do {
            let room = try #require(try client.getRoom(roomId: roomId))
            try await MatrixClient.markAsRead(room)
        } catch {
            Issue.record(error)
        }
    }

    /// The number of the chat list row.
    func unread(in roomId: String) async throws -> UInt64 {
        let info = try await #require(try client.getRoom(roomId: roomId)).roomInfo()
        return ChatListUnread(
            numUnreadMessages: info.numUnreadMessages,
            numUnreadNotifications: info.numUnreadNotifications,
            numUnreadMentions: info.numUnreadMentions,
            isMarkedUnread: false,
            isMuted: false
        ).count
    }

    /// The store's copy of this device's own inbox event.
    private func storedInbox() async -> String {
        await (try? client.accountData(eventType: InboxStateDocument.eventType(of: kind))) ?? ""
    }
}

private extension LocalDevice {
    /// Sends with the SDK, so the event is encrypted in an encrypted room.
    /// - Returns: the event ID.
    @discardableResult
    func text(_ body: String, in room: String) async throws -> String {
        try await send("m.room.message", #"{"msgtype":"m.text","body":"\#(body)"}"#, in: room)
    }

    @discardableResult
    func send(_ type: String, _ content: String, in room: String) async throws -> String {
        let room = try #require(try client.getRoom(roomId: room))
        return try await room.sendRaw(eventType: type, content: content)
    }
}
