import MatrixRustSDK
import Models

// MATRIX-310: the pages of the SDK room list. The list has the newest 100
// rooms, and one page more for each `loadMoreRooms()`. The Mac sidebar and
// the iOS chat list load the pages of their favourites with one rule.

public extension MatrixClient {
    /// The favourites that the chat list must hold, and whether a page is
    /// necessary for them (`RoomListFavouritePaging`).
    ///
    /// The Inbox leaves out the chats of the labels hidden from the Inbox,
    /// and every list but Archived and Snoozed leaves out the archived and
    /// snoozed chats.
    ///
    /// - Parameters:
    ///   - filter: the list filter.
    ///   - rail: the resolved rail filter (`resolvedRailFilter(_:)`). iOS
    ///     with no rail selection: `.inbox`.
    ///   - narrowing: the rooms that the SDK list is narrowed to
    ///     (`ChatListFilter.narrowingRoomIds(rail:client:)`).
    func favouritePaging(filter: ChatListFilter, rail: ChatListRailFilter, narrowing: [String]?) -> RoomListFavouritePaging {
        var hidden = inbox?.hiddenRoomIds ?? []
        if rail == .inbox {
            hidden.formUnion(labels?.document.inboxHiddenRoomIds ?? [])
        }
        return RoomListFavouritePaging(
            filter: filter,
            chats: dockBadge.unreadChats.chats,
            loadedRoomIDs: rooms.map(\.id),
            narrowing: narrowing,
            hidden: hidden,
            hasRun: roomListHasRun
        )
    }

    /// The SDK list holds the rooms of `filter` and `narrowing`: they are
    /// the last that `setChatListFilter(_:labelRooms:)` applied.
    ///
    /// The client has one list for all the Mac's windows, with the filter
    /// of the window that was active last. Another window must not load
    /// pages: they are pages of a list that it does not show.
    func holdsChatList(filter: ChatListFilter, narrowing: [String]?) -> Bool {
        chatListFilter == filter && chatListLabelRooms == narrowing
    }

    /// Loads one page more of the chat list with `filter` and `narrowing`
    /// (`loadMoreRooms()`), for a view that saw `roomCount` rooms. The rule
    /// is `RoomListPages.needsPage(roomCount:rooms:)`.
    ///
    /// Nothing when the client does not hold that list (another window was
    /// active last), or before the room list ran. A page that the SDK does
    /// not add yet waits in the pager (`RoomListPages.hasWaitingPage`).
    func loadMoreRooms(filter: ChatListFilter, narrowing: [String]?, roomCount: Int) {
        guard roomListHasRun, holdsChatList(filter: filter, narrowing: narrowing) else { return }
        roomListPager?.loadMore(roomCount: roomCount, rooms: rooms.count)
    }
}

/// Asks the SDK list for its pages, one at a time (MATRIX-310). One for
/// each subscription, as the SDK's limit.
@MainActor
final class RoomListPager {
    private let controller: RoomListDynamicEntriesController
    private(set) var pages = RoomListPages()

    init(controller: RoomListDynamicEntriesController) {
        self.controller = controller
    }

    /// Asks for one page more when a view that saw `roomCount` rooms needs
    /// it (`RoomListPages.needsPage(roomCount:rooms:)`).
    ///
    /// - Parameter rooms: the rooms of the list now.
    func loadMore(roomCount: Int, rooms: Int) {
        guard pages.needsPage(roomCount: roomCount, rooms: rooms) else { return }
        addPage()
    }

    /// Notes the SDK's count of the rooms (`RoomList.loadingState`), and
    /// loads a page that waits for it.
    func noteLoadingState(_ state: RoomListLoadingState) {
        let maximum: Int? = switch state {
        case .notLoaded: nil
        case let .loaded(maximumNumberOfRooms): maximumNumberOfRooms.map(Int.init)
        }
        guard pages.setMaximum(maximum) else { return }
        addPage()
    }

    private func addPage() {
        guard pages.addPage() else { return }
        controller.addOnePage()
    }
}

/// The limit of the SDK list, as the Mac asked for it (MATRIX-310).
///
/// From the SDK source (matrix-sdk-ui `room_list.rs`, at the pinned
/// components 26.11.11): the list holds the first `limit` rooms of its
/// filter, or each room of its filter when they are fewer. `set_filter`
/// keeps the limit. `add_one_page` raises it by one page only when the
/// limit is under the server's count of all the rooms, and does nothing
/// when the count is not known. Only a new subscription starts again at one
/// page. So the app counts its own pages, with a new `RoomListPager` for
/// each subscription, and the same rule for the count.
struct RoomListPages: Equatable {
    /// The rooms of one page of the SDK list.
    static let pageSize = 100

    /// The rooms that the list holds at most.
    private(set) var limit = pageSize

    /// The server's count of all the rooms of the account
    /// (`RoomListLoadingState`), or nil when sync did not tell it yet.
    private(set) var maximum: Int?

    /// A view asked for a page that the SDK does not add: the limit was at
    /// `maximum`, or `maximum` was not known. The page comes when
    /// `maximum` becomes larger than the limit, for example when the user
    /// joins a room. A view asks again only when its rooms change, and a
    /// list that is full to its limit keeps its count when a room joins.
    private(set) var hasWaitingPage = false

    /// Whether a view that saw `roomCount` rooms needs one page more.
    ///
    /// Only a list that is full to its limit can have more rooms. A list
    /// with fewer holds each room of its filter, also for a short time after
    /// a filter change: the SDK then sends the first page, and the rest up to
    /// the limit after it. So a new room from sync, a filter change, and a
    /// second window ask for no page.
    ///
    /// - Parameter rooms: the rooms of the list now. When they are not the
    ///   rooms that the view saw, the view decides again with the new rooms.
    func needsPage(roomCount: Int, rooms: Int) -> Bool {
        roomCount == rooms && roomCount >= limit
    }

    /// Notes one page more if the SDK adds it, as `add_one_page`: only when
    /// the limit is under `maximum`. Else the page waits for a larger
    /// `maximum`, and the limit stays the SDK's limit.
    ///
    /// - Returns: whether the SDK adds the page. When it does not, the app
    ///   does not ask the SDK.
    mutating func addPage() -> Bool {
        guard let maximum, limit < maximum else {
            hasWaitingPage = true
            return false
        }
        hasWaitingPage = false
        limit += Self.pageSize
        return true
    }

    /// Notes the server's new count of the rooms.
    ///
    /// - Returns: whether a waiting page can come now.
    mutating func setMaximum(_ maximum: Int?) -> Bool {
        self.maximum = maximum
        guard hasWaitingPage, let maximum else { return false }
        return limit < maximum
    }
}
