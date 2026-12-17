import Models
import SwiftUI
import UI
import UIKit

/// iPhone: a `NavigationStack`; every other idiom: a `NavigationSplitView`.
enum RoomNavigationLayout {
    static func usesStack(for idiom: UIUserInterfaceIdiom) -> Bool {
        idiom == .phone
    }
}

/// iPhone: a `NavigationStack` with the room list as root. iPad: a
/// `NavigationSplitView` with the room list as sidebar; it collapses to a
/// stack by itself when the iPad window is compact. The choice is by device
/// idiom, not size class, so a window resize never swaps the view tree and
/// drops the navigation state.
///
/// A selected room shows `roomDetail` for its list item: the live timeline in
/// the app, a fixture conversation in tests and previews. The detail lives as
/// long as the room stays open: popped off the iPhone stack, or replaced by a
/// new iPad selection, its state (the room's timeline) is released.
///
/// MATRIX-277: the rail choices (the Inbox, the spaces, the labels). On
/// iPhone they are in a drawer at the root of the stack: a swipe from the
/// leading edge or the button in the bottom toolbar (MATRIX-296,
/// `RoomListToolbar`) opens it. On iPad they are in a menu on the
/// sidebar's toolbar.
///
/// MATRIX-280: the path and the selection hold chat IDs: a room ID or a
/// merged chat's ID. With `mergedChats`, a merged chat's ID, and a member
/// room's ID from a search result or a Matrix link, show the merged chat,
/// as every path on the Mac does (`MergedChatSelection`).
struct RoomNavigationShell<Item: RoomListItem, RoomDetail: View>: View {
    /// The rooms an open room resolves in: every room of the client's list,
    /// the member rooms of merged chats too.
    let rooms: [Item]
    /// The list's rows (MATRIX-248): plain rooms and merged chats.
    let chats: [RoomListChat<Item>]
    let isLoading: Bool
    let imageLoader: (any UI.ImageLoader)?
    let usesStack: Bool
    /// The list filter and its toolbar menu (MATRIX-247). Nil: no menu.
    private let filter: Binding<ChatListFilter>?
    /// The search field (MATRIX-247). Nil: no field.
    private let search: RoomListSearch?
    /// Loads the next page of rooms when the list's last row shows.
    private let loadMore: (@MainActor () -> Void)?
    /// The actions and the typing state of the list's chats (MATRIX-305).
    private let chatService: RoomListChatService
    /// The item for a room that is not in `rooms`, for a picked search
    /// result. Nil: such a room shows the placeholder.
    private let roomOutsideList: (@MainActor (String) -> Item?)?
    /// The sync line under the list (MATRIX-242). Nil: no line.
    private let sync: RoomListSync?
    /// A room that a Matrix link opens (MATRIX-257). Each new request opens
    /// its room: pushed on iPhone (`RoomLinkOpening`), selected on iPad.
    private let openRequest: RoomOpenRequest?
    /// The verification and recovery banner over the room list
    /// (MATRIX-274), or in it (MATRIX-319). Nil: no banner.
    private let banner: SessionSecurityBanner?
    /// The rail choices (MATRIX-277). Nil: no drawer and no menu.
    private let rail: RoomListRail?
    /// Reports the drawer panel's frame, for tests.
    private let reportDrawerFrame: ((CGRect) -> Void)?
    /// Whether the list loaded the pages of every favourite (MATRIX-305).
    private let holdsEveryFavourite: Bool
    /// The merged chats (MATRIX-280). Nil: every chat ID is a room.
    private let mergedChats: RoomListMergedChats?
    private let roomDetail: (Item) -> RoomDetail

    @State private var selection: String?
    @State private var path: [String]
    @State private var showsSettings = false
    @State private var query = ""
    @State private var isSearchPresented = false
    @State private var drawer: ChatListRailDrawer
    /// MATRIX-305: how the list's actions ended.
    @State private var actionRunner: RoomListActionRunner

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.inAppMessageScene) private var inAppMessages

    /// - Parameters:
    ///   - chats: The list's rows. Nil: one row per room of `rooms`.
    ///   - openedRoomID: A room to show at first appearance, as if the user
    ///     selected it. Tests use it; the app starts on the list.
    ///   - drawer: The drawer's state at first appearance. Tests use it;
    ///     the app starts with the drawer closed.
    ///   - actionRunner: What the list's messages show. Tests and the DEBUG
    ///     fixture use it; the app starts with no message.
    ///   - roomDetail: The detail screen for one selected room.
    init(
        rooms: [Item],
        chats: [RoomListChat<Item>]? = nil,
        isLoading: Bool,
        imageLoader: (any UI.ImageLoader)?,
        usesStack: Bool = RoomNavigationLayout.usesStack(for: UIDevice.current.userInterfaceIdiom),
        openedRoomID: String? = nil,
        filter: Binding<ChatListFilter>? = nil,
        search: RoomListSearch? = nil,
        loadMore: (@MainActor () -> Void)? = nil,
        chatService: RoomListChatService = RoomListChatService(),
        roomOutsideList: (@MainActor (String) -> Item?)? = nil,
        sync: RoomListSync? = nil,
        openRequest: RoomOpenRequest? = nil,
        banner: SessionSecurityBanner? = nil,
        rail: RoomListRail? = nil,
        drawer: ChatListRailDrawer = ChatListRailDrawer(),
        reportDrawerFrame: ((CGRect) -> Void)? = nil,
        holdsEveryFavourite: Bool = true,
        mergedChats: RoomListMergedChats? = nil,
        actionRunner: RoomListActionRunner? = nil,
        @ViewBuilder roomDetail: @escaping (Item) -> RoomDetail
    ) {
        self.rooms = rooms
        self.chats = chats ?? rooms.map { RoomListChat<Item>.room($0) }
        self.isLoading = isLoading
        self.imageLoader = imageLoader
        self.usesStack = usesStack
        self.filter = filter
        self.search = search
        self.loadMore = loadMore
        self.chatService = chatService
        self.roomOutsideList = roomOutsideList
        self.sync = sync
        self.openRequest = openRequest
        self.banner = banner
        self.rail = rail
        self.reportDrawerFrame = reportDrawerFrame
        self.holdsEveryFavourite = holdsEveryFavourite
        self.mergedChats = mergedChats
        self.roomDetail = roomDetail
        _drawer = State(initialValue: drawer)
        _actionRunner = State(initialValue: actionRunner ?? RoomListActionRunner())
        _path = State(initialValue: usesStack ? openedRoomID.map { [$0] } ?? [] : [])
        _selection = State(initialValue: usesStack ? nil : openedRoomID)
    }

    var body: some View {
        Group {
            if usesStack {
                NavigationStack(path: $path) {
                    roomList(selection: nil)
                        .navigationDestination(for: String.self) { roomID in
                            detail(for: roomID)
                        }
                }
                .overlay {
                    if let rail {
                        RoomListDrawerOverlay(
                            rail: rail,
                            drawer: $drawer,
                            imageLoader: imageLoader,
                            reportPanelFrame: reportDrawerFrame
                        )
                    }
                }
                // MATRIX-298: the drawer covers the list's banner place.
                .overlay {
                    if drawer.isShown {
                        Color.clear.inAppMessages(at: .drawer)
                    }
                }
                // Only at the root of the stack: with a room open, the
                // edge swipe is the system Back gesture.
                .gesture(
                    RoomListDrawerEdgePan(
                        isEnabled: RoomListDrawerEdgePan.isEnabled(
                            hasRail: rail != nil,
                            isAtRoot: path.isEmpty,
                            isSearchPresented: isSearchPresented,
                            isDrawerOpen: drawer.isOpen
                        ),
                        drawer: $drawer,
                        reduceMotion: reduceMotion
                    )
                )
            } else {
                NavigationSplitView {
                    roomList(selection: $selection)
                } detail: {
                    if let selection {
                        NavigationStack {
                            detail(for: selection)
                        }
                        // A new selection is a new view tree: the old room's
                        // detail state is released, as the Mac drops its
                        // `LiveTimeline` when the selection changes.
                        .id(selection)
                    } else {
                        ContentUnavailableView(
                            "No Room Selected",
                            systemImage: "bubble.left.and.bubble.right",
                            description: Text("Select a room or direct message.")
                        )
                        .inAppMessages(at: .emptyDetail)
                    }
                }
            }
        }
        .sheet(isPresented: $showsSettings) {
            SettingsView()
        }
        .onChange(of: openChat, initial: true) {
            inAppMessages?.showChat(openChat)
        }
        .onChange(of: openRequest) {
            guard let openRequest else { return }
            open(openRequest.roomID)
        }
    }

    /// The chat that the shell shows, for the in-app banner's rule
    /// (MATRIX-298). Nil: the list only.
    private var openChat: ChatSelection? {
        (usesStack ? path.last : selection).map { mergedChats?.selection($0) ?? .room($0) }
    }

    /// Opens a room for a Matrix link (MATRIX-257): its merged chat when it
    /// is a member (MATRIX-280). The search field closes, so the chat shows
    /// over the list. Settings closes too (MATRIX-298). With nil, the list
    /// shows.
    private func open(_ roomID: String?) {
        showsSettings = false
        isSearchPresented = false
        drawer.close()
        guard let roomID else {
            path = []
            selection = nil
            return
        }
        let chatID = mergedChats?.chatShowing(roomID) ?? roomID
        if usesStack {
            path = RoomLinkOpening.path(path, opening: chatID)
        } else {
            selection = chatID
        }
    }

    /// Opens a chat of the list that is not a link: a tile of the pinned
    /// grid (MATRIX-305). A second tap during the push does nothing.
    private func openFromList(_ chatID: String) {
        if usesStack {
            if path.isEmpty { path = [chatID] }
        } else {
            selection = chatID
        }
    }

    private func roomList(selection: Binding<String?>?) -> some View {
        let shownFilter = filter?.wrappedValue ?? .inbox
        let searchResults = search?.results(query)
        let bannerScrolls = typeSize.isAccessibilitySize
        return searchable(
            RoomListView(
                chats: chats,
                searchResults: searchResults,
                chatShowing: { [mergedChats] roomID in mergedChats?.chatShowing(roomID) ?? roomID },
                isLoading: isLoading,
                imageLoader: imageLoader,
                selection: selection,
                banner: bannerScrolls ? banner : nil,
                filter: shownFilter,
                loadMore: loadMore,
                service: chatService,
                actionRunner: actionRunner,
                countsFavourites: holdsEveryFavourite
                    && RoomListFavouriteMemory.isCounted(filter: shownFilter, rail: rail?.selection.wrappedValue),
                openChat: openFromList
            )
            // MATRIX-298: which chats the list shows, for the in-app
            // banner's rule, and the banner's place.
            .onChange(of: ListedChats(rowIDs: Set(chats.map(\.id)), showsSearchResults: searchResults != nil), initial: true) { _, list in
                inAppMessages?.showList(rowIds: list.rowIDs, showsSearchResults: list.showsSearchResults)
            }
            .inAppMessages(on: .chatList)
            // MATRIX-242, MATRIX-299, MATRIX-306: chrome under the rows, not
            // a row. No spacing, so an empty bar takes no space.
            .safeAreaBar(edge: .bottom, spacing: 0) {
                RoomListMessages(runner: actionRunner, service: chatService, sync: sync)
            }
            // MATRIX-274: the banner is a bar of the list's own screen,
            // inside the navigation container, so it sits under the
            // navigation bar and pushes the rows down. Rows that scroll
            // under it get the bar's scroll edge effect. At the accessibility
            // text sizes it is a row of the list (MATRIX-319).
            .safeAreaBar(edge: .top, spacing: 0) {
                bannerScrolls ? nil : banner
            }
            .navigationTitle(shownFilter.iosListTitle(railName: rail?.name))
            .toolbar {
                RoomListToolbar(
                    usesStack: usesStack,
                    rail: rail,
                    filter: filter,
                    hasSearch: search != nil,
                    openDrawer: {
                        withAnimation(RoomListDrawerMotion.settle(reduceMotion: reduceMotion)) {
                            drawer.open()
                        }
                    },
                    openSettings: { showsSettings = true }
                )
            }
        )
    }

    /// The list with the search field, when the shell has a search. On
    /// iPhone the field is in the bottom bar (`RoomListToolbar`); on iPad it
    /// stays where the system puts it.
    @ViewBuilder
    private func searchable(_ list: some View) -> some View {
        if let search {
            list
                .searchable(text: $query, isPresented: $isSearchPresented, prompt: "Search chats")
                .onChange(of: isSearchPresented) {
                    search.setActive(isSearchPresented)
                    inAppMessages?.showSearch(isSearchPresented)
                }
            #if DEBUG
                .roomListFixtureLaunchAction("-RoomListFixtureSearch") { isSearchPresented = true }
            #endif
        } else {
            list
        }
    }

    /// The detail of a chat ID: the merged chat screen for a merged chat
    /// (MATRIX-280), else the room's.
    private func detail(for chatID: String) -> some View {
        Group {
            if let mergedChats, let mergeId = mergedChats.mergeId(chatID) {
                mergedChats.detail(mergeId)
            } else {
                RoomDetailHost(roomID: chatID, rooms: rooms, roomOutsideList: roomOutsideList, content: roomDetail)
            }
        }
        .environment(\.closeRoom, closeAction(for: chatID))
        .inAppMessages(on: .chat(mergedChats?.selection(chatID) ?? .room(chatID)))
    }

    /// Closes `roomID` if it is still the open room: pops it off the iPhone
    /// stack, or clears the iPad selection (MATRIX-104).
    private func closeAction(for roomID: String) -> CloseRoomAction {
        let path = $path
        let selection = $selection
        return CloseRoomAction {
            path.wrappedValue = RoomClosing.path(path.wrappedValue, closing: roomID)
            selection.wrappedValue = RoomClosing.selection(selection.wrappedValue, closing: roomID)
        }
    }
}

/// What the chat list shows, for the in-app banner's rule (MATRIX-298).
private struct ListedChats: Equatable {
    let rowIDs: Set<String>
    let showsSearchResults: Bool
}

/// Which list item an open room's detail shows.
enum RoomDetailResolution {
    /// The room for `roomID`: the current list item, else the item the detail
    /// opened with.
    ///
    /// The fallback keeps an open room open while the room list service moves
    /// or briefly drops it (a `clear` then `append`). The Mac resolves the
    /// room once, when it is selected, and keeps it until the selection
    /// changes; this matches that. A room id that was never in the list
    /// resolves to nil.
    @MainActor
    static func room<Item: RoomListItem>(withID roomID: String, in rooms: [Item], opened: Item?) -> Item? {
        rooms.first { $0.id == roomID } ?? opened.flatMap { $0.id == roomID ? $0 : nil }
    }
}

/// One open room's detail: the content for its list item, or the
/// placeholder when the room id is not in the list.
///
/// MATRIX-247: a search result can name a room that is not in the list (a
/// later page, Low Priority while the list shows the Inbox, or (MATRIX-248)
/// an archived or snoozed chat). The host
/// then asks `roomOutsideList` once, and keeps the item while the room is
/// open.
private struct RoomDetailHost<Item: RoomListItem, Content: View>: View {
    let roomID: String
    let rooms: [Item]
    let roomOutsideList: (@MainActor (String) -> Item?)?
    let content: (Item) -> Content

    @State private var opened: Item?
    @State private var askedOutsideList = false

    var body: some View {
        if let room = RoomDetailResolution.room(withID: roomID, in: rooms, opened: opened) {
            content(room)
                .onAppear {
                    if opened == nil { opened = room }
                }
        } else if let roomOutsideList, !askedOutsideList {
            Color(.systemBackground)
                .onAppear {
                    askedOutsideList = true
                    opened = roomOutsideList(roomID)
                }
        } else {
            RoomDetailPlaceholder()
        }
    }
}

/// Shown for a room id that is not in the room list: the room was left or
/// forgotten before it opened.
struct RoomDetailPlaceholder: View {
    var body: some View {
        ContentUnavailableView(
            "Room Not Available",
            systemImage: "text.bubble",
            description: Text("This room is no longer in your room list.")
        )
        .navigationBarTitleDisplayMode(.inline)
        .accessibilityIdentifier("roomDetailPlaceholder")
    }
}

/// The merged chats of the navigation shell (MATRIX-280).
struct RoomListMergedChats {
    /// The selection that shows a chat ID: `.merged` for a merged chat's ID
    /// or a member room's ID, else `.room`
    /// (`MergedChatSelection.selection(forItemId:document:)`).
    let selection: @MainActor (String) -> ChatSelection
    /// The merged chat screen for a merged chat's ID.
    let detail: @MainActor (String) -> AnyView

    /// The merged chat's ID that `chatID` shows, or nil for a room.
    @MainActor
    func mergeId(_ chatID: String) -> String? {
        selection(chatID).mergedChatId
    }

    /// The chat ID that shows `chatID`: its merged chat's ID, else itself.
    @MainActor
    func chatShowing(_ chatID: String) -> String {
        selection(chatID).itemId
    }
}
