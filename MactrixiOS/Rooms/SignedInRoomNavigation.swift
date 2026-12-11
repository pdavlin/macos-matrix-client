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
/// A merged chat is one row. The phone has no Archive or Snooze action: it
/// shows what the Mac writes.
///
/// MATRIX-280: a merged chat opens as its merged timeline
/// (`MergedChatScreen`). A search result or a Matrix link that names a
/// member room opens the merged chat too, as on the Mac.
///
/// MATRIX-242: the list shows the client's sync line, with Retry.
///
/// MATRIX-257: a tap on a Matrix link in a message body opens the room, or
/// the room at the event (`MatrixLinkNavigator`). So does a `matrix:` URI
/// that another app sends.
///
/// MATRIX-277: the rail drawer (iPhone) and the rail menu (iPad) pick the
/// Inbox, a space, or a label, as the Mac rail does. The choice and the
/// list filter combine through the Mac sidebar's rules: the rail chooses a
/// set of chats and the list filter narrows that set.
struct SignedInRoomNavigation: View {
    let matrixClient: MatrixClient
    /// A `matrix:` URI that the system sent the app, or nil. The shell opens
    /// it and sets it to nil.
    @Binding var sentURL: URL?
    /// The verification and recovery banner over the room list (MATRIX-274).
    let banner: SessionSecurityBanner?
    /// Starts sync again, for the sync line's Retry.
    let retrySync: @MainActor () async -> Void

    @State private var linkNavigator: MatrixLinkNavigator

    init(
        matrixClient: MatrixClient,
        sentURL: Binding<URL?>,
        banner: SessionSecurityBanner?,
        retrySync: @escaping @MainActor () async -> Void
    ) {
        self.matrixClient = matrixClient
        _sentURL = sentURL
        self.banner = banner
        self.retrySync = retrySync
        _linkNavigator = State(initialValue: MatrixLinkNavigator(client: matrixClient))
    }

    @Environment(\.scenePhase) private var scenePhase

    /// This scene's list filter, as the Mac keeps one per window. The
    /// client has one list for every scene, so a scene applies its filter
    /// when the filter changes and when the scene becomes active.
    @SceneStorage("chatListFilter") private var storedFilter = ChatListFilter.inbox.rawValue
    /// This scene's rail selection (MATRIX-277), as the Mac keeps one per
    /// window.
    @SceneStorage("chatListRail") private var storedRail = ChatListRailFilter.inbox.storageValue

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
            openRequest: linkNavigator.roomRequest,
            banner: banner,
            rail: rail,
            mergedChats: mergedChats(imageLoader: imageLoader)
        ) { sidebarRoom in
            LiveRoomScreen(sidebarRoom: sidebarRoom, imageLoader: imageLoader)
                .reportsOpenChat(.room(sidebarRoom.id), to: matrixClient.notifications)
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
        // MATRIX-277: the rooms' parent spaces, for the rail's spaces and
        // the space filter, as the Mac sidebar reads them: once per room,
        // new rooms as they come.
        .task(id: matrixClient.railChatIds.count) {
            matrixClient.loadRoomAccounts(matrixClient.rooms.map(\.id) + matrixClient.railChatIds.sorted())
        }
        .onChange(of: scenePhase) {
            guard scenePhase == .active else { return }
            applyFilter()
            // MATRIX-248: merged chats and inbox states have no change
            // listener. The Mac reads them again when a window becomes
            // active; the phone does when the scene becomes active. The
            // bookmarks too, for the timeline's bookmark mark (MATRIX-254),
            // and the labels, for the rail (MATRIX-277).
            Task {
                await matrixClient.labels?.refresh()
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

    /// The merged chats of the account data, read when the shell resolves
    /// a chat ID (MATRIX-280).
    private func mergedChats(imageLoader: RoomListImageLoader) -> RoomListMergedChats {
        RoomListMergedChats(
            selection: { [matrixClient] chatID in
                MergedChatSelection.selection(
                    forItemId: chatID,
                    document: matrixClient.mergedChats?.document ?? MergedChatDocument()
                )
            },
            detail: { [matrixClient] mergeId in
                AnyView(
                    MergedChatScreen(mergeId: mergeId, imageLoader: imageLoader)
                        .reportsOpenChat(.merged(mergeId), to: matrixClient.notifications)
                )
            }
        )
    }

    /// The scene's stored rail selection.
    private var railSelection: ChatListRailFilter {
        ChatListRailFilter(storageValue: storedRail)
    }

    /// The rail choices (MATRIX-277): the Mac rail's items and badges, with
    /// the selection resolved as the Mac resolves it.
    private var rail: RoomListRail {
        RoomListRail(
            spaces: matrixClient.railSpaces,
            labels: matrixClient.labels?.document.labels ?? [],
            labelBadges: matrixClient.railLabelBadges,
            selection: Binding(
                get: { matrixClient.resolvedRailFilter(ChatListRailFilter(storageValue: storedRail)) },
                set: { storedRail = $0.storageValue }
            ),
            name: matrixClient.railFilterName(railSelection)
        )
    }

    /// The list's rows: the shared chat list (the Mac sidebar's rule) for
    /// the scene's rail selection and filter.
    ///
    /// MATRIX-277: the Inbox leaves out the chats of labels hidden from the
    /// Inbox, as on the Mac: the drawer reaches them under their label.
    /// MATRIX-248 kept them, when the phone had no other list for them.
    private var chats: [RoomListChat<SidebarRoom>] {
        let visible = matrixClient.visibleChatList(
            entries: matrixClient.chatListEntries(rooms: matrixClient.chatRooms),
            rail: matrixClient.resolvedRailFilter(railSelection),
            filter: ChatListFilter.iosChoice(restoring: storedFilter),
            labels: matrixClient.labels?.document ?? ChatLabelDocument()
        )
        return RoomListChats.make(from: visible.ordered, rooms: matrixClient.rooms)
    }

    /// The rooms the SDK list is narrowed to for the scene's rail selection
    /// and filter: the space's or the label's rooms, and for Archived and
    /// Snoozed only those among them. Nil for the Inbox with the Inbox or
    /// Low Priority filter. The Mac sidebar's rule.
    private var narrowingRoomIds: [String]? {
        ChatListFilter.iosChoice(restoring: storedFilter).narrowingRoomIds(
            rail: matrixClient.railNarrowingRoomIds(railSelection),
            client: matrixClient
        )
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

private extension View {
    /// MATRIX-284: tells the notification delegate that this chat is on
    /// screen, so a push for it shows no banner while the app is in the
    /// foreground.
    func reportsOpenChat(_ chat: ChatSelection, to notifications: MatrixNotifications) -> some View {
        onAppear { notifications.chatDidAppear(chat) }
            .onDisappear { notifications.chatDidDisappear(chat) }
    }
}
