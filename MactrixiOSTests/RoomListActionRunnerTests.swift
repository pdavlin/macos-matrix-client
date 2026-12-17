@testable import MactrixiOS
import Models
import XCTest

/// MATRIX-305, MATRIX-306: what the iOS chat list tells about the end of an
/// action: the haptic, the message of a failure, and the note with Undo.
@MainActor
final class RoomListActionRunnerTests: XCTestCase {
    private let time = MessageTime()
    private lazy var runner = RoomListActionRunner(wait: time.wait)

    private let works = RoomListChatService(perform: { request, name in
        guard case .inbox(.archive) = request.action else { return nil }
        return .archived(name, undoStates: Dictionary(uniqueKeysWithValues: request.roomIDs.map { ($0, InboxRoomState()) }))
    })
    private let fails = RoomListChatService(
        perform: { $0.action.failure(chat: $1) },
        undo: { _ in .failed("undo the change") }
    )

    private func perform(_ action: RoomListAction, _ roomIDs: [String], _ name: String, _ service: RoomListChatService) async {
        await runner.perform(RoomListActionRequest(action: action, roomIDs: roomIDs), chat: name, service: service)
    }

    private var failure: String? {
        runner.failure?.notice.message
    }

    private var undoNote: String? {
        runner.undoNote?.notice.message
    }

    // MARK: Failures

    func testAnActionThatWorkedGivesNoMessage() async {
        let runner = runner
        var requests: [RoomListActionRequest] = []
        let service = RoomListChatService(perform: { request, _ in
            requests.append(request)
            XCTAssertNil(runner.outcome, "The haptic comes after the action")
            return nil
        })
        let request = RoomListActionRequest(action: .mute, roomIDs: ["!a"])

        await runner.perform(request, chat: "Maya", service: service)

        XCTAssertEqual(requests, [request])
        XCTAssertEqual(runner.outcome?.hasFailed, false)
        XCTAssertNil(failure)
        XCTAssertNil(undoNote)
    }

    func testAFailedActionShowsAMessageUntilItsTimeEnds() async throws {
        await perform(.mute, ["!a", "!b"], "Maya", fails)

        XCTAssertEqual(failure, "Could not mute Maya")
        let first = try XCTUnwrap(runner.outcome)
        XCTAssertTrue(first.hasFailed)
        await time.end(0)
        await runner.failureTask?.value
        XCTAssertNil(failure)

        // The same failure again is a new end, so the haptic plays again.
        await perform(.mute, ["!a"], "Maya", fails)
        XCTAssertNotEqual(runner.outcome, first)
        await time.end(1)
    }

    /// The end of the first message's time does not take the second one away.
    func testANewMessageReplacesTheOneBefore() async {
        await perform(.mute, ["!a"], "Maya", fails)
        let first = runner.failureTask
        await perform(.favourite, ["!b"], "Sam", fails)
        await time.end(0)
        await first?.value
        XCTAssertEqual(failure, "Could not add Sam to Favorites")

        await time.end(1)
        await runner.failureTask?.value
        XCTAssertNil(failure)
    }

    /// Another action on the chat counts too, and one on only one room of a
    /// merged chat (Mark as Unread).
    func testALaterSuccessOnTheSameChatTakesTheMessageAway() async {
        for (index, action) in [RoomListAction.mute, .markAsUnread].enumerated() {
            await perform(.mute, ["!a", "!b"], "Maya", fails)
            XCTAssertNotNil(failure)
            await perform(action, ["!b"], "Maya", works)
            XCTAssertNil(failure)
            await time.end(index)
        }
    }

    /// The user did not read it yet. It still goes after its time.
    func testASuccessOnAnotherChatKeepsTheMessage() async {
        await perform(.mute, ["!a"], "Maya", fails)
        await perform(.mute, ["!b"], "Sam", works)
        XCTAssertEqual(runner.outcome?.hasFailed, false)
        await perform(.inbox(.archive), ["!c"], "Nora", works)
        XCTAssertEqual(failure, "Could not mute Maya")
        XCTAssertEqual(undoNote, "Archived Nora")

        await time.end(0)
        await runner.failureTask?.value
        XCTAssertNil(failure)
        XCTAssertEqual(undoNote, "Archived Nora")
        await time.end(1)
        await runner.undoTask?.value
        XCTAssertNil(undoNote)
    }

    func testTheFailureTextNamesTheActionAndTheChat() {
        let texts: [(RoomListAction, String)] = [
            (.markAsRead, "Could not mark Maya as read"),
            (.markAsUnread, "Could not mark Maya as unread"),
            (.mute, "Could not mute Maya"),
            (.unmute, "Could not unmute Maya"),
            (.favourite, "Could not add Maya to Favorites"),
            (.unfavourite, "Could not remove Maya from Favorites"),
            (.inbox(.archive), "Could not archive Maya"),
            (.inbox(.unsnooze), "Could not end the snooze of Maya"),
        ]
        for (action, text) in texts {
            XCTAssertEqual(action.failure(chat: "Maya").message, text)
        }
        XCTAssertEqual(
            RoomListAction.mute.failure(chat: "Maya", because: "The reason.").message,
            "Could not mute Maya. The reason."
        )
    }

    // MARK: Undo

    func testUndoPutsTheStatesBack() async {
        var undone: [InboxUndo] = []
        var service = works
        service.undo = { undo in
            undone.append(undo)
            return nil
        }
        await perform(.inbox(.archive), ["!a", "!b"], "Maya", service)
        XCTAssertEqual(undoNote, "Archived Maya")

        await runner.undo(service: service)
        XCTAssertNil(undoNote)
        XCTAssertNil(failure)
        XCTAssertEqual(undone, [InboxUndo(part: .placement, states: ["!a": InboxRoomState(), "!b": InboxRoomState()])])
        // The note is gone: a second tap does nothing.
        await runner.undo(service: service)
        XCTAssertEqual(undone.count, 1)
        await time.end(0)
    }

    func testAFailedUndoShowsTheMessage() async {
        await perform(.inbox(.archive), ["!a"], "Maya", works)
        await runner.undo(service: fails)
        XCTAssertNil(undoNote)
        XCTAssertEqual(failure, "Could not undo the change")
        await time.end(0)
        await time.end(1)
    }

    /// Undo of the first note would change the chat again after the user
    /// changed it. A mute is not such a change.
    func testTheNoteGoesWhenTheInboxStateOfTheChatChangesAgain() async {
        await perform(.inbox(.archive), ["!a"], "Maya", works)
        await perform(.mute, ["!a"], "Maya", works)
        await perform(.inbox(.unarchive), ["!b"], "Sam", works)
        await perform(.inbox(.unarchive), ["!a"], "Maya", fails)
        XCTAssertEqual(undoNote, "Archived Maya")
        await perform(.inbox(.unarchive), ["!a"], "Maya", works)
        XCTAssertNil(undoNote)
        await time.end(0)
        await time.end(1)
    }

    /// The time of each message, which ends when the test says so.
    @MainActor
    private final class MessageTime {
        private var waits: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            await withCheckedContinuation { waits.append($0) }
        }

        func end(_ index: Int) async {
            while waits.count <= index {
                await Task.yield()
            }
            waits[index].resume()
        }
    }
}
