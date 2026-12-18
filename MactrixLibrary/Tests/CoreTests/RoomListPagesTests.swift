@testable import Core
import MatrixRustSDK
import Models
import Testing

/// MATRIX-310: the pages that the Mac sidebar asks the SDK list for.
@MainActor
struct RoomListPagesTests {
    // MARK: The rule

    /// A list with `maximum` rooms on the server.
    private func listPages(maximum: Int? = 1000) -> RoomListPages {
        var pages = RoomListPages()
        _ = pages.setMaximum(maximum)
        return pages
    }

    @Test func aListFullToItsLimitNeedsAPage() {
        var pages = listPages()
        #expect(pages.needsPage(roomCount: 100, rooms: 100))
        let added = pages.addPage()
        #expect(added)
        #expect(pages.limit == 200)
        #expect(!pages.needsPage(roomCount: 100, rooms: 100))
        #expect(pages.needsPage(roomCount: 200, rooms: 200))
    }

    /// The list holds each room of its filter: a new room from sync asks
    /// for no page.
    @Test func aListUnderItsLimitHasEnded() {
        var pages = listPages()
        let added = pages.addPage()
        #expect(added)
        #expect(!pages.needsPage(roomCount: 0, rooms: 0))
        #expect(!pages.needsPage(roomCount: 150, rooms: 150))
        #expect(!pages.needsPage(roomCount: 151, rooms: 151))
    }

    /// The SDK keeps the limit when the filter changes. It sends the first
    /// page of the new filter, and the rest up to the limit after it. The
    /// first page asks for no page. So does a filter with 100 or 200 rooms
    /// under a limit of 300.
    @Test func aFilterChangeAsksForNoPage() {
        var pages = listPages()
        let added = [pages.addPage(), pages.addPage()]
        #expect(added == [true, true])
        #expect(!pages.needsPage(roomCount: 100, rooms: 100))
        #expect(!pages.needsPage(roomCount: 200, rooms: 200))
        #expect(pages.needsPage(roomCount: 300, rooms: 300))
    }

    /// The page came, or the filter changed, after the view decided.
    @Test func aViewOfOlderRoomsAsksForNoPage() {
        #expect(!listPages().needsPage(roomCount: 100, rooms: 101))
    }

    /// As `add_one_page`: no page when the limit is at the server's count.
    /// The page waits, and comes when the count becomes larger.
    @Test func aPageAtTheMaximumIsNotCounted() {
        var pages = listPages(maximum: 200)
        let added = [pages.addPage(), pages.addPage()]
        #expect(added == [true, false])
        #expect(pages.limit == 200)
        #expect(pages.hasWaitingPage)

        let loads = [pages.setMaximum(200), pages.setMaximum(201)]
        #expect(loads == [false, true])
        let addedLater = pages.addPage()
        #expect(addedLater)
        #expect(pages.limit == 300)
        #expect(!pages.hasWaitingPage)
    }

    /// As `add_one_page`: no page before sync tells the server's count.
    @Test func aPageWithNoMaximumWaits() {
        var pages = listPages(maximum: nil)
        let added = pages.addPage()
        #expect(!added)
        #expect(pages.limit == 100)
        let loads = [pages.setMaximum(nil), pages.setMaximum(100), pages.setMaximum(150)]
        #expect(loads == [false, false, true])
    }

    /// With no waiting page, a larger count loads nothing.
    @Test func aNewMaximumAloneLoadsNoPage() {
        var pages = listPages(maximum: 100)
        let loads = pages.setMaximum(500)
        #expect(!loads)
    }

    // MARK: The pager

    /// The favourite is on the second page of 250 rooms. What the sidebar's
    /// favourite task does loads the second page and not the third.
    @Test func thePagerLoadsThePageOfAFavourite() async {
        let list = PagedRoomList(count: 250)
        let chats = ["!r150": UnreadChatState(roomId: "!r150", isFavourite: true)]

        // The sidebar's `.task(id: paging)`: a new task for each new value,
        // and none when the value stays.
        var last: RoomListFavouritePaging?
        while true {
            let paging = RoomListFavouritePaging(
                filter: .inbox, chats: chats, loadedRoomIDs: list.rooms, narrowing: nil, hidden: [], hasRun: true
            )
            guard paging != last else { break }
            last = paging
            await paging.loadPage(after: .zero) {
                list.pager.loadMore(roomCount: paging.roomCount, rooms: list.rooms.count)
            }
        }

        #expect(list.rooms.count == 200)
        #expect(list.pageCalls == 1)
    }

    /// Two windows, or the favourites and the end of the list, at the same
    /// rooms: one page. A list under its limit: none.
    @Test func thePagerAsksTheSDKForOnePage() {
        let list = PagedRoomList(count: 250)

        list.pager.loadMore(roomCount: 100, rooms: list.rooms.count)
        list.pager.loadMore(roomCount: 100, rooms: list.rooms.count)
        #expect(list.pageCalls == 1)
        #expect(list.rooms.count == 200)

        list.pager.loadMore(roomCount: 200, rooms: list.rooms.count)
        #expect(list.rooms.count == 250)
        list.pager.loadMore(roomCount: 250, rooms: list.rooms.count)
        #expect(list.pageCalls == 2)
    }

    /// The SDK ignores a page at its count of the rooms, so the pager does
    /// not ask for it. A room that joins later pushes the last room out of
    /// the full list, and the count grows: the waiting page then loads, and
    /// the last room shows.
    @Test func aRoomThatJoinsLaterShows() {
        let list = PagedRoomList(count: 200)
        list.pager.loadMore(roomCount: 100, rooms: list.rooms.count)
        #expect(list.rooms.count == 200)

        list.pager.loadMore(roomCount: 200, rooms: list.rooms.count)
        #expect(list.pageCalls == 1)
        #expect(list.pager.pages.limit == 200)

        list.join("!new")
        #expect(list.rooms.count == 200)
        #expect(!list.rooms.contains("!r199"))

        list.noteMaximum()
        #expect(list.pageCalls == 2)
        #expect(list.rooms.count == 201)
        #expect(list.rooms.contains("!r199"))
    }
}

/// An SDK list of `count` rooms that holds its pages of 100, as the SDK's
/// list does, with the pager of the client. As `add_one_page`, it adds no
/// page when its limit is at its count of the rooms.
@MainActor
private final class PagedRoomList {
    private(set) var rooms: [String]
    private(set) var pageCalls = 0
    let pager: RoomListPager
    private var all: [String]
    private var limit = RoomListPages.pageSize

    init(count: Int) {
        all = (0 ..< count).map { "!r\($0)" }
        rooms = Array(all.prefix(limit))
        let controller = PagedController(noHandle: .init())
        pager = RoomListPager(controller: controller)
        controller.addPage = { [weak self] in self?.addPage() }
        noteMaximum()
    }

    /// A new room, the newest.
    func join(_ roomID: String) {
        all.insert(roomID, at: 0)
        rooms = Array(all.prefix(limit))
    }

    /// The SDK tells its count of the rooms.
    func noteMaximum() {
        pager.noteLoadingState(.loaded(maximumNumberOfRooms: UInt32(all.count)))
    }

    private func addPage() {
        pageCalls += 1
        guard limit < all.count else { return }
        limit += RoomListPages.pageSize
        rooms = Array(all.prefix(limit))
    }
}

private final class PagedController: RoomListDynamicEntriesController, @unchecked Sendable {
    nonisolated(unsafe) var addPage: @MainActor () -> Void = {}

    override func addOnePage() {
        MainActor.assumeIsolated { addPage() }
    }
}
