@testable import MactrixiOS
import Models
import XCTest

/// MATRIX-305: the actions of a chat in the iOS chat list: which action
/// each state offers, and the rooms that it changes.
@MainActor
final class RoomListActionsTests: XCTestCase {
    private typealias Item = SampleRoomListItem

    private func actions(_ item: Item) throws -> RoomListChatActions {
        let chat = try XCTUnwrap(Item.chats([item], merges: MergedChatDocument()).first)
        return try XCTUnwrap(RoomListChatActions(chat: chat))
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

        XCTAssertEqual(RoomListChatActions(chat: chat)?.mute.action, .mute)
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

    /// A merged chat with a member outside the list has a member that is
    /// not in Low Priority: Unmute changes that one.
    func testUnmuteIsOffForAMergedChatInLowPriorityOnly() throws {
        let members = ["!seth-wa", "!seth-signal"].map { id in
            var item = Item(id: id, title: "Seth", isMuted: true)
            item.isLowPriority = true
            return item
        }
        var mixed = members
        mixed[1].isLowPriority = false

        for (rooms, isBlocked) in [(members, true), (mixed, false), ([members[0]], false)] {
            let chat = try XCTUnwrap(Item.chats(rooms).first)
            XCTAssertEqual(RoomListChatActions(chat: chat)?.isUnmuteBlocked, isBlocked)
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
            let actions = try XCTUnwrap(RoomListChatActions(chat: chat))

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
                RoomListChatActions(chat: chat)?.read,
                RoomListActionRequest(action: .markAsUnread, roomIDs: [ids[0]])
            )
        }
    }

    // MARK: Invites

    func testAnInviteHasNoActions() {
        var invite = Item(id: "!a", title: "Garden", unreadMessages: 1)
        invite.isInvite = true

        XCTAssertNil(RoomListChatActions(chat: .room(invite)))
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
    }

    private func row(_ item: Item, showsFavouriteMark: Bool = false) throws -> RoomListChatRow {
        let chat = try XCTUnwrap(Item.chats([item], merges: MergedChatDocument()).first)
        return RoomListChatRow(
            model: chat.model,
            actions: RoomListChatActions(chat: chat),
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
