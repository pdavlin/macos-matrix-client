import Core
import MatrixRustSDK
import Models
import SwiftUI
import UI
import UIKit

/// The signed-in navigation shell over Core's live room list. A room opens
/// as its live timeline and composer (MATRIX-102).
///
/// MATRIX-247: the list reaches every chat. The search field searches every
/// joined room through a `QuickSwitcherRoomDirectory`, as ⌘K does on the
/// Mac; the directory lives while the search field is open. The toolbar menu
/// switches the client's list between the Inbox and Low Priority. The last
/// row of the list loads the next page of rooms.
///
/// MATRIX-248: the list follows the Mac's inbox state and merged chats,
/// through the rules the Mac sidebar calls (`MatrixClient.visibleChatList`,
/// `ChatListFilter.narrowingRoomIds(rail:client:)`). Archived and snoozed
/// chats leave the Inbox and Low Priority and show under their own filters.
/// A merged chat is one row that opens its newest member room. The phone
/// has no Archive or Snooze action: it shows what the Mac writes.
///
/// MATRIX-242: the list shows the client's sync line, with Retry.
///
/// MATRIX-257: a tap on a Matrix link in a message body opens the room, or
/// the room at the event (`MatrixLinkNavigator`). So does a `matrix:` URI
/// that another app sends.
struct SignedInRoomNavigation: View {
    let matrixClient: MatrixClient
    /// A `matrix:` URI that the system sent the app, or nil. The shell opens
    /// it and sets it to nil.
    @Binding var sentURL: URL?
    /// Starts sync again, for the sync line's Retry.
    let retrySync: @MainActor () async -> Void

    @State private var linkNavigator: MatrixLinkNavigator

    init(matrixClient: MatrixClient, sentURL: Binding<URL?>, retrySync: @escaping @MainActor () async -> Void) {
        self.matrixClient = matrixClient
        _sentURL = sentURL
        self.retrySync = retrySync
        _linkNavigator = State(initialValue: MatrixLinkNavigator(client: matrixClient))
    }

    @Environment(\.scenePhase) private var scenePhase

    /// This scene's list filter, as the Mac keeps one per window. The
    /// client has one list for every scene, so a scene applies its filter
    /// when the filter changes and when the scene becomes active.
    @SceneStorage("chatListFilter") private var storedFilter = ChatListFilter.inbox.rawValue

    @State private var isSearching = false
    @State private var directory: QuickSwitcherRoomDirectory?

    var body: some View {
        let imageLoader = RoomListImageLoader(matrixClient: matrixClient)
        // Read here, so a new directory renders the shell again.
        let directory = directory
        let merges = matrixClient.mergedChats?.document ?? MergedChatDocument()
        let inbox = matrixClient.inbox?.document ?? InboxStateDocument()
        RoomNavigationShell(
            rooms: matrixClient.rooms,
            chats: chats,
            isLoading: RoomListLoading.isLoading(matrixClient.roomListServiceState),
            imageLoader: imageLoader,
            filter: filter,
            search: RoomListSearch(
                results: { query in
                    directory.flatMap { ChatListSearch.results(in: $0.rooms, query: query, merges: merges, inbox: inbox) }
                },
                setActive: { isSearching = $0 }
            ),
            loadMore: matrixClient.loadMoreRooms,
            roomOutsideList: roomOutsideList,
            sync: RoomListSync(line: matrixClient.syncStatusLine, retry: retrySync),
            openRequest: linkNavigator.roomRequest
        ) { sidebarRoom in
            LiveRoomScreen(sidebarRoom: sidebarRoom, imageLoader: imageLoader)
        }
        .environment(\.matrixLinkNavigator, linkNavigator)
        .environment(\.openURL, linkNavigator.openURLAction)
        .onChange(of: sentURL, initial: true) {
            guard let sentURL else { return }
            self.sentURL = nil
            linkNavigator.openSentURL(sentURL)
        }
        .onChange(of: storedFilter, initial: true) {
            applyFilter()
        }
        // MATRIX-248: an archive, a snooze, or a merge on the Mac changes
        // the rooms that Archived and Snoozed narrow the SDK list to.
        .onChange(of: narrowingRoomIds) {
            applyFilter()
        }
        .onChange(of: scenePhase) {
            guard scenePhase == .active else { return }
            applyFilter()
            // MATRIX-248: merged chats and inbox states have no change
            // listener. The Mac reads them again when a window becomes
            // active; the phone does when the scene becomes active. The
            // bookmarks too, for the timeline's bookmark mark (MATRIX-254).
            Task {
                await matrixClient.mergedChats?.refresh()
                await matrixClient.inbox?.refresh()
                await matrixClient.bookmarks?.refresh()
            }
        }
        .task(id: isSearching) {
            await updateDirectory()
        }
        .onDisappear {
            self.directory?.stop()
        }
    }

    private var filter: Binding<ChatListFilter> {
        Binding(
            get: { ChatListFilter.iosChoice(restoring: storedFilter) },
            set: { storedFilter = $0.rawValue }
        )
    }

    /// The list's rows: the shared chat list (the Mac sidebar's rule) for
    /// the scene's filter, with no rail.
    ///
    /// iOS has no label rail, so the Inbox keeps the chats of labels that
    /// are hidden from the Mac's Inbox: the phone has no other list to
    /// reach them from (MATRIX-248).
    private var chats: [RoomListChat<SidebarRoom>] {
        let visible = matrixClient.visibleChatList(
            entries: matrixClient.chatListEntries(rooms: matrixClient.chatRooms),
            rail: .inbox,
            filter: ChatListFilter.iosChoice(restoring: storedFilter),
            labels: ChatLabelDocument()
        )
        return RoomListChats.make(from: visible.ordered, rooms: matrixClient.rooms)
    }

    /// The rooms the SDK list is narrowed to for the scene's filter: the
    /// archived or the snoozed rooms, or nil for the Inbox and Low
    /// Priority. The Mac sidebar's rule, with no rail.
    private var narrowingRoomIds: [String]? {
        ChatListFilter.iosChoice(restoring: storedFilter).narrowingRoomIds(rail: nil, client: matrixClient)
    }

    private func applyFilter() {
        matrixClient.setChatListFilter(ChatListFilter.iosChoice(restoring: storedFilter), labelRooms: narrowingRoomIds)
    }

    /// A search result outside the loaded list: the Mac's fallback for a
    /// room that the room list has not delivered (`MainView`).
    private func roomOutsideList(_ roomID: String) -> SidebarRoom? {
        (try? matrixClient.client.getRoom(roomId: roomID)).map(SidebarRoom.init(room:))
    }

    /// Opens a new directory when the search field opens, and closes it when
    /// the field closes, as the Mac makes one per ⌘K sheet.
    private func updateDirectory() async {
        directory?.stop()
        directory = nil
        guard isSearching else { return }
        let directory = QuickSwitcherRoomDirectory()
        self.directory = directory
        directory.seed(sidebarRooms: matrixClient.rooms)
        guard let roomListService = matrixClient.roomListService else { return }
        await directory.start(roomListService: roomListService)
        // The field closed while the list opened: the next task already
        // ran, so close this directory here.
        if Task.isCancelled { directory.stop() }
    }
}

/// The chat search the shell offers (MATRIX-247). The app searches every
/// joined room; tests and previews pass fixed results.
struct RoomListSearch {
    /// The results for a query, best first, or nil to show the list.
    let results: @MainActor (String) -> [QuickSwitcherRoom]?
    /// Called with true when the search field opens, false when it closes.
    let setActive: @MainActor (Bool) -> Void
}

/// Whether an empty room list means "still loading" or "no rooms".
enum RoomListLoading {
    static func isLoading(_ state: RoomListServiceState?) -> Bool {
        switch state {
        case .running, .error, .terminated:
            false
        case .initial, .settingUp, .recovering, nil:
            true
        }
    }
}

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
    /// The item for a room that is not in `rooms`, for a picked search
    /// result. Nil: such a room shows the placeholder.
    private let roomOutsideList: (@MainActor (String) -> Item?)?
    /// The sync line under the list (MATRIX-242). Nil: no line.
    private let sync: RoomListSync?
    /// A room that a Matrix link opens (MATRIX-257). Each new request opens
    /// its room: pushed on iPhone (`RoomLinkOpening`), selected on iPad.
    private let openRequest: RoomOpenRequest?
    private let roomDetail: (Item) -> RoomDetail

    @State private var selection: String?
    @State private var path: [String]
    @State private var showsSettings = false
    @State private var query = ""
    @State private var isSearchPresented = false

    /// - Parameters:
    ///   - chats: The list's rows. Nil: one row per room of `rooms`.
    ///   - openedRoomID: A room to show at first appearance, as if the user
    ///     selected it. Tests use it; the app starts on the list.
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
        roomOutsideList: (@MainActor (String) -> Item?)? = nil,
        sync: RoomListSync? = nil,
        openRequest: RoomOpenRequest? = nil,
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
        self.roomOutsideList = roomOutsideList
        self.sync = sync
        self.openRequest = openRequest
        self.roomDetail = roomDetail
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
                    }
                }
            }
        }
        .sheet(isPresented: $showsSettings) {
            SettingsView()
        }
        .onChange(of: openRequest) {
            guard let openRequest else { return }
            open(openRequest.roomID)
        }
    }

    /// Opens a room for a Matrix link (MATRIX-257). The search field closes,
    /// so the room shows over the list.
    private func open(_ roomID: String) {
        isSearchPresented = false
        if usesStack {
            path = RoomLinkOpening.path(path, opening: roomID)
        } else {
            selection = roomID
        }
    }

    private func roomList(selection: Binding<String?>?) -> some View {
        let shownFilter = filter?.wrappedValue ?? .inbox
        return searchable(
            RoomListView(
                chats: chats,
                searchResults: search?.results(query),
                isLoading: isLoading,
                imageLoader: imageLoader,
                selection: selection,
                filter: shownFilter,
                loadMore: loadMore
            )
            // MATRIX-242: chrome under the rows, not a row. No spacing, so
            // the hidden line takes no space.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let sync {
                    RoomListSyncLine(sync: sync)
                }
            }
            .navigationTitle(shownFilter.iosListTitle)
            .toolbar {
                if let filter {
                    ToolbarItem(placement: .topBarLeading) {
                        RoomListFilterMenu(filter: filter)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape") {
                        showsSettings = true
                    }
                    .accessibilityIdentifier("settingsButton")
                }
            }
        )
    }

    /// The list with the search field on the list's navigation bar, when
    /// the shell has a search.
    @ViewBuilder
    private func searchable(_ list: some View) -> some View {
        if let search {
            list
                .searchable(text: $query, isPresented: $isSearchPresented, prompt: "Search chats")
                .onChange(of: isSearchPresented) {
                    search.setActive(isSearchPresented)
                }
        } else {
            list
        }
    }

    private func detail(for roomID: String) -> some View {
        RoomDetailHost(roomID: roomID, rooms: rooms, roomOutsideList: roomOutsideList, content: roomDetail)
            .environment(\.closeRoom, closeAction(for: roomID))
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

/// Closes the open room. The shell puts one in each room detail's
/// environment; outside the shell (previews, fixtures) it is nil.
struct CloseRoomAction {
    private let close: @MainActor () -> Void

    init(_ close: @escaping @MainActor () -> Void) {
        self.close = close
    }

    @MainActor
    func callAsFunction() {
        close()
    }
}

extension EnvironmentValues {
    /// The shell's action that closes the open room (MATRIX-104).
    @Entry var closeRoom: CloseRoomAction?
}

/// The navigation state after a room closes. A room that is no longer the
/// open one leaves the state as it is, so a late close (a call that returns
/// after the user moved on) never closes another room.
enum RoomClosing {
    /// The iPhone stack path: the closed room and everything pushed above it
    /// come off.
    static func path(_ path: [String], closing roomID: String) -> [String] {
        guard let index = path.firstIndex(of: roomID) else { return path }
        return Array(path[..<index])
    }

    /// The iPad selection: nil when the closed room was selected.
    static func selection(_ selection: String?, closing roomID: String) -> String? {
        selection == roomID ? nil : selection
    }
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
/// an archived or snoozed chat, or the newest member of a merged chat that
/// the list's filter does not hold). The host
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
