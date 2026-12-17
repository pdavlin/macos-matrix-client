import Core
import Models
import SwiftUI

extension View {
    /// DEBUG builds launched with `-RoomListFixture` show the iPhone chat
    /// list on sample rooms instead of this view, with no account (hard
    /// rule 3), for simulator screenshots (MATRIX-295, 296). Release builds
    /// return the view as is.
    ///
    /// - `-RoomListFixtureSearch`: opens the search field at launch.
    /// - `-RoomListFixtureDrawer`: opens the drawer at launch.
    /// - `-RoomListFixtureFilter`: opens the filter choices at launch.
    /// - `-RoomListFixtureSync`: shows the sync line (Offline).
    /// - `-RoomListFixtureLoading`: shows the placeholder rows (MATRIX-297).
    /// - `-RoomListFixtureLaunch`: plays a launch with a saved session: the
    ///   restore, the first load, then the rows (MATRIX-297).
    /// - `-RoomListFixtureSlow`: with `-RoomListFixtureLaunch`, the restore
    ///   and the first load take 7 seconds each, so "Connecting…" shows
    ///   after 5 seconds and stays until the rows.
    /// - `-RoomListFixtureInvite`: the list has an invite.
    /// - `-RoomListFixtureLarge`: the list has 300 chats (MATRIX-305).
    /// - `-RoomListFixtureNewerMac`: every action fails, and the message
    ///   tells the reason (MATRIX-306).
    /// - `-RoomListFixtureMessages`: shows the note with Undo and the message
    ///   of a failure at the same time, and they stay (MATRIX-299).
    ///   `-RoomListFixtureUndoNote` shows only the note.
    /// - `-RoomListFixtureSplit`: shows the iPad split view, not the stack.
    /// - `-RoomListFixtureUnread`: filters the list to the unread chats.
    /// - `-RoomListFixtureUpdate`: shows the pill for a newer build
    ///   (MATRIX-320), and Settings has the same build.
    /// - `-RoomListFixtureBanner`: shows the in-app banner of a message in a
    ///   chat that the list does not have (`InAppMessageFixture`).
    @ViewBuilder
    func roomListFixtureOverride() -> some View {
        #if DEBUG
            if RoomListFixtureScreen.isLaunched("-RoomListFixture") {
                RoomListFixtureScreen()
            } else {
                self
            }
        #else
            self
        #endif
    }
}

#if DEBUG
    extension View {
        /// Runs `action` one second after the view appears when the app
        /// launched with `-RoomListFixture` and `argument`: the fixture's
        /// state flags. The second lets the screen settle in its window, so
        /// a popover or the search field can show. DEBUG only: the callers
        /// attach it in an `#if DEBUG` block.
        func roomListFixtureLaunchAction(_ argument: String, _ action: @escaping @MainActor () -> Void) -> some View {
            task {
                guard RoomListFixtureScreen.isLaunched("-RoomListFixture"), RoomListFixtureScreen.isLaunched(argument) else {
                    return
                }
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    // Cancelled: the view went away.
                    return
                }
                action()
            }
        }
    }

    extension TestFlightUpdates {
        /// Build 147.1 is installed, and 148.1 is in TestFlight. It asks
        /// nobody and keeps nothing.
        static func fixture(available: TestFlightBuild? = TestFlightBuild(run: 148, attempt: 1)) -> TestFlightUpdates? {
            TestFlightUpdates(
                installed: "147.1",
                memory: TestFlightUpdateMemory(newest: available),
                save: { _ in },
                newestBuild: { nil }
            )
        }
    }

    private struct RoomListFixtureScreen: View {
        /// The steps of `-RoomListFixtureLaunch`.
        private enum Step {
            case restoring, loading, loaded

            @MainActor static var first: Step {
                if RoomListFixtureScreen.isLaunched("-RoomListFixtureLaunch") { return .restoring }
                return RoomListFixtureScreen.isLaunched("-RoomListFixtureLoading") ? .loading : .loaded
            }
        }

        @State private var step = Step.first
        /// The start of the launch, above the two shells as in
        /// `SessionGate`.
        @State private var firstLoad = FirstLoadClock()

        @State private var filter: ChatListFilter = RoomListFixtureScreen.isLaunched("-RoomListFixtureUnread") ? .unread : .inbox
        @State private var railSelection = ChatListRailFilter.inbox

        static func isLaunched(_ argument: String) -> Bool {
            ProcessInfo.processInfo.arguments.contains(argument)
        }

        @State private var rooms = RoomListFixtureRooms.launched
        @State private var inbox = InboxStateDocument()
        @State private var actionRunner = Self.launchedRunner
        @State private var updates = Self.isLaunched("-RoomListFixtureUpdate") ? TestFlightUpdates.fixture() : nil

        var body: some View {
            Group {
                if step == .restoring {
                    RestoringRoomNavigation(usesStack: Self.usesStack)
                } else {
                    shell
                }
            }
            .modifier(InAppMessageFixture(prefix: "-RoomListFixture"))
            .environment(\.testFlightUpdates, updates)
            .environment(\.firstLoadStart, firstLoad.start)
            .onAppear { firstLoad.show(step == .restoring ? .restoring : .signedIn) }
            .task { await showMessages() }
            .task {
                guard step == .restoring else { return }
                let stepTime = Duration.seconds(Self.isLaunched("-RoomListFixtureSlow") ? 7 : 2)
                do {
                    try await Task.sleep(for: stepTime)
                    step = .loading
                    try await Task.sleep(for: stepTime)
                    step = .loaded
                } catch {
                    // Cancelled: the view went away.
                }
            }
        }

        private static var showsMessages: Bool {
            isLaunched("-RoomListFixtureMessages")
        }

        private static var showsUndoNote: Bool {
            showsMessages || isLaunched("-RoomListFixtureUndoNote")
        }

        /// The messages of the launch flags do not go away.
        private static var launchedRunner: RoomListActionRunner {
            showsUndoNote ? RoomListActionRunner { try? await Task.sleep(for: .seconds(3600)) } : RoomListActionRunner()
        }

        private func showMessages() async {
            if Self.showsMessages {
                let service = RoomListChatService(perform: { request, name in
                    request.action.failure(chat: name, because: DeviceEventProblem.newerVersion(.mac).reason(on: .iphone))
                })
                let mute = RoomListActionRequest(action: .mute, roomIDs: ["!tomas"])
                await actionRunner.perform(mute, chat: "Tomás Rivera", service: service)
            }
            if Self.showsUndoNote {
                await actionRunner.perform(
                    RoomListActionRequest(action: .inbox(.archive), roomIDs: ["!maya"]),
                    chat: "Maya Okafor",
                    service: RoomListChatService(perform: perform)
                )
            }
        }

        private static var usesStack: Bool {
            !isLaunched("-RoomListFixtureSplit")
        }

        private var sync: RoomListSync {
            if Self.isLaunched("-RoomListFixtureSync") {
                RoomListSync(line: .offline) {}
            } else if Self.isLaunched("-RoomListFixtureLaunch") {
                RoomListSync(line: .hidden, isFirstLoad: step != .loaded) {}
            } else {
                RoomListSync(line: .hidden) {}
            }
        }

        /// Changes the sample rooms as the homeserver would.
        /// With `-RoomListFixtureActionFailure`, each action fails.
        /// With `-RoomListFixtureNewerMac`, the failure tells why.
        private func perform(_ request: RoomListActionRequest, chat name: String) async -> InboxNotice? {
            let isBlocked = Self.isLaunched("-RoomListFixtureNewerMac")
            guard !isBlocked, !Self.isLaunched("-RoomListFixtureActionFailure") else {
                let reason = DeviceEventProblem.newerVersion(.mac).reason(on: .iphone)
                return request.action.failure(chat: name, because: isBlocked ? reason : nil)
            }
            if case let .inbox(action) = request.action {
                return change(action, rooms: request.roomIDs, chat: name)
            }
            for index in rooms.indices where request.roomIDs.contains(rooms[index].id) {
                switch request.action {
                case .inbox: break
                case .markAsRead:
                    rooms[index].unreadMessages = 0
                    rooms[index].unreadMentions = 0
                    rooms[index].isMarkedUnread = false
                case .markAsUnread: rooms[index].isMarkedUnread = true
                case .mute: rooms[index].isMuted = true
                case .unmute: rooms[index].isMuted = false
                case .favourite: rooms[index].isFavourite = true
                case .unfavourite: rooms[index].isFavourite = false
                }
            }
            return nil
        }

        /// The unread chats of each rail choice. The sample rooms are in no
        /// space and in no label, so each choice but Family shows all rooms.
        private func unread(_ choice: ChatListRailFilter) -> ChatListUnreadGroup {
            guard choice != .space("!family") else { return ChatListUnreadGroup() }
            let chats = SampleRoomListItem.chats(rooms, merges: RoomListFixtureRooms.merges, inbox: inbox, filter: filter)
            return ChatListUnreadGroup(items: chats.compactMap { chat in
                switch chat {
                case let .room(_, row): row.map { .room(ChatListEntry(row: $0)) }
                case let .merged(merged, _): .merged(merged)
                }
            })
        }

        /// With `-RoomListFixtureActionFailure`, three chats fail.
        private func markAsRead(_ group: ChatListUnreadGroup) async -> InboxNotice? {
            guard !Self.isLaunched("-RoomListFixtureActionFailure") else {
                return group.failure(ofRooms: Set(group.chats.prefix(3).joined()))
            }
            return await perform(RoomListActionRequest(action: .markAsRead, roomIDs: group.roomIds), chat: "")
        }

        private func change(_ action: InboxMenuAction, rooms: [String], chat name: String) -> InboxNotice? {
            let previous = Dictionary(uniqueKeysWithValues: rooms.map { ($0, inbox.state(of: $0)) })
            switch action {
            case .archive:
                inbox.archive(rooms, at: .now)
                return .archived(name, undoStates: previous)
            case let .snooze(until):
                inbox.snooze(rooms, until: until, at: .now)
                return .snoozed(name, until: InboxTimeText.when(until, now: .now), undoStates: previous)
            case .unarchive: inbox.unarchive(rooms)
            case .unsnooze: inbox.unsnooze(rooms)
            case .remind, .cancelReminder, .pickDate: break
            }
            return nil
        }

        private func undo(_ undo: InboxUndo) async -> InboxNotice? {
            inbox.restore(undo)
            return nil
        }

        private var shell: some View {
            let rooms = step == .loaded ? rooms.filter { filter != .unread || $0.unreadMessages > 0 || $0.isMarkedUnread } : []
            return RoomNavigationShell(
                rooms: rooms,
                chats: SampleRoomListItem.chats(rooms, merges: RoomListFixtureRooms.merges, inbox: inbox, filter: filter),
                isLoading: step == .loading,
                imageLoader: nil,
                usesStack: Self.usesStack,
                filter: $filter,
                search: RoomListSearch(results: { _ in nil }, setActive: { _ in }),
                chatService: RoomListChatService(
                    perform: perform,
                    undo: undo,
                    typingNames: { $0.contains("!oncall") ? ["Ines"] : [] }
                ),
                sync: sync,
                rail: RoomListRail(
                    spaces: [
                        ChatListRailSpace(id: "!acme", name: "Acme", badge: .count(2)),
                        ChatListRailSpace(id: "!family", name: "Family", badge: .dot),
                    ],
                    labels: [
                        ChatLabel(id: "work", name: "Work", colorIndex: 6, icon: "briefcase"),
                        ChatLabel(id: "friends", name: "Friends", colorIndex: 0, isMuted: true),
                    ],
                    labelBadges: ["work": .count(3)],
                    selection: $railSelection,
                    name: nil,
                    marking: RoomListRailMarking(unread: unread, markAsRead: markAsRead, runner: actionRunner)
                ),
                drawer: ChatListRailDrawer(isOpen: Self.isLaunched("-RoomListFixtureDrawer")),
                actionRunner: actionRunner
            ) { _ in
                TimelineFixtureConversation(feed: TimelineFixtureFeed())
            }
        }
    }
#endif
