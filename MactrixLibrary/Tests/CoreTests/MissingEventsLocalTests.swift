@testable import Core
import Foundation
import MatrixRustSDK
@testable import Models
import Testing

/// MATRIX-312: the SDK loads the events that a sync leaves out, so an
/// archived chat comes back when something follows the new message. With a
/// local Synapse and throwaway users (`LocalServer`), never with an account
/// of a person.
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

    @Test(.timeLimit(.minutes(5)), arguments: [false, true])
    func anArchivedChatComesBack(encrypted: Bool) async throws {
        let (me, other) = try await (LocalUser.register("me"), LocalUser.register("other"))
        // The sender has an SDK client: only the SDK can encrypt.
        let sender = try await LocalDevice(other)
        var closed = try await LocalDevice(me)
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
        #expect(await closed.model.archive(roomIds: Array(rooms.values)).value)
        // In the store too, or the next launch starts with no archived chat.
        #expect(try await closed.waits { device in
            let stored = try await device.client.accountData(eventType: InboxStateDocument.eventType(of: .mac))
            return rooms.values.allSatisfy { stored?.contains($0) == true }
        })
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

        closed = try await LocalDevice(me, after: closed)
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
