@testable import MactrixiOS
import Models
import XCTest

/// MATRIX-305: the actions of a chat in the iOS chat list: which action
/// each state offers, and the rooms that it changes.
@MainActor
final class RoomListActionsTests: XCTestCase {
    private typealias Item = SampleRoomListItem

    private func actions(_ item: Item, isOpen: Bool = false) throws -> RoomListChatActions {
        let chat = try XCTUnwrap(Item.chats([item], merges: MergedChatDocument()).first)
        return RoomListChatActions(chat: chat, isOpen: isOpen) { _ in item.isLowPriority }
    }

    // MARK: Read

    func testAReadChatOffersMarkAsUnread() throws {
        XCTAssertEqual(
            try actions(Item(id: "!a", title: "Sam")).read,
            RoomListActionRequest(action: .markAsUnread, roomIDs: ["!a"])
        )
    }

    /// A count, a mention, and the marked-unread flag each make a chat
    /// unread.
    func testEachUnreadStateOffersMarkAsRead() throws {
        var flagged = Item(id: "!flag", title: "Sam")
        flagged.isMarkedUnread = true
        let items = [
            Item(id: "!count", title: "Sam", unreadMessages: 2),
            Item(id: "!mention", title: "Sam", unreadMentions: 1),
            flagged,
        ]

        for item in items {
            XCTAssertEqual(try actions(item).read, RoomListActionRequest(action: .markAsRead, roomIDs: [item.id]))
        }
    }

    /// The chat that is open beside the list (iPad) is read, so the mark
    /// would go at once. A count can come before the read receipt.
    func testAnOpenChatDoesNotOfferMarkAsUnread() throws {
        XCTAssertNil(try actions(Item(id: "!a", title: "Sam"), isOpen: true).read)
        XCTAssertEqual(
            try actions(Item(id: "!a", title: "Sam", unreadMessages: 1), isOpen: true).read,
            RoomListActionRequest(action: .markAsRead, roomIDs: ["!a"])
        )
    }

    // MARK: Mute

    func testMuteFollowsTheRoomsMute() throws {
        XCTAssertEqual(try actions(Item(id: "!a", title: "Sam")).mute, RoomListActionRequest(action: .mute, roomIDs: ["!a"]))
        XCTAssertEqual(
            try actions(Item(id: "!a", title: "Sam", isMuted: true)).mute,
            RoomListActionRequest(action: .unmute, roomIDs: ["!a"])
        )
    }

    /// MATRIX-77: a mute that comes from a label is not the room's, so
    /// Unmute would change nothing.
    func testAChatMutedByALabelOffersMute() {
        let row = ChatListRowModel(id: "!a", title: "Sam", unread: ChatListUnread(isMutedByLabel: true))
        let chat = RoomListChat.room(Item(id: "!a", title: "Sam"), row: row)

        XCTAssertEqual(RoomListChatActions(chat: chat) { _ in false }.mute.action, .mute)
    }

    /// MATRIX-273: a Low Priority chat is always muted.
    func testUnmuteIsOffInLowPriority() throws {
        var item = Item(id: "!a", title: "Sam", isMuted: true)
        XCTAssertFalse(try actions(item).isUnmuteBlocked)

        item.isLowPriority = true
        XCTAssertTrue(try actions(item).isUnmuteBlocked)

        item.isMuted = false
        XCTAssertFalse(try actions(item).isUnmuteBlocked)
    }

    /// The client answers for every member of the merged chat, also for one
    /// that the list does not hold.
    func testUnmuteOfAMergedChatAsksForEveryMember() throws {
        let members = ["!seth-wa", "!seth-signal"].map { Item(id: $0, title: "Seth", isMuted: true) }

        for rooms in [members, [members[0]]] {
            for isLowPriority in [true, false] {
                let chat = try XCTUnwrap(Item.chats(rooms).first)
                var asked: [String] = []
                let actions = RoomListChatActions(chat: chat) { roomIDs in
                    asked = roomIDs
                    return isLowPriority
                }
                XCTAssertEqual(actions.isUnmuteBlocked, isLowPriority)
                XCTAssertEqual(asked, ["!seth-signal", "!seth-wa"])
            }
        }
    }

    // MARK: Favourite

    func testFavouriteFollowsTheRoomsTag() throws {
        XCTAssertEqual(
            try actions(Item(id: "!a", title: "Sam")).favourite,
            RoomListActionRequest(action: .favourite, roomIDs: ["!a"])
        )
        XCTAssertEqual(
            try actions(Item(id: "!a", title: "Sam", isFavourite: true)).favourite,
            RoomListActionRequest(action: .unfavourite, roomIDs: ["!a"])
        )
    }

    // MARK: Merged chats

    /// Each action changes every member, also a member that the list does
    /// not hold.
    func testAMergedChatActsOnEveryMember() throws {
        let members = ["!seth-signal", "!seth-wa"]
        for rooms in [Item.sethMembers, [Item.sethMembers[0]]] {
            let chat = try XCTUnwrap(Item.chats(rooms).first)
            let actions = RoomListChatActions(chat: chat) { _ in false }

            XCTAssertEqual(actions.read, RoomListActionRequest(action: .markAsRead, roomIDs: members))
            XCTAssertEqual(actions.mute, RoomListActionRequest(action: .mute, roomIDs: members))
            XCTAssertEqual(actions.favourite, RoomListActionRequest(action: .favourite, roomIDs: members))
        }
    }

    /// One flag makes the merged row unread, so only the member that gives
    /// the row its time and preview gets it.
    func testMarkAsUnreadOfAMergedChatActsOnTheNewestMember() throws {
        for ids in [["!seth-wa", "!seth-signal"], ["!seth-signal", "!seth-wa"]] {
            let rooms = ids.map { Item(id: $0, title: "Seth", isDirect: true) }
            let chat = try XCTUnwrap(Item.chats(rooms).first)

            XCTAssertEqual(
                RoomListChatActions(chat: chat) { _ in false }.read,
                RoomListActionRequest(action: .markAsUnread, roomIDs: [ids[0]])
            )
        }
    }

    // MARK: The end of an action

    func testAnActionThatWorkedGivesNoMessage() async {
        let runner = RoomListActionRunner()
        var requests: [RoomListActionRequest] = []
        let service = RoomListChatService(perform: { request in
            requests.append(request)
            XCTAssertNil(runner.outcome, "The haptic comes after the action")
            return []
        })
        let request = RoomListActionRequest(action: .mute, roomIDs: ["!a"])

        await runner.perform(request, chat: "Maya", service: service)

        XCTAssertEqual(requests, [request])
        XCTAssertEqual(runner.outcome?.hasFailed, false)
        XCTAssertNil(runner.failure)
    }

    /// Also when one room of a merged chat changed and the other did not.
    func testAFailedActionShowsAMessageUntilItsTimeEnds() async throws {
        let time = MessageTime()
        let runner = RoomListActionRunner(wait: time.wait)
        let service = RoomListChatService(perform: { [$0.roomIDs[0]] })

        await runner.perform(RoomListActionRequest(action: .mute, roomIDs: ["!a", "!b"]), chat: "Maya", service: service)

        XCTAssertEqual(text(runner), "Could not mute Maya")
        let first = try XCTUnwrap(runner.outcome)
        XCTAssertTrue(first.hasFailed)
        await time.end(0)
        await runner.messageTask?.value
        XCTAssertNil(runner.failure)

        // The same failure again is a new end, so the haptic plays again.
        await runner.perform(RoomListActionRequest(action: .mute, roomIDs: ["!a"]), chat: "Maya", service: service)
        XCTAssertNotEqual(runner.outcome, first)
        await time.end(1)
    }

    /// The end of the first message's time does not take the second one away.
    func testANewMessageReplacesTheOneBefore() async {
        let time = MessageTime()
        let runner = RoomListActionRunner(wait: time.wait)
        let service = RoomListChatService(perform: { $0.roomIDs })

        await runner.perform(RoomListActionRequest(action: .mute, roomIDs: ["!a"]), chat: "Maya", service: service)
        let first = runner.messageTask
        await runner.perform(RoomListActionRequest(action: .favourite, roomIDs: ["!b"]), chat: "Sam", service: service)
        await time.end(0)
        await first?.value
        XCTAssertEqual(text(runner), "Could not add Sam to Favorites")

        await time.end(1)
        await runner.messageTask?.value
        XCTAssertNil(runner.failure)
    }

    func testALaterSuccessTakesTheMessageAway() async {
        let time = MessageTime()
        let runner = RoomListActionRunner(wait: time.wait)
        let request = RoomListActionRequest(action: .mute, roomIDs: ["!a"])

        await runner.perform(request, chat: "Maya", service: RoomListChatService(perform: { $0.roomIDs }))
        XCTAssertNotNil(runner.failure)
        await runner.perform(request, chat: "Maya", service: RoomListChatService(perform: { _ in [] }))

        XCTAssertNil(runner.failure)
        await time.end(0)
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

    private func text(_ runner: RoomListActionRunner) -> String? {
        runner.failure.map { String(localized: $0) }
    }

    func testTheFailureTextNamesTheActionAndTheChat() {
        let texts: [(RoomListAction, String)] = [
            (.markAsRead, "Could not mark Maya as read"),
            (.markAsUnread, "Could not mark Maya as unread"),
            (.mute, "Could not mute Maya"),
            (.unmute, "Could not unmute Maya"),
            (.favourite, "Could not add Maya to Favorites"),
            (.unfavourite, "Could not remove Maya from Favorites"),
        ]
        for (action, text) in texts {
            XCTAssertEqual(String(localized: action.failureText(chat: "Maya")), text)
        }
    }

    // MARK: Rows

    /// The list evaluates its rows on every room change: a row that shows
    /// and does the same must be equal, so it costs no work.
    func testARowIsEqualWhenItShowsAndDoesTheSame() throws {
        let item = Item(id: "!a", title: "Sam")
        var message = item
        message.preview = "Hello"
        var lowPriority = Item(id: "!a", title: "Sam", isMuted: true)
        lowPriority.isLowPriority = true

        XCTAssertEqual(try row(item), try row(item))
        XCTAssertNotEqual(try row(item), try row(message))
        XCTAssertNotEqual(try row(Item(id: "!a", title: "Sam", isMuted: true)), try row(lowPriority))
        XCTAssertNotEqual(try row(item), try row(item, showsFavouriteMark: true))
        XCTAssertNotEqual(try row(item), try row(item, isOpen: true))
    }

    private func row(_ item: Item, showsFavouriteMark: Bool = false, isOpen: Bool = false) throws -> RoomListChatRow {
        let chat = try XCTUnwrap(Item.chats([item], merges: MergedChatDocument()).first)
        return RoomListChatRow(
            model: chat.model,
            actions: RoomListChatActions(chat: chat, isOpen: isOpen) { _ in item.isLowPriority },
            roomIDs: [item.id],
            isInvite: item.isInvite,
            showsFavouriteMark: showsFavouriteMark,
            imageLoader: nil,
            service: RoomListChatService(),
            perform: { _ in },
            appearance: RoomListChatAppearance(chat: chat, loadMore: nil)
        )
    }

    func testVoiceOverReadsThePreviewAndTheTime() {
        var model = ChatListRowModel(id: "!a", title: "Sam", preview: "Hello", timestamp: "9:41 AM")
        XCTAssertEqual(model.spokenPreviewAndTime, "Hello, 9:41 AM")

        model.typingNames = ["Sam"]
        XCTAssertEqual(model.spokenPreviewAndTime, "Sam is typing…, 9:41 AM")

        XCTAssertEqual(ChatListRowModel(id: "!a", title: "Sam").spokenPreviewAndTime, "")
    }
}
