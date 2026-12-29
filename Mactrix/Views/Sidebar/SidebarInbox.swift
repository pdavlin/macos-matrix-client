import Core
import MatrixRustSDK
import Models
import SwiftUI
import UI

// MATRIX-206, MATRIX-207: the app-side glue for Archive, Snooze, and Remind
// Me Later. The rules are in `Models/InboxState.swift` and
// `Models/InboxState+Snooze.swift`, the storage and the timer in
// `Core/InboxStateModel.swift` and `Core/InboxStateModel+Due.swift`.

/// The inbox actions every entry point shares: the row menus, ⌘K, the File
/// menu, and the row's hover button (MATRIX-222).
///
/// MATRIX-222: Archive and Snooze on the open chat, and Mark as Read in its
/// row menu, open the next chat of the list (`openNextChat`), as Beeper does.
@MainActor
enum SidebarInbox {
    /// The chat's rooms: one room, or every member of the merged chat that
    /// holds it.
    static func roomIds(of selection: ChatSelection, client: MatrixClient?) -> [String] {
        switch selection {
        case let .room(roomId):
            return [roomId]
        case let .merged(mergedChatId):
            return client?.mergedChats?.merge(id: mergedChatId)?.rooms ?? []
        }
    }

    /// The name the note shows for a chat.
    static func name(of selection: ChatSelection, client: MatrixClient?) -> String {
        switch selection {
        case let .room(roomId):
            let room = client?.rooms.first { $0.id == roomId }?.room ?? (try? client?.client?.getRoom(roomId: roomId))
            return room?.displayName() ?? "chat"
        case let .merged(mergedChatId):
            return client?.mergedChats?.merge(id: mergedChatId)?.name ?? "chat"
        }
    }

    /// The list the chat shows in.
    static func placement(of roomIds: [String], client: MatrixClient?) -> InboxPlacement {
        guard let inbox = client?.inbox, let first = roomIds.first else { return .inbox }
        return inbox.placement(of: first)
    }

    /// Runs an item of the chat's inbox menu. The window shows the note with
    /// Undo, or why the action failed, when the server answered
    /// (`InboxStateModel.perform(_:roomIds:name:)`, which the phone calls
    /// too). Archive and Snooze on the open chat open the next chat
    /// (MATRIX-222).
    static func perform(_ action: InboxMenuAction, roomIds: [String], name: String, client: MatrixClient?, windowState: WindowState) {
        guard let inbox = client?.inbox, !roomIds.isEmpty else { return }
        switch action {
        case let .pickDate(kind):
            if let refusal = inbox.refusal(to: action.words(chat: name)) {
                windowState.inboxNotice = refusal
            } else {
                windowState.inboxDatePicker = InboxDatePickerRequest(kind: kind, roomIds: roomIds, chatName: name)
            }
            return
        case .archive, .snooze:
            guard inbox.problem == nil else { break }
            openNextChat(ifOpenChatIn: roomIds, client: client, windowState: windowState)
        case .unarchive, .unsnooze, .remind, .cancelReminder:
            break
        }
        Task {
            await show(inbox.perform(action, roomIds: roomIds, name: name), in: windowState)
        }
    }

    private static func show(_ note: InboxNotice?, in windowState: WindowState) {
        guard let note else { return }
        windowState.inboxNotice = note
    }

    /// Archives an Inbox chat, or moves an archived chat back.
    static func toggleArchive(roomIds: [String], name: String, client: MatrixClient?, windowState: WindowState) {
        let action: InboxMenuAction = placement(of: roomIds, client: client) == .archived ? .unarchive : .archive
        perform(action, roomIds: roomIds, name: name, client: client, windowState: windowState)
    }

    /// The chat File > Archive Chat acts on in the window now: the selected
    /// chat of a main window.
    static func commandTarget(client: MatrixClient?, windowState: WindowState) -> InboxCommand.Target? {
        guard !windowState.isSingleRoomWindow,
              let selection = windowState.chatSelection,
              client?.inbox != nil
        else { return nil }
        let roomIds = roomIds(of: selection, client: client)
        guard !roomIds.isEmpty else { return nil }
        let isArchived = placement(of: roomIds, client: client) == .archived
        return InboxCommand.Target(selection: selection, roomIds: roomIds, isArchived: isArchived)
    }

    /// Opens the next chat of the visible list when the window's open chat
    /// is among `roomIds` (MATRIX-222): the row below, at the end of the
    /// list the row above, with no other row nothing
    /// (`ChatListInboxFlow.nextChat(after:in:)`). The focus goes to the
    /// composer, as a click on the row does (MATRIX-188).
    ///
    /// Call it before the action changes the chat, while its row is still
    /// in the list. It does nothing when Settings turns it off, in a
    /// single-room window, or when the open chat is not in the list.
    ///
    /// - Parameter roomIds: the rooms the action is for. A member of a
    ///   merged chat counts for the merged chat.
    static func openNextChat(ifOpenChatIn roomIds: [String], client: MatrixClient?, windowState: WindowState) {
        guard InboxFlowPreferences.isOn(in: .standard),
              !windowState.isSingleRoomWindow,
              let open = windowState.chatSelection,
              !Set(self.roomIds(of: open, client: client)).isDisjoint(with: roomIds)
        else { return }
        let items = SidebarView.visibleChatList(client: client, windowState: windowState).visible.ordered
        switch ChatListInboxFlow.nextChat(after: open, in: items) {
        case .keep:
            return
        case let .open(selection):
            windowState.open(selection, from: .inboxFlow)
        case .clear:
            windowState.open(nil, from: .inboxFlow)
        }
    }

    /// The button a chat-list row shows under the pointer (MATRIX-222):
    /// Archive, or Unarchive in the Archived filter. A merged chat archives
    /// as one chat, as its menu does (MATRIX-206). Nil before the app read
    /// the inbox states.
    static func rowAction(for item: ChatListItem, client: MatrixClient?, windowState: WindowState) -> ChatListRowAction? {
        guard client?.inbox != nil else { return nil }
        let selection = item.selection
        let isArchived = windowState.chatListFilter.inboxPlacement == .archived
        return ChatListRowAction(
            title: isArchived ? "Unarchive" : "Archive",
            systemImage: isArchived ? "tray.and.arrow.up" : "archivebox"
        ) {
            perform(
                isArchived ? .unarchive : .archive,
                roomIds: roomIds(of: selection, client: client),
                name: name(of: selection, client: client),
                client: client,
                windowState: windowState
            )
        }
    }

    // MARK: Archive All Read (MATRIX-222)

    /// "Archive All Read" can run: the list shows Inbox chats (not the
    /// Archived or Snoozed filter) and the app read the inbox states.
    static func canArchiveAllRead(client: MatrixClient?, windowState: WindowState) -> Bool {
        windowState.chatListFilter.inboxPlacement == .inbox && client?.inbox != nil
    }

    /// Counts the read chats of the visible list and asks for the
    /// confirmation.
    static func requestArchiveAllRead(client: MatrixClient?, windowState: WindowState) {
        guard canArchiveAllRead(client: client, windowState: windowState) else { return }
        if let refusal = client?.inbox?.refusal(to: "archive the read chats") {
            windowState.inboxNotice = refusal
            return
        }
        let visible = SidebarView.visibleChatList(client: client, windowState: windowState).visible
        let targets = ChatListInboxFlow.archiveAllReadTargets(in: visible)
        windowState.archiveAllRead = ArchiveAllReadRequest(itemIds: targets.map(\.id))
    }

    /// Archives the confirmed chats in one write and shows the note with
    /// Undo. A chat that turned unread or left the list after the
    /// confirmation showed stays. The open chat stays open.
    static func archiveAllRead(_ request: ArchiveAllReadRequest, client: MatrixClient?, windowState: WindowState) {
        guard let inbox = client?.inbox else { return }
        let requested = Set(request.itemIds)
        let visible = SidebarView.visibleChatList(client: client, windowState: windowState).visible
        let targets = ChatListInboxFlow.archiveAllReadTargets(in: visible).filter { requested.contains($0.id) }
        let roomIds = targets.flatMap { self.roomIds(of: $0.selection, client: client) }
        guard !roomIds.isEmpty else { return }
        Task {
            await show(inbox.archiveRead(roomIds: roomIds, count: targets.count), in: windowState)
        }
    }

    /// The SDK narrowing for the window: the rail filter's rooms, and for
    /// the Archived list filter only the archived rooms among them. Sorted,
    /// so the value changes only when the set changes.
    ///
    /// MATRIX-224: for the Drafts list filter, only the rooms with a draft
    /// (and the members of a merged chat with a draft). The rule is
    /// `ChatListFilter.narrowingRoomIds(rail:placementRoomIds:draftRoomIds:)`,
    /// fed by Core's `narrowingRoomIds(rail:client:)`, which the iOS chat
    /// list calls too (MATRIX-248).
    static func narrowingRoomIds(client: MatrixClient?, windowState: WindowState) -> [String]? {
        windowState.chatListFilter.narrowingRoomIds(
            rail: SidebarRail.narrowingRoomIds(client: client, windowState: windowState),
            client: client
        )
    }
}

/// The inbox items of a chat's context menu: Archive, Snooze, and Remind
/// Me Later.
struct InboxMenuItems: View {
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState

    let roomIds: [String]
    let name: String

    var body: some View {
        let client = appState.matrixClient
        InboxMenuContent(
            placement: SidebarInbox.placement(of: roomIds, client: client),
            remindAt: roomIds.first.flatMap { client?.inbox?.remindAt(of: $0) },
            isEnabled: client?.inbox != nil
        ) { action in
            // MATRIX-330.
            if let command = AnalyticsEvent.Command(action) {
                AnalyticsRecorder.noteContextCommand(command)
            }
            SidebarInbox.perform(action, roomIds: roomIds, name: name, client: client, windowState: windowState)
        }
    }
}

/// "Archive All Read…" in the chat list's menu (MATRIX-222). Beeper has
/// the same command.
struct ArchiveAllReadButton: View {
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState

    var body: some View {
        Button {
            SidebarInbox.requestArchiveAllRead(client: appState.matrixClient, windowState: windowState)
        } label: {
            Label("Archive All Read…", systemImage: "archivebox")
        }
        .disabled(!SidebarInbox.canArchiveAllRead(client: appState.matrixClient, windowState: windowState))
    }
}

/// The confirmation of "Archive All Read" with the number of chats
/// (MATRIX-222). A system alert, so it has no snapshot test.
struct ArchiveAllReadConfirmation: ViewModifier {
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState

    func body(content: Content) -> some View {
        let request = windowState.archiveAllRead
        content.alert(
            ChatListInboxFlow.archiveAllReadTitle(count: request?.count ?? 0),
            isPresented: Binding(
                get: { windowState.archiveAllRead != nil },
                set: { if !$0 { windowState.archiveAllRead = nil } }
            ),
            presenting: request
        ) { request in
            if request.count > 0 {
                Button("Archive") {
                    SidebarInbox.archiveAllRead(request, client: appState.matrixClient, windowState: windowState)
                }
                Button("Cancel", role: .cancel) {}
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: { request in
            Text(ChatListInboxFlow.archiveAllReadMessage(count: request.count))
        }
    }
}

/// The sheet behind "Custom…" (MATRIX-207).
struct InboxDatePickerHost: View {
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState

    let request: InboxDatePickerRequest

    var body: some View {
        let client = appState.matrixClient
        InboxDatePickerSheet(kind: request.kind, chatName: request.chatName) { date in
            let action: InboxMenuAction = request.kind == .snooze ? .snooze(until: date) : .remind(at: date)
            SidebarInbox.perform(action, roomIds: request.roomIds, name: request.chatName, client: client, windowState: windowState)
        }
    }
}

/// The note with Undo at the foot of the chat list. It goes away after
/// `InboxNotice.duration`, or when a new note replaces it.
struct InboxNoticeOverlay: View {
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState

    var body: some View {
        if let notice = windowState.inboxNotice {
            InboxNoticeToast(message: notice.message, undo: notice.undo.map { undo in
                {
                    windowState.inboxNotice = nil
                    guard let inbox = appState.matrixClient?.inbox else { return }
                    Task {
                        guard let failure = await inbox.undo(undo) else { return }
                        windowState.inboxNotice = failure
                    }
                }
            })
            .padding(10)
            // MATRIX-225: the entrance settles it into place; it still
            // leaves by sliding down and fading.
            .entranceMotion()
            .transition(unsafe .asymmetric(insertion: .identity, removal: .move(edge: .bottom).combined(with: .opacity)))
            .task(id: notice.id) {
                try? await Task.sleep(for: InboxNotice.duration)
                guard !Task.isCancelled, windowState.inboxNotice?.id == notice.id else { return }
                windowState.inboxNotice = nil
            }
        }
    }
}

extension FocusedValues {
    /// The key window's Archive command, published by
    /// `InboxCommandPublisher`. Nil when no chat is selected.
    @Entry var inboxCommand: InboxCommand?
}

/// Publishes the window's `InboxCommand` for the File menu.
///
/// MATRIX-235: the closures get the window when they run and hold only
/// `appState`, so the command reads the live selection, rooms, and client.
/// The menu can keep an older command of the window (`InboxCommand`).
struct InboxCommandPublisher: ViewModifier {
    @Environment(AppState.self) private var appState
    let windowState: WindowState

    func body(content: Content) -> some View {
        content.focusedSceneValue(\.inboxCommand, command)
    }

    private var command: InboxCommand? {
        InboxCommand(
            windowState: windowState,
            target: { [appState] windowState in
                SidebarInbox.commandTarget(client: appState.matrixClient, windowState: windowState)
            },
            perform: { [appState] target, windowState in
                let client = appState.matrixClient
                let name = SidebarInbox.name(of: target.selection, client: client)
                SidebarInbox.toggleArchive(roomIds: target.roomIds, name: name, client: client, windowState: windowState)
            }
        )
    }
}
