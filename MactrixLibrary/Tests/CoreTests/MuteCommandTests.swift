@testable import Core
import Models
import Testing

/// MATRIX-272: File > Mute Chat acts on the chat the window selects when
/// the item runs, as File > Archive Chat does (MATRIX-235).
@MainActor
struct MuteCommandTests {
    /// The rooms of the tests: the muted rooms, the merged chats, and the
    /// actions that ran.
    @MainActor
    final class Rooms {
        var muted: Set<String> = []
        var merges: [String: [String]] = [:]
        var actions: [String] = []

        /// A merged chat is muted when every member is.
        func target(in windowState: WindowState) -> MuteCommand.Target? {
            guard let selection = windowState.chatSelection else { return nil }
            let roomIds: [String] = switch selection {
            case let .room(roomId): [roomId]
            case let .merged(mergedChatId): merges[mergedChatId] ?? []
            }
            guard !roomIds.isEmpty else { return nil }
            return MuteCommand.Target(roomIds: roomIds, isMuted: roomIds.allSatisfy { muted.contains($0) })
        }

        /// Mutes or unmutes every room of the chat, as
        /// `MatrixClient.setMuted(_:roomIds:)` does.
        func toggle(_ target: MuteCommand.Target) {
            for roomId in target.roomIds {
                if target.isMuted {
                    muted.remove(roomId)
                    actions.append("unmute \(roomId)")
                } else {
                    muted.insert(roomId)
                    actions.append("mute \(roomId)")
                }
            }
        }

        func command(in windowState: WindowState) -> MuteCommand? {
            MuteCommand(
                windowState: windowState,
                target: { self.target(in: $0) },
                perform: { self.toggle($0) }
            )
        }
    }

    @Test
    func theCommandActsOnTheChatSelectedWhenItRuns() throws {
        let rooms = Rooms()
        let window = WindowState()
        window.chatSelection = .room("!familyphotos")
        let command = try #require(rooms.command(in: window))

        window.chatSelection = .room("!racecar")
        // The command for #racecar is equal, so SwiftUI keeps the first one.
        #expect(rooms.command(in: window) == command)
        command.toggle()

        #expect(rooms.actions == ["mute !racecar"])
    }

    @Test
    func theTitleFollowsTheMuteState() throws {
        let rooms = Rooms()
        rooms.muted = ["!a"]
        let window = WindowState()
        window.chatSelection = .room("!a")
        let muted = try #require(rooms.command(in: window))
        #expect(muted.isMuted)

        muted.toggle()
        let unmuted = try #require(rooms.command(in: window))
        #expect(!unmuted.isMuted)
        #expect(muted != unmuted)
        #expect(rooms.actions == ["unmute !a"])
    }

    /// A merged chat with one muted member is not muted: Mute Chat mutes
    /// every member.
    @Test
    func aMergedChatMutesEveryMember() throws {
        let rooms = Rooms()
        rooms.merges = ["m1": ["!slack", "!signal"]]
        rooms.muted = ["!slack"]
        let window = WindowState()
        window.chatSelection = .merged("m1")
        let command = try #require(rooms.command(in: window))
        #expect(!command.isMuted)

        command.toggle()
        #expect(rooms.muted == ["!slack", "!signal"])
        #expect(try #require(rooms.command(in: window)).isMuted)
    }

    @Test
    func noChatMeansNoCommandAndNoAction() throws {
        let rooms = Rooms()
        let window = WindowState()
        #expect(rooms.command(in: window) == nil)

        window.chatSelection = .room("!a")
        let command = try #require(rooms.command(in: window))
        window.chatSelection = nil
        command.toggle()
        #expect(rooms.actions.isEmpty)
    }
}
