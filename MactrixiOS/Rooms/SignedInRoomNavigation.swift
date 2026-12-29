import Core
import MatrixRustSDK
import Models
import OSLog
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
/// MATRIX-248: the list follows the shared inbox state and merged chats,
/// through the rules the Mac sidebar calls (`MatrixClient.visibleChatList`,
/// `ChatListFilter.narrowingRoomIds(rail:client:)`). Archived and snoozed
/// chats leave the Inbox and Low Priority and show under their own filters.
/// A merged chat is one row.
///
/// MATRIX-306: the rows archive and snooze a chat, and the app writes the
/// phone's or the iPad's own event (`InboxStateModel`).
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
/// MATRIX-287: a tap on a notification opens its chat, and for a message in
/// a thread, the thread, through the Matrix link path. The tap waits in the
/// app model until this scene is active, the session's store knows the
/// room, and the merged chats are read (`NotificationOpenRoute`).
///
/// MATRIX-298: while the app is open, a message push shows as a banner in the
/// app and not as a notification. The shell holds its scene's banner
/// (`InAppMessageScene`), and each screen draws it (`inAppMessages(on:)`). A
/// tap takes the notification tap's path, in the scene that the user tapped.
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
    /// A notification tap that no scene opened yet (MATRIX-287). The shell
    /// opens it when it can decide it.
    @Binding var notificationOpen: NotificationOpenInbox
    /// The verification and recovery banner over the room list (MATRIX-274).
    let banner: SessionSecurityBanner?
    /// Starts sync again, for the sync line's Retry.
    let retrySync: @MainActor () async -> Void

    @State private var linkNavigator: MatrixLinkNavigator
    @State private var inAppMessages = InAppMessageScene()

    init(
        matrixClient: MatrixClient,
        sentURL: Binding<URL?>,
        notificationOpen: Binding<NotificationOpenInbox>,
        banner: SessionSecurityBanner?,
        retrySync: @escaping @MainActor () async -> Void
    ) {
        self.matrixClient = matrixClient
        _sentURL = sentURL
        _notificationOpen = notificationOpen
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
    /// How the actions of the list and of the drawer ended.
    @State private var actionRunner = RoomListActionRunner()
    /// The scene's window, for the feedback form (MATRIX-331).
    @State private var window = WeakWindow()

    var body: some View {
        let imageLoader = RoomListImageLoader(matrixClient: matrixClient)
        // Read here, so a new directory renders the shell again.
        let directory = directory
        let merges = matrixClient.mergedChats?.document ?? MergedChatDocument()
        let inbox = matrixClient.inbox?.document ?? InboxStateDocument()
        let paging = favouritePaging
        RoomNavigationShell(
            rooms: matrixClient.rooms,
            chats: chats,
            isLoading: RoomListLoading.showsPlaceholder(
                matrixClient.roomListServiceState,
                hasRun: matrixClient.roomListHasRun
            ),
            imageLoader: imageLoader,
            filter: filter,
            search: RoomListSearch(
                results: { query in
                    directory.flatMap { ChatListSearch.results(in: $0.rooms, query: query, merges: merges, inbox: inbox) }
                },
                setActive: { isSearching = $0 }
            ),
            loadMore: matrixClient.loadMoreRooms,
            chatService: .live(matrixClient),
            roomOutsideList: roomOutsideList,
            sync: RoomListSync(
                line: matrixClient.syncStatusLine,
                isFirstLoad: !matrixClient.roomListHasRun,
                syncHasRun: matrixClient.syncHasRun,
                retry: retrySync
            ),
            openRequest: linkNavigator.roomRequest,
            banner: banner,
            rail: rail,
            holdsEveryFavourite: paging.isComplete,
            mergedChats: mergedChats(imageLoader: imageLoader),
            actionRunner: actionRunner
        ) { sidebarRoom in
            LiveRoomScreen(sidebarRoom: sidebarRoom, imageLoader: imageLoader)
        }
        .environment(\.inAppMessageScene, inAppMessages)
        .environment(\.matrixLinkNavigator, linkNavigator)
        .environment(\.openURL, linkNavigator.openURLAction)
        // MATRIX-331: the Settings row and a shake in this scene's window
        // open the feedback form.
        .modifier(FeedbackOpening(window: window) { sendFeedback() })
        .onChange(of: sentURL, initial: true) {
            guard let sentURL else { return }
            self.sentURL = nil
            linkNavigator.openSentURL(sentURL)
        }
        // MATRIX-287: a notification tap, decided again when what it waits
        // for changes.
        .onChange(of: notificationOpen.tapID, initial: true) {
            openNotification()
        }
        .onChange(of: inAppMessages.opened.tapID) {
            openNotification()
        }
        // MATRIX-298: the tapped room is new, and sync has not brought it.
        .task(id: inAppMessages.opened.roomWaitID) {
            await waitForTappedRoom()
        }
        .onChange(of: RoomListLoading.isLoading(matrixClient.roomListServiceState)) {
            openNotification()
        }
        .onChange(of: matrixClient.mergedChats?.hasRead) {
            openNotification()
        }
        .onChange(of: storedFilter, initial: true) {
            applyFilter()
        }
        // MATRIX-248: an archive, a snooze, or a merge, on any device, changes
        // the rooms that Archived and Snoozed narrow the SDK list to.
        .onChange(of: narrowingRoomIds) {
            applyFilter()
        }
        // MATRIX-305: the pinned grid holds every favourite.
        .task(id: paging) {
            await paging.loadPage(matrixClient.loadMoreRooms)
        }
        // MATRIX-277: the rooms' parent spaces, for the rail's spaces and
        // the space filter, as the Mac sidebar reads them: once per room,
        // new rooms as they come.
        .task(id: matrixClient.railChatIds.count) {
            matrixClient.loadRoomAccounts(matrixClient.rooms.map(\.id) + matrixClient.railChatIds.sorted())
        }
        .onChange(of: scenePhase, initial: true) {
            inAppMessages.phase = scenePhase.inAppMessagePhase
        }
        .onChange(of: scenePhase) {
            guard scenePhase == .active else { return }
            applyFilter()
            openNotification()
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
        .onAppear {
            matrixClient.notifications.inAppMessages.add(inAppMessages)
        }
        .onDisappear {
            matrixClient.notifications.inAppMessages.remove(inAppMessages)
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
            detail: { mergeId in
                AnyView(MergedChatScreen(mergeId: mergeId, imageLoader: imageLoader))
            }
        )
    }

    /// The scene's stored rail selection.
    private var railSelection: ChatListRailFilter {
        ChatListRailFilter(storageValue: storedRail)
    }

    /// The list's rows: the shared chat list (the Mac sidebar's rule) for
    /// the scene's rail selection and filter. MATRIX-305: the times follow
    /// the observed clock, so they change when the day changes.
    ///
    /// MATRIX-277: the Inbox leaves out the chats of labels hidden from the
    /// Inbox, as on the Mac: the drawer reaches them under their label.
    /// MATRIX-248 kept them, when the phone had no other list for them.
    ///
    /// MATRIX-253: each row shows its saved draft ("Draft: …"), and the
    /// Drafts filter keeps the chats with one, as on the Mac (MATRIX-224).
    private var chats: [RoomListChat<SidebarRoom>] {
        let now = CurrentDay.shared.observedNow
        let filter = ChatListFilter.iosChoice(restoring: storedFilter)
        let visible = matrixClient.visibleChatList(
            entries: matrixClient.chatListEntries(rooms: matrixClient.chatRooms, now: now),
            rail: matrixClient.resolvedRailFilter(railSelection),
            filter: filter,
            labels: matrixClient.labels?.document ?? ChatLabelDocument(),
            now: now
        )
        .withDrafts(matrixClient.composerDrafts.drafts)
        .filtered(for: filter)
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

    /// The favourites that the list must hold. The Inbox leaves out the
    /// chats of hidden labels, and every list but Archived and Snoozed leaves
    /// out the archived and snoozed chats.
    private var favouritePaging: RoomListFavouritePaging {
        matrixClient.favouritePaging(
            filter: ChatListFilter.iosChoice(restoring: storedFilter),
            rail: matrixClient.resolvedRailFilter(railSelection),
            narrowing: narrowingRoomIds
        )
    }

    private func applyFilter() {
        matrixClient.setChatListFilter(ChatListFilter.iosChoice(restoring: storedFilter), labelRooms: narrowingRoomIds)
    }

    /// Opens the waiting notification tap (MATRIX-287): its chat, or the
    /// room list for a room the account does not know. Only an active scene
    /// takes the tap: the tap brings one forward. With two active scenes
    /// (iPad), the first one takes it.
    ///
    /// MATRIX-298: the tap then waits in the scene, as a tap on the scene's
    /// in-app banner does, and never takes the user out of a chat later.
    private func openNotification() {
        guard scenePhase == .active else { return }
        if let target = notificationOpen.pending {
            notificationOpen.drop()
            inAppMessages.opened.receive(target)
        }
        open(inAppMessages.takeTap { route(for: $0) })
    }

    /// Opens the tapped room when the session knows it, for a short time
    /// (MATRIX-298). The SDK's store can have a room that the list does not
    /// show, so this asks and does not observe the list.
    private func waitForTappedRoom() async {
        guard let tapID = inAppMessages.opened.roomWaitID else { return }
        let end = ContinuousClock.now + NotificationOpenInbox.roomWait
        while ContinuousClock.now < end {
            do {
                try await Task.sleep(for: .seconds(1))
            } catch {
                // Cancelled: the room opened, or the tap went.
                return
            }
            openNotification()
        }
        inAppMessages.opened.endRoomWait(of: tapID)
    }

    /// What the tap on a notification for `target` opens now.
    private func route(for target: NotificationTarget) -> NotificationOpenRoute {
        let merges = matrixClient.mergedChats
        return NotificationOpenRoute.make(
            target: target,
            knowsRoom: knowsRoom(target.roomId),
            hasReadMergedChats: merges?.hasRead ?? false,
            isRoomListLoaded: !RoomListLoading.isLoading(matrixClient.roomListServiceState),
            document: merges?.document ?? MergedChatDocument(),
            screen: inAppMessages.screen
        )
    }

    private func open(_ route: NotificationOpenRoute?) {
        guard let route else { return }
        Logger.roomList.info("notification tap: \(String(describing: route), privacy: .private)")
        switch route {
        case let .open(chat, focus): linkNavigator.open(chat, focus: focus)
        case .roomList: linkNavigator.openRoomList()
        case .wait: break
        }
    }

    /// Whether the session knows `roomID`: a room of the list, or a room in
    /// the SDK's store that the list has not delivered.
    private func knowsRoom(_ roomID: String) -> Bool {
        matrixClient.rooms.contains { $0.id == roomID } || (try? matrixClient.client?.getRoom(roomId: roomID)) != nil
    }

    /// A search result outside the loaded list: the Mac's fallback for a
    /// room that the room list has not delivered (`MainView`).
    private func roomOutsideList(_ roomID: String) -> SidebarRoom? {
        (try? matrixClient.client?.getRoom(roomId: roomID)).map(SidebarRoom.init(room:))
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

private extension SignedInRoomNavigation {
    /// The rail choices (MATRIX-277): the Mac rail's items and badges, with
    /// the selection resolved as the Mac resolves it.
    var rail: RoomListRail {
        RoomListRail(
            spaces: matrixClient.railSpaces,
            labels: matrixClient.labels?.document.labels ?? [],
            labelBadges: matrixClient.railLabelBadges,
            selection: Binding(
                get: { matrixClient.resolvedRailFilter(ChatListRailFilter(storageValue: storedRail)) },
                set: { storedRail = $0.storageValue }
            ),
            name: matrixClient.railFilterName(railSelection),
            marking: RoomListRailMarking(
                unread: { [matrixClient, filter = ChatListFilter.iosChoice(restoring: storedFilter)] choice in
                    matrixClient.railUnreadGroup(of: choice, filter: filter)
                },
                markAsRead: matrixClient.markAsRead,
                runner: actionRunner
            )
        )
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

    /// Whether an empty list shows the placeholder rows (MATRIX-297): until
    /// the room list ran one time. Else the filter's empty state shows.
    ///
    /// `error` and `terminated` load too. When sync restarts, the SDK
    /// reports that sync runs at once, and the room list keeps its old state
    /// until the first good response. The sync line tells why a load is long
    /// (`RoomListSync.shownLine`).
    ///
    /// - Parameter hasRun: whether the room list ran before
    ///   (`MatrixClient.roomListHasRun`). Its empty list is then a result,
    ///   also while sync restarts.
    static func showsPlaceholder(_ state: RoomListServiceState?, hasRun: Bool) -> Bool {
        !hasRun && state != .running
    }
}

private extension ScenePhase {
    /// The phase as the in-app banner's rule reads it (MATRIX-298).
    var inAppMessagePhase: InAppMessageScene.Phase {
        switch self {
        case .active: .active
        case .inactive: .inactive
        case .background: .background
        @unknown default: .inactive
        }
    }
}

/// MATRIX-331: the feedback form of the scene.
extension SignedInRoomNavigation {
    /// Opens the feedback form over the screen in front (MATRIX-331).
    private func sendFeedback() {
        guard let window = window.window, let account = matrixClient.feedbackAccount else { return }
        FeedbackPresenter.present(in: window, context: feedbackContext(in: window), account: account)
    }

    /// What the scene shows: the screen of the in-app banner's rule, the
    /// list filter and rail, the size class, and the sync state.
    private func feedbackContext(in window: UIWindow) -> FeedbackContext {
        let screen: FeedbackContext.Screen
        var roomID: String?
        var threadRootID: String?
        switch inAppMessages.screen {
        case .chatList:
            screen = .chatList
        case let .chat(.room(id)):
            screen = .room
            roomID = id
        case .chat(.merged):
            screen = .mergedChat
        case let .thread(roomId, rootEventId):
            screen = .thread
            roomID = roomId
            threadRootID = rootEventId
        case .settings:
            screen = .settings
        }
        return FeedbackContext(
            screen: screen,
            roomID: roomID.map(AnalyticsID.init),
            threadRootID: threadRootID.map(AnalyticsID.init),
            filter: ChatListFilter.iosChoice(restoring: storedFilter),
            rail: railSelection,
            sizeClass: window.traitCollection.horizontalSizeClass == .compact ? .compact : .regular,
            syncState: matrixClient.feedbackSyncState
        )
    }
}
