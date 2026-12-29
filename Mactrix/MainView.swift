import Core
import MatrixRustSDK
import Models
import OSLog
import SwiftUI
import UI
import Utils

struct MainView: View {
    @Environment(AppState.self) var appState

    @SceneStorage("MainView.windowState")
    private var windowState: WindowState = .init()

    /// MATRIX-175: the last state of a main window, in the app's defaults.
    /// It does not depend on macOS window restoration, which discards the
    /// `SceneStorage` value at quit with the default system setting.
    private static let stateStore = WindowStateStore()
    /// MATRIX-175: one value for the app session. It says which main window
    /// starts from the saved state.
    private static var launchRestore = LaunchWindowRestore()
    /// Whether this window took its first state (MATRIX-175).
    @State private var didTakeFirstState = false

    @State private var showWelcomeSheet: Bool = false
    /// The ⌘K quick switcher (MATRIX-114), toggled from the Go menu.
    @State private var showQuickSwitcher: Bool = false
    /// The Bookmarks list (MATRIX-208), toggled from Go > Bookmarks (⇧⌘B).
    @State private var showBookmarks: Bool = false

    @ViewBuilder var details: some View {
        switch windowState.selectedScreen {
        case .joinedRoom(timeline: let timeline):
            ChatView(timeline: timeline).id(timeline.room.id)
        case .previewRoom(let room):
            UI.RoomPreviewView(
                preview: room.info(),
                imageLoader: appState.matrixClient,
                actions: appState.matrixClient?.roomPreviewActions(forRoomWithId: room.info().roomId, windowState: windowState)
            )
        case .newRoom:
            UI.CreateRoomScreen(onSubmit: { params in
                guard let matrixClient = appState.matrixClient else { return }
                let newRoom = try await matrixClient.liveClient().createRoom(request: params.asMatrixRequest)
                // MATRIX-309: no selection for a session that ended.
                guard !matrixClient.sessionHasEnded else { return }
                windowState.selectedRoomId = newRoom
            })
        case .newChat(let mode, let prefill):
            NewChatContainerView(mode: mode, prefill: prefill, openRoom: { await openRoom($0, from: .newChat) })
        case .mergedChat(let mergedChatId):
            MergedChatDetailContainer(mergedChatId: mergedChatId)
        case .user(profile: let profile):
            UserProfileView(
                profile: profile,
                isUserIgnored: appState.matrixClient?.isUserIgnored(profile.userId) ?? false,
                actions: appState.matrixClient?.userProfileActions(forUserId: profile.userId, windowState: windowState),
                timelineActions: nil,
                imageLoader: appState.matrixClient
            )
        case .none:
            ContentUnavailableView("Select a room", systemImage: "message.fill")
        }
    }

    var verificationSheetPresented: Binding<Bool> {
        Binding(
            get: { appState.matrixClient?.sessionVerificationData != nil },
            set: { isPresented in
                if !isPresented {
                    Task {
                        do {
                            try await appState.matrixClient?.client?.getSessionVerificationController().declineVerification()
                        } catch {
                            Logger.viewCycle.error("failed to decline verification: \(error)")
                            appState.matrixClient?.sessionVerificationData = nil
                        }
                    }
                }
            }
        )
    }

    var body: some View {
        @Bindable var windowState = windowState

        NavigationSplitView(
            sidebar: { SidebarView() },
            detail: { detailPane }
        )
        .inspector(isPresented: $windowState.inspectorVisible, content: {
            InspectorScreen()
                .environment(windowState)
        })
        // Before the session task and the selection task: they read the
        // restored selection.
        .onAppear(perform: takeFirstState)
        // MATRIX-175: each change of the kept state goes to the store, so a
        // crash does not lose it. The snapshot is `Equatable`: a change of
        // other window state writes nothing.
        .onChange(of: windowState.snapshot) { _, snapshot in
            Self.stateStore.save(snapshot)
        }
        .task { await attemptLoadUserSession() }
        .sheet(isPresented: $showWelcomeSheet, onDismiss: onLoginModalDismiss) {
            WelcomeSheetView()
        }
        .modifier(SignInSheetTracking(showWelcomeSheet: $showWelcomeSheet))
        .sheet(isPresented: verificationSheetPresented, content: {
            if let verificationData = appState.matrixClient?.sessionVerificationData {
                UI.SessionVerificationModal(verificationData: verificationData.asModel, onComplete: { response in
                    Task {
                        switch response {
                        case .accept:
                            do {
                                try await appState.matrixClient?.client?.getSessionVerificationController().approveVerification()
                            } catch {
                                Logger.viewCycle.error("failed to approve verification: \(error)")
                                appState.matrixClient?.sessionVerificationData = nil
                            }
                        case .decline:
                            do {
                                try await appState.matrixClient?.client?.getSessionVerificationController().declineVerification()
                            } catch {
                                Logger.viewCycle.error("failed to decline verification: \(error)")
                                appState.matrixClient?.sessionVerificationData = nil
                            }
                        }
                    }
                })
            }
        })
        .sheet(isPresented: $showQuickSwitcher) {
            QuickSwitcherContainerView(openRoom: { await openRoom($0, from: .quickSwitcher) })
                .environment(windowState)
        }
        .sheet(isPresented: $showBookmarks) {
            BookmarksSheetHost()
                .environment(windowState)
        }
        .onChange(of: appState.matrixClient.map(ObjectIdentifier.init)) { previous, current in
            if current == nil {
                // MATRIX-324: not after a soft logout: "Sign In Again" shows.
                Logger.viewCycle.info("Matrix client is nil, present welcome sheet: \(appState.needsSignIn, privacy: .public)")
                showWelcomeSheet = appState.needsSignIn
                // The client and its room handles are torn down; drop the selection so the
                // detail pane doesn't stay bound to a dead room.
                windowState.chatSelection = nil
                windowState.selectedScreen = .none
                return
            }
            if showWelcomeSheet {
                // MATRIX-309: Retry in a room window opened the saved session
                // while this sign-in sheet showed.
                showWelcomeSheet = false
            }
            if previous != nil {
                // MATRIX-309: a sign-in replaced the restored session. The
                // screen holds a room of the client that was signed out.
                windowState.chatSelection = nil
                windowState.selectedScreen = .none
                Task { await onRoomSelected() }
            }
        }
        .task(id: windowState.chatSelection) {
            await onRoomSelected()
        }
        // MATRIX-141: a merge, an unmerge, or the first read of the merged
        // chats can move the selection (a member room shows its merged chat;
        // an unmerged chat shows its default room).
        .onChange(of: appState.matrixClient?.mergedChats?.document) { previous, current in
            // No model: signed out. The client handler above clears the
            // selection; moving it to a member room here would open a room
            // on a client that is going away.
            guard let current else { return }
            let resolved = MergedChatSelection.resolve(
                windowState.chatSelection,
                document: current,
                previous: previous ?? MergedChatDocument()
            )
            if resolved != windowState.chatSelection {
                windowState.chatSelection = resolved
            }
        }
        .modifier(MergeChatsSheetPresenter(windowState: windowState))
        // MATRIX-323: also when the window appears. The token can be
        // rejected while only room windows are open.
        .onChange(of: appState.matrixClient?.authenticationFailed, initial: true) { _, authFailed in
            if authFailed == true {
                Logger.viewCycle.info("Auth failed: tearing down the session and presenting sign-in")
                // Full reset, not just dropping the reference: the FFI handle
                // maps keep the sync machinery alive otherwise, and the stale
                // keychain session would reproduce the auth error on the next
                // launch (MATRIX-48). After a soft logout the reset keeps the
                // store and the saved session (MATRIX-323).
                Task { try? await appState.reset() }
            }
        }
        // MATRIX-269: a `matrix:` URI or matrix.to link from outside the app
        // takes the path of a body link click (MATRIX-203). The SDK parses it,
        // and `MactrixApp` opens it in the key window.
        .onOpenURL { url in
            guard let link = MatrixLink(url: url) else {
                Logger.viewCycle.error("onOpenURL: not a Matrix link: \(url, privacy: .private)")
                return
            }
            MatrixLinkInbox.shared.post(link, url: url)
        }
        .onChange(of: appState.matrixClient?.rooms.count) { _, _ in
            // The room list can hydrate after a room was already selected (for
            // example a restored selection right after launch, before sync has
            // populated the room store). Re-resolve so the timeline opens once
            // the room becomes available instead of staying stuck on preview.
            guard windowState.selectedRoomId != nil, case .previewRoom = windowState.selectedScreen else { return }
            Task { await onRoomSelected() }
        }
        .modifier(ToolbarViewModifier())
        .modifier(SearchViewModifier())
        .environment(windowState)
        .focusedSceneValue(windowState)
        // Only a signed-in window offers ⌘K.
        .focusedSceneValue(\.quickSwitcherPresented, appState.matrixClient == nil ? nil : $showQuickSwitcher)
        // Go > Bookmarks (MATRIX-208), also only when signed in.
        .focusedSceneValue(\.bookmarksPresented, appState.matrixClient == nil ? nil : $showBookmarks)
        // ⌘] / ⌘[, ⌘1…⌘9 and ⇧⌘] / ⇧⌘[ in the Go menu (MATRIX-115,
        // MATRIX-217).
        .modifier(GoNavigationPublisher(windowState: windowState))
        // File > "Broadcast to <filter>…" (MATRIX-168).
        .modifier(BroadcastCommandPublisher(windowState: windowState))
        // File > Archive Chat (MATRIX-206).
        .modifier(InboxCommandPublisher(windowState: windowState))
        // File > Mute Chat (MATRIX-272).
        .modifier(MuteCommandPublisher(windowState: windowState))
    }

    /// MATRIX-175: the first main window of a launch that macOS did not
    /// restore starts from the saved state (`LaunchWindowRestore`).
    func takeFirstState() {
        guard !didTakeFirstState else { return }
        didTakeFirstState = true

        let source = Self.launchRestore.source(hasSceneStorageValue: windowState.recoveredFromSceneStorage)
        guard source == .savedState, let saved = Self.stateStore.load() else {
            Logger.viewCycle.info("Main window first state: \(String(describing: source), privacy: .public), no saved state applied")
            return
        }
        windowState.restore(saved)
        Logger.viewCycle.info("Main window state restored from the app store")
    }

    func attemptLoadUserSession() async {
        guard appState.matrixClient == nil else { return }

        // Restores the session and starts sync. Shared with room windows
        // restored on relaunch (MATRIX-116), so it runs once.
        await appState.restoreSavedSession()

        // MATRIX-309: a failed restore shows Retry and Sign In, not the
        // sign-in sheet. MATRIX-324: a soft logout shows "Sign In Again".
        showWelcomeSheet = appState.needsSignIn
        // check if a room is selected and load it
        await onRoomSelected()
    }

    func onLoginModalDismiss() {
        Task {
            // Only a cancel ends the sleep early: no fault to show or log.
            do {
                try await Task.sleep(for: .milliseconds(100))
            } catch {
                return
            }
            // MATRIX-309: `AppState.installSignedIn(_:)` started the sync of
            // a new session. After a failed restore, a closed sign-in goes
            // back to Retry, and the app does not quit.
            if appState.matrixClient != nil {
                await onRoomSelected()
            } else if appState.needsSignIn {
                NSApp.terminate(nil)
            }
        }
    }

    /// Shows `roomId`, or its merged chat when the room is a member
    /// (MATRIX-141), leaving whatever screen is up.
    ///
    /// Setting the selection alone is not enough when it is already selected
    /// (for example a New Chat that resolves to the DM the window last
    /// showed): `.task(id:)` does not fire for an unchanged value.
    ///
    /// MATRIX-188: `source` says if the chat's composer takes the focus.
    func openRoom(_ roomId: String, from source: ChatOpenSource) async {
        let document = appState.matrixClient?.mergedChats?.document ?? MergedChatDocument()
        let target = MergedChatSelection.selection(showing: roomId, document: document)
        let wasSelected = windowState.chatSelection == target
        windowState.open(target, from: source)
        if wasSelected {
            await onRoomSelected()
        }
    }

    func onRoomSelected() async {
        guard let matrixClient = appState.matrixClient else { return }

        // MATRIX-141: every path that selects a room (a click, a
        // notification, a matrix: URL, ⌘K, the Go menu, restoration) lands
        // here. A member room moves to its merged chat; the task then runs
        // again for the new selection.
        let resolved = MergedChatSelection.resolve(
            windowState.chatSelection,
            document: matrixClient.mergedChats?.document ?? MergedChatDocument()
        )
        if resolved != windowState.chatSelection {
            windowState.chatSelection = resolved
            return
        }
        if let mergedChatId = windowState.selectedMergedChatId {
            windowState.selectedScreen = .mergedChat(id: mergedChatId)
            return
        }

        do {
            Logger.viewCycle.debug("Selected room: \(windowState.selectedRoomId.debugDescription)")

            if let roomId = windowState.selectedRoomId {
                // Prefer the Room already delivered by the room list service: the
                // client's room store (getRoom) may not have hydrated a joined
                // room yet, especially right after launch, even though the room
                // is already known to the sidebar.
                // MATRIX-330: the visit of the room, with how it was opened.
                let source = windowState.takeOpenSource(for: windowState.chatSelection)
                if let sidebarRoom = matrixClient.rooms.first(where: { $0.id == roomId }) {
                    let timeline = LiveTimeline(room: LiveRoom(matrixRoom: sidebarRoom.room))
                    timeline.startVisit(source: source)
                    windowState.selectedScreen = .joinedRoom(timeline: timeline)
                } else if let selectedRoom = try matrixClient.liveClient().getRoom(roomId: roomId) {
                    let timeline = LiveTimeline(room: LiveRoom(matrixRoom: selectedRoom))
                    timeline.startVisit(source: source)
                    windowState.selectedScreen = .joinedRoom(timeline: timeline)
                } else {
                    let client = try matrixClient.liveClient()
                    let roomPreview = try await client.getRoomPreviewFromRoomId(roomId: roomId, viaServers: ["matrix.org"])

                    Logger.viewCycle.debug("Selected room preview: \(roomPreview.info().debugDescription)")
                    windowState.selectedScreen = .previewRoom(roomPreview)
                }
            } else {
                windowState.selectedScreen = .none
            }
        } catch {
            Logger.viewCycle.error("Failed to get room \(error)")
        }
    }
}

// MARK: - MATRIX-309: a saved session that did not open

extension MainView {
    /// The chat, or Retry and Sign In when the saved session did not open.
    /// That is not a sign-out. MATRIX-324: "Sign In Again" after a soft
    /// logout.
    @ViewBuilder var detailPane: some View {
        if appState.matrixClient == nil, let account = appState.softLogoutAccount {
            SignInAgainContainer(account: account, didSignIn: onRoomSelected)
                .id(account.userID)
        } else if appState.matrixClient == nil, appState.restoreFailed {
            UI.RestoreFailedView(
                isTrying: appState.isRestoring,
                retry: retryRestore,
                place: .mainWindow(signIn: { showWelcomeSheet = true })
            )
        } else {
            details
        }
    }

    /// Retry of a failed restore. With no saved session any more, the
    /// sign-in shows, as at a launch with none.
    func retryRestore() {
        Task {
            await appState.retrySessionRestore()
            showWelcomeSheet = appState.needsSignIn
            await onRoomSelected()
        }
    }
}

/// MATRIX-309: tells `AppState` while the sign-in sheet is open, so that no
/// restore runs beside a sign-in. It shows the sheet again when a Retry in
/// a room window finds no saved session.
private struct SignInSheetTracking: ViewModifier {
    @Environment(AppState.self) private var appState
    @Binding var showWelcomeSheet: Bool

    func body(content: Content) -> some View {
        content
            .onChange(of: showWelcomeSheet) { _, shown in
                if shown {
                    appState.signInDidOpen()
                } else {
                    appState.signInDidClose()
                }
            }
            .onDisappear {
                if showWelcomeSheet { appState.signInDidClose() }
            }
            .onChange(of: appState.restoreFailed) { _, failed in
                if !failed, appState.needsSignIn, !showWelcomeSheet {
                    showWelcomeSheet = true
                }
            }
            // MATRIX-324: Sign Out on "Sign In Again" removed the kept
            // session.
            .onChange(of: appState.softLogoutAccount) { _, account in
                if account == nil, appState.needsSignIn, !showWelcomeSheet {
                    showWelcomeSheet = true
                }
            }
    }
}
