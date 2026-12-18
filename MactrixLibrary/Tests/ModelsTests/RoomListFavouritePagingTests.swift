@testable import Models
import Testing

/// The pages of the pinned grid (MATRIX-305), on iOS and on the Mac
/// (MATRIX-310): the list loads pages until it holds each favourite.
@MainActor
struct RoomListFavouritePagingTests {
    // MARK: The rule

    @Test func theListLoadsPagesUntilItHoldsEveryFavourite() {
        let chats = states(UnreadChatState(roomId: "!a"), UnreadChatState(roomId: "!fav", isFavourite: true))

        #expect(paging(chats, loaded: ["!a"]).isFavouriteMissing)
        #expect(!paging(chats, loaded: ["!a", "!fav"]).isFavouriteMissing)
        #expect(!paging(chats, loaded: ["!a"]).isComplete)
        #expect(paging(chats, loaded: ["!a", "!fav"]).isComplete)
        // The tracker did not read the rooms yet.
        #expect(!paging([:], loaded: ["!a"]).isComplete)
        // The first rows show before the pages load.
        #expect(!paging(chats, loaded: []).isFavouriteMissing)
    }

    /// A page that adds no room changes nothing, so it asks for no other.
    @Test func aPageWithNoNewRoomEndsThePaging() {
        let chats = states(UnreadChatState(roomId: "!fav", isFavourite: true))

        #expect(paging(chats, loaded: ["!a"]) == paging(chats, loaded: ["!b"]))
        #expect(paging(chats, loaded: ["!a"]) != paging(chats, loaded: ["!a", "!b"]))
        #expect(paging(chats, loaded: ["!a"]) != paging(chats, loaded: ["!a"], hasRun: false))
    }

    /// The SDK's list never holds these, so they must not load every page.
    @Test func aFavouriteThatTheListCannotShowLoadsNoPage() {
        let low = states(UnreadChatState(roomId: "!fav", isLowPriority: true, isFavourite: true))
        #expect(!paging(low, loaded: ["!a"]).isFavouriteMissing)

        let chats = states(UnreadChatState(roomId: "!fav", isFavourite: true))
        #expect(!paging(chats, loaded: ["!a"], narrowing: ["!a"]).isFavouriteMissing)
        #expect(paging(chats, loaded: ["!a"], narrowing: ["!a", "!fav"]).isFavouriteMissing)
        // Archived, snoozed, or in a label that the Inbox hides.
        #expect(!paging(chats, loaded: ["!a"], hidden: ["!fav"]).isFavouriteMissing)
        // Each filter of the Mac, and so each filter of iOS.
        for filter in ChatListFilter.allCases where filter != .inbox {
            #expect(!paging(chats, loaded: ["!a"], filter: filter).isFavouriteMissing, "\(filter)")
        }
    }

    /// The list holds the rooms of the old filter for a short time after the
    /// user goes back to the Inbox. The new rooms cancel the task.
    @Test func aCancelledTaskLoadsNoPage() async {
        let missing = paging(states(UnreadChatState(roomId: "!fav", isFavourite: true)), loaded: ["!a"])
        var pages = 0
        let task = Task { await missing.loadPage(after: .seconds(60)) { pages += 1 } }
        task.cancel()
        await task.value
        #expect(pages == 0)

        await missing.loadPage(after: .zero) { pages += 1 }
        #expect(pages == 1)
    }

    // MARK: The pages (MATRIX-310)

    /// 250 rooms, and a favourite with no new message on the second page.
    /// The list loads the second page, and not the third.
    @Test func theListLoadsTheSecondPageForAFavouriteOnIt() async {
        let list = PagedRoomList(count: 250)
        let chats = states(
            UnreadChatState(roomId: list.all[0], isFavourite: true),
            UnreadChatState(roomId: list.all[150], isFavourite: true)
        )

        await run(list, chats: chats)

        #expect(list.loaded.contains(list.all[150]))
        #expect(list.loaded.count == 200)
    }

    @Test func aFavouriteOnTheFirstPageLoadsNoPage() async {
        let list = PagedRoomList(count: 250)

        await run(list, chats: states(UnreadChatState(roomId: list.all[99], isFavourite: true)))

        #expect(list.loaded.count == 100)
    }

    /// The tracker knows a favourite that no page holds. The list loads its
    /// pages to the end and then stops.
    @Test func aFavouriteOnNoPageStopsAtTheEndOfTheList() async {
        let list = PagedRoomList(count: 250)

        await run(list, chats: states(UnreadChatState(roomId: "!gone", isFavourite: true)))

        #expect(list.loaded.count == 250)
        #expect(list.pageRequests == 3)
    }

    // MARK: - Helpers

    /// The SDK's list: the newest 100 rooms, and 100 more for each page.
    private final class PagedRoomList {
        let all: [String]
        private var limit = 100
        private(set) var pageRequests = 0

        init(count: Int) {
            all = (0 ..< count).map { "!room\($0)" }
        }

        var loaded: [String] {
            Array(all.prefix(limit))
        }

        func addOnePage() {
            pageRequests += 1
            limit += 100
        }
    }

    /// What the chat list's `.task(id: paging)` does: a new task for each
    /// new value, and none when the value stays.
    private func run(_ list: PagedRoomList, chats: [String: UnreadChatState]) async {
        var last: RoomListFavouritePaging?
        while true {
            let next = paging(chats, loaded: list.loaded)
            guard next != last else { return }
            last = next
            await next.loadPage(after: .zero) { list.addOnePage() }
        }
    }

    private func states(_ states: UnreadChatState...) -> [String: UnreadChatState] {
        Dictionary(uniqueKeysWithValues: states.map { ($0.roomId, $0) })
    }

    private func paging(
        _ chats: [String: UnreadChatState],
        loaded: [String],
        filter: ChatListFilter = .inbox,
        narrowing: [String]? = nil,
        hidden: Set<String> = [],
        hasRun: Bool = true
    ) -> RoomListFavouritePaging {
        RoomListFavouritePaging(
            filter: filter,
            chats: chats,
            loadedRoomIDs: loaded,
            narrowing: narrowing,
            hidden: hidden,
            hasRun: hasRun
        )
    }
}
