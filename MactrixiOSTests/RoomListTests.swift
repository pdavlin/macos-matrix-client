@testable import MactrixiOS
import MatrixRustSDK
import Models
import SwiftUI
import XCTest

/// MATRIX-305: the iOS chat list shows the invites, the favourites as a
/// grid, and the other chats in one list by recency.
@MainActor
final class RoomListTests: XCTestCase {
    private typealias Item = SampleRoomListItem

    private func layout(_ items: [Item]) -> RoomListLayout<Item> {
        RoomListLayout(chats: items.map { .room($0) })
    }

    func testFavouritesAreInTheGridAndEveryOtherChatIsInOneList() {
        let layout = layout(Item.all)

        XCTAssertEqual(layout.favourites.map(\.id), ["!fav"])
        XCTAssertEqual(layout.list.map(\.id), ["!dm1", "!dm2", "!room1", "!room2"])
        XCTAssertTrue(layout.invites.isEmpty)
    }

    /// Direct chats and rooms are not apart: the order is the SDK's.
    func testTheListKeepsTheSDKRecencyOrder() {
        let items = [
            Item(id: "!c", title: "Newest"),
            Item(id: "!a", title: "Older", isDirect: true),
            Item(id: "!b", title: "Oldest"),
        ]

        XCTAssertEqual(layout(items).list.map(\.id), ["!c", "!a", "!b"])
    }

    func testAFavouriteIsOnlyInTheGrid() {
        let layout = layout([Item(id: "!dm", title: "Alex", isFavourite: true, isDirect: true)])

        XCTAssertEqual(layout.favourites.map(\.id), ["!dm"])
        XCTAssertTrue(layout.list.isEmpty)
    }

    func testNoFavouritesGiveNoGrid() {
        XCTAssertTrue(layout([Item(id: "!a", title: "Sam")]).favourites.isEmpty)
    }

    func testSpacesAreNotInTheList() {
        XCTAssertTrue(layout([Item(id: "!s", title: "Space", isSpace: true)]).isEmpty)
        XCTAssertTrue(layout([]).isEmpty)
    }

    /// An invite is at the top, whatever is newer, and only there.
    func testInvitesAreAtTheTop() {
        var invite = Item(id: "!invite", title: "Garden", isFavourite: true)
        invite.isInvite = true

        let layout = layout(Item.all + [invite])

        XCTAssertEqual(layout.invites.map(\.id), ["!invite"])
        XCTAssertEqual(layout.favourites.map(\.id), ["!fav"])
        XCTAssertFalse(layout.list.contains { $0.id == "!invite" })
    }

    func testTheFavouritesAreRowsAtTheAccessibilitySizes() {
        XCTAssertTrue(RoomListGrid.showsGrid(isAccessibilitySize: DynamicTypeSize.xxxLarge.isAccessibilitySize))
        XCTAssertFalse(RoomListGrid.showsGrid(isAccessibilitySize: DynamicTypeSize.accessibility1.isAccessibilitySize))
    }

    /// MATRIX-247: the next page loads when the last chat shows: the last
    /// row, or the last tile when every chat is a favourite.
    func testTheLastChat() {
        var invite = Item(id: "!invite", title: "Garden")
        invite.isInvite = true
        let favourite = Item(id: "!fav", title: "Family", isFavourite: true)

        XCTAssertEqual(layout(Item.all).lastChatID, "!room2")
        XCTAssertEqual(layout([invite, favourite]).lastChatID, "!fav")
        XCTAssertEqual(layout([invite]).lastChatID, "!invite")
        XCTAssertNil(layout([]).lastChatID)
    }

    // MARK: Merged chats and the inbox state (MATRIX-248)

    private var sethAndOthers: [Item] {
        Item.sethMembers + Item.all
    }

    func testMergedChatIsOneRowWithTheMergedName() {
        let chats = Item.chats(sethAndOthers)
        let list = RoomListLayout(chats: chats).list

        XCTAssertEqual(list.map(\.id), ["merged-seth", "!dm1", "!dm2", "!room1", "!room2"])
        guard case let .merged(merged, _) = list.first else {
            return XCTFail("the first chat is not the merged chat")
        }
        XCTAssertEqual(merged.row.title, "Seth")
        XCTAssertFalse(chats.contains { $0.id == "!seth-wa" || $0.id == "!seth-signal" })
    }

    // MATRIX-280: a merged row opens the merged chat, whichever member is
    // newer.
    func testMergedRowOpensTheMergedChat() throws {
        let merged = try XCTUnwrap(Item.chats(sethAndOthers).first { $0.id == "merged-seth" })

        XCTAssertEqual(merged.model.id, "merged-seth")
    }

    func testMergedRowOpensTheMergedChatWhenTheOtherMemberIsNewer() throws {
        let rooms = Array(Item.sethMembers.reversed()) + Item.all
        let merged = try XCTUnwrap(Item.chats(rooms).first { $0.id == "merged-seth" })

        XCTAssertEqual(merged.model.id, "merged-seth")
    }

    func testMergedRowAddsUpItsMembersUnreadCounts() throws {
        guard case let .merged(merged, _) = try XCTUnwrap(Item.chats(sethAndOthers).first { $0.id == "merged-seth" }) else {
            return XCTFail("no merged chat")
        }

        XCTAssertEqual(merged.row.unread.count, 3)
        XCTAssertTrue(merged.row.unread.isUnread)
    }

    func testPlainRowOpensItsOwnRoom() {
        XCTAssertEqual(Item.chats(Item.all).map(\.model.id), Item.chats(Item.all).map(\.id))
    }

    func testArchivedAndSnoozedChatsLeaveTheInbox() {
        var inbox = InboxStateDocument()
        inbox.archive(["!dm1"], at: .now)
        inbox.snooze(["!seth-wa", "!seth-signal"], until: .now.addingTimeInterval(3600), at: .now)

        let ids = Item.chats(sethAndOthers, inbox: inbox).map(\.id)

        XCTAssertFalse(ids.contains("!dm1"))
        XCTAssertFalse(ids.contains("merged-seth"))
        XCTAssertEqual(Item.chats(sethAndOthers, inbox: inbox, filter: .archived).map(\.id), ["!dm1"])
        XCTAssertEqual(Item.chats(sethAndOthers, inbox: inbox, filter: .snoozed).map(\.id), ["merged-seth"])
    }

    /// MATRIX-268: the Snoozed list's rows carry the Mac's "Snoozed until"
    /// note, a room and a merged chat alike. The other lists have none.
    func testSnoozedRowsCarryTheSnoozeNote() {
        let now = Item.newest
        var inbox = InboxStateDocument()
        inbox.snooze(["!dm2"], until: now.addingTimeInterval(3600), at: now)
        inbox.snooze(["!seth-wa", "!seth-signal"], until: now.addingTimeInterval(24 * 3600), at: now)

        let snoozed = Item.chats(sethAndOthers, inbox: inbox, filter: .snoozed)
        let notes = Dictionary(uniqueKeysWithValues: snoozed.map { ($0.id, $0.model.inboxNote) })

        XCTAssertEqual(notes["!dm2"], "Snoozed until 9:00\u{202F}AM")
        XCTAssertEqual(notes["merged-seth"], "Snoozed until tomorrow 8:00\u{202F}AM")
        XCTAssertTrue(Item.chats(sethAndOthers, inbox: inbox).allSatisfy { $0.model.inboxNote == nil })
    }

    func testRowsLeaveOutRoomsTheListDoesNotHold() {
        let items = ChatListMerging.items(entries: [Item.all[1].chatListEntry()], document: MergedChatDocument())

        XCTAssertTrue(RoomListChats.make(from: items, rooms: [Item]()).isEmpty)
    }

    /// MATRIX-278: a DM row draws its hero's avatar, as on the Mac, from the
    /// shared list's row model.
    func testRoomRowDrawsTheSharedRowsAvatar() throws {
        let hero = ChatListHero(userId: "@justin:example.org", displayName: "Justin", avatarUrl: "mxc://example.org/justin")
        let items = [Item(id: "!dm", title: "Justin", isDirect: true, heroes: [hero])]
        let chat = try XCTUnwrap(Item.chats(items, merges: MergedChatDocument()).first)

        XCTAssertEqual(
            chat.model.avatarChoice,
            .image(url: "mxc://example.org/justin", placeholder: .person(displayName: "Justin", userId: hero.userId))
        )
        XCTAssertEqual(chat.rowRooms.map(\.id), ["!dm"])
    }

    /// MATRIX-278: a room without a shared row still draws the room avatar,
    /// else the initials.
    func testRoomRowWithoutASharedRowFallsBackToTheRoomAvatar() {
        let chat = RoomListChat.room(Item(id: "!g", title: "Book club", avatarUrl: "mxc://example.org/g"))

        XCTAssertEqual(chat.model.avatarChoice, .image(url: "mxc://example.org/g", placeholder: .room(title: "Book club", roomId: "!g")))
    }

    /// MATRIX-278: a merged row's appearance counts for each present
    /// member, so the members load their cluster faces as on the Mac.
    func testMergedRowCarriesItsPresentMembers() throws {
        let merged = try XCTUnwrap(Item.chats(sethAndOthers).first { $0.id == "merged-seth" })

        XCTAssertEqual(Set(merged.rowRooms.map(\.id)), ["!seth-wa", "!seth-signal"])
    }

    func testLastRowCanBeAMergedChat() {
        XCTAssertEqual(RoomListLayout(chats: Item.chats(Item.sethMembers)).lastChatID, "merged-seth")
    }

    func testOnlyExplicitMuteShowsMuted() {
        XCTAssertTrue(RoomMuteState.isMuted(.mute))
        XCTAssertFalse(RoomMuteState.isMuted(.mentionsAndKeywordsOnly))
        XCTAssertFalse(RoomMuteState.isMuted(.allMessages))
        XCTAssertFalse(RoomMuteState.isMuted(nil))
    }

    func testEmptyStateIsLoadingUntilTheRoomListRuns() {
        XCTAssertTrue(RoomListLoading.isLoading(nil))
        XCTAssertTrue(RoomListLoading.isLoading(.initial))
        XCTAssertTrue(RoomListLoading.isLoading(.settingUp))
        XCTAssertTrue(RoomListLoading.isLoading(.recovering))
        XCTAssertFalse(RoomListLoading.isLoading(.running))
        XCTAssertFalse(RoomListLoading.isLoading(.error))
        XCTAssertFalse(RoomListLoading.isLoading(.terminated))
    }

    func testPhoneUsesStackAndIPadUsesSplit() {
        XCTAssertTrue(RoomNavigationLayout.usesStack(for: .phone))
        XCTAssertFalse(RoomNavigationLayout.usesStack(for: .pad))
    }
}
