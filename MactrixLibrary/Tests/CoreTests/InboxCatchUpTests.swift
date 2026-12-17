@testable import Core
import Foundation
import MatrixRustSDK
@testable import Models
import Testing

/// MATRIX-314: which rooms the app subscribes to, and when. The answers of a
/// server are in `MissingEventsLocalTests`.
@MainActor
struct InboxCatchUpTests {
    private static let first = InboxCatchUp.firstCount
    private static let later = InboxCatchUp.laterCount

    private let server = InboxFakeServer()
    private let device: InboxFakeDevice
    private let service = FakeRoomListService(noHandle: .init())
    private let catchUp: InboxCatchUp

    init() {
        device = InboxFakeDevice(.iphone, server)
        catchUp = InboxCatchUp(inbox: device.model, service: service, pause: .milliseconds(1))
    }

    /// Archives rooms one after the other.
    private func archive(_ roomIds: [String], on device: InboxFakeDevice? = nil) async {
        let start = Date(timeIntervalSince1970: 1000)
        await (device ?? self.device).model.mutate { document in
            for (index, roomId) in roomIds.enumerated() {
                document.archive([roomId], at: start.addingTimeInterval(Double(index)))
            }
        }.value
        await self.device.sync()
    }

    private func waitForSets(_ count: Int) async {
        while service.sets.count < count {
            try? await Task.sleep(for: .milliseconds(1))
        }
        guard service.sets.last != [] else { return }
        while !catchUp.waitsForAnswer {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    /// Time for a set that must not come.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(50))
    }

    @Test
    func eachRoomIsAskedOneTimeAfterAStart() async {
        let rooms = (0 ..< Self.first + Self.later + 5).map { "!\($0):example.org" }
        await archive(rooms)
        let newestFirst = Array(rooms.reversed())

        await catchUp.begin()
        catchUp.note(.recovering)
        #expect(service.sets == [Array(newestFirst[..<Self.first])])

        catchUp.note(.running)
        await waitForSets(3)
        #expect(service.sets[1...] == [[], Array(newestFirst[Self.first ..< Self.first + Self.later])])

        catchUp.note(.running)
        await waitForSets(5)
        #expect(service.sets[3...] == [[], Array(newestFirst[(Self.first + Self.later)...])])

        // All rooms have their answer, so later answers change nothing.
        catchUp.note(.running)
        await waitForSets(6)
        catchUp.note(.running)
        await settle()
        #expect(service.sets[5...] == [[]])
    }

    /// The states of other devices come with the first answer.
    @Test
    func aRoomThatTheMacArchivedWhileThePhoneWasClosedFollows() async {
        await archive(["!phone"])
        await catchUp.begin()
        await archive(["!mac"], on: InboxFakeDevice(.mac, server))

        catchUp.note(.running)
        await waitForSets(3)
        #expect(service.sets == [["!phone"], [], ["!mac"]])
    }

    /// The store of a new sign-in has no inbox states.
    @Test
    func aNewSignInAsksAfterTheFirstAnswer() async {
        await catchUp.begin()
        await archive(["!mac"], on: InboxFakeDevice(.mac, server))

        catchUp.note(.running)
        await waitForSets(3)
        #expect(service.sets == [[], [], ["!mac"]])
    }

    /// The SDK gives an answer from before the set. It has no events of the
    /// rooms, so they must stay.
    @Test
    func aRunningDuringTheSetIsNotItsAnswer() async {
        await catchUp.begin()
        await archive(["!mac"], on: InboxFakeDevice(.mac, server))
        service.duringSet = { [catchUp] roomIds in
            if !roomIds.isEmpty { catchUp.note(.running) }
        }

        catchUp.note(.running)
        await waitForSets(3)
        await settle()
        #expect(service.sets == [[], [], ["!mac"]])

        catchUp.note(.running)
        await waitForSets(4)
        #expect(service.sets.last == [])
    }

    /// The app stops sync and starts it again, and the last state of the old
    /// run comes after the new start asked.
    @Test
    func aStateFromBeforeTheStartIsNotItsAnswer() async {
        await archive(["!a"])
        await catchUp.begin()
        catchUp.note(.running)
        await waitForSets(2)
        await settle()

        await catchUp.begin()
        catchUp.note(.running)
        await settle()
        #expect(service.sets == [["!a"], [], ["!a"]])

        catchUp.note(.running)
        await waitForSets(4)
        #expect(service.sets.last == [])
    }

    /// The pause of the first run must not go on in the second one, or it
    /// removes the rooms before their answer.
    @Test
    func aStopInThePauseEndsTheRun() async {
        await archive((0 ... Self.first).map { "!\($0):example.org" })
        let catchUp = InboxCatchUp(inbox: device.model, service: service, pause: .milliseconds(30))
        await catchUp.begin()
        catchUp.note(.running)
        await waitForSets(2)
        catchUp.note(.terminated)
        await settle()
        #expect(service.sets.count == 2)

        await catchUp.begin()
        #expect(service.sets.count == 3)
        #expect(service.sets[2] == service.sets[0])
    }

    /// A chat that another device read keeps its unread state, so the tracker
    /// does not start the rule.
    @Test
    func theActivityRuleRunsAfterTheAnswer() async {
        server.latest(inRoom: "!a", minutesAgo: 10)
        await device.sync()
        #expect(await device.model.archive(roomIds: ["!a"]).value)
        await device.sync()
        #expect(device.placement(of: "!a") == .archived)

        await catchUp.begin()
        server.latest(inRoom: "!a", minutesAgo: 1)
        device.client.sync()
        catchUp.note(.running)
        while device.placement(of: "!a") == .archived {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    /// The sync start follows `begin()`, so it must come back.
    @Test
    func aFailedSetDoesNotStopTheStart() async {
        await archive(["!a"])
        service.fails = true
        await catchUp.begin()
        #expect(service.sets == [["!a"]])
    }
}

private final class FakeRoomListService: RoomListService, @unchecked Sendable {
    private struct Refused: Error {}

    nonisolated(unsafe) var sets: [[String]] = []
    nonisolated(unsafe) var fails = false
    nonisolated(unsafe) var duringSet: (@MainActor ([String]) -> Void)?

    @MainActor
    override func setRoomSubscriptions(roomIds: [String]) async throws {
        sets.append(roomIds)
        duringSet?(roomIds)
        if fails { throw Refused() }
    }
}
