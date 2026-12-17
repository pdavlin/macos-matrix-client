@testable import Core
import Foundation
import MatrixRustSDK
@testable import Models
import Testing

/// An archived chat comes back when something follows the new message. On
/// the Mac the SDK loads the events that a sync leaves out (MATRIX-312). On
/// all devices the app asks for the events of the archived rooms at the sync
/// start (MATRIX-314). With a local Synapse and throwaway users
/// (`LocalServer`), never with an account of a person.
@MainActor
@Suite(.enabled(if: LocalServer.url != nil), .serialized)
struct MissingEventsLocalTests {
    /// What follows the new message while the app is closed. The newest
    /// event is the only one that the room list asks for.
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

        // An earlier start without the rooms left a gap in the store.
        try await archiveAndMiss("second launch")
        await phone.stop()
        phone = try await LocalDevice(me, .iphone, after: phone)
        try await phone.start(catchesUp: false)
        #expect(await phone.waits { $0.hasRun })
        try await Task.sleep(for: .seconds(1))
        #expect(phone.model.placement(of: room) == .archived)
        await phone.stop()
        phone = try await LocalDevice(me, .iphone, after: phone)
        try await phone.start()
        try await expectBack("second launch")

        // The Mac archives while the phone is closed. The phone learns it from
        // the first answer, so the events come with a later one: at the next
        // event of the account, or after the 30 seconds of the poll.
        await phone.pause()
        let mac = try await LocalDevice(me)
        try await mac.start()
        #expect(try await mac.waits { try await $0.lastText(of: room) == "second launch" })
        await mac.archive([room])
        await mac.end()
        let event = try await other.text("from the Mac", in: room)
        try await other.react("a", to: event, in: room)
        await phone.resume()
        #expect(await phone.waits { $0.model.placement(of: room) == .archived })
        #expect(await phone.waits(40) { $0.model.placement(of: room) == .inbox })
        await phone.end()
    }

    /// The count needs the events after the last read one. A sync gives the
    /// newest event only.
    @Test(.timeLimit(.minutes(5)))
    func theUnreadCountHasTheEventsThatTheSyncLeftOut() async throws {
        let (me, other) = try await (LocalUser.register("me"), LocalUser.register("other"))
        let room = try await other.room("unread", with: me)
        let read = try await other.text("old", in: room)
        try await me.call("POST", "rooms/\(room)/receipt/m.read/\(read)", [:])
        var closed = try await LocalDevice(me)
        try await closed.start()
        #expect(try await closed.waits { try await $0.lastText(of: room) == "old" })
        await closed.stop()

        var last = ""
        for number in 1 ... 45 {
            last = try await other.text("new \(number)", in: room)
        }
        try await other.react("a", to: last, in: room)

        closed = try await LocalDevice(me, after: closed)
        try await closed.start()
        #expect(try await closed.waits { try await $0.client.getRoom(roomId: room)?.roomInfo().numUnreadMessages == 45 })
        #expect(try await closed.lastText(of: room) == "new 45")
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

    /// The store's copy of this device's own inbox event.
    private func storedInbox() async -> String {
        await (try? client.accountData(eventType: InboxStateDocument.eventType(of: kind))) ?? ""
    }
}

private extension LocalDevice {
    /// Sends with the SDK, so the event is encrypted in an encrypted room.
    /// - Returns: the event ID.
    func text(_ body: String, in room: String) async throws -> String {
        try await send("m.room.message", #"{"msgtype":"m.text","body":"\#(body)"}"#, in: room)
    }

    @discardableResult
    func send(_ type: String, _ content: String, in room: String) async throws -> String {
        let room = try #require(try client.getRoom(roomId: room))
        return try await room.sendRaw(eventType: type, content: content)
    }
}
