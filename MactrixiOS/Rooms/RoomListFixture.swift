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
    /// - `-RoomListFixtureSplit`: shows the iPad split view, not the stack.
    /// - `-RoomListFixtureUnread`: filters the list to the unread chats.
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

        var body: some View {
            Group {
                if step == .restoring {
                    RestoringRoomNavigation(usesStack: Self.usesStack)
                } else {
                    shell
                }
            }
            .modifier(InAppMessageFixture(prefix: "-RoomListFixture"))
            .environment(\.firstLoadStart, firstLoad.start)
            .onAppear { firstLoad.show(step == .restoring ? .restoring : .signedIn) }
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
        private func perform(_ request: RoomListActionRequest) async -> [String] {
            guard !Self.isLaunched("-RoomListFixtureActionFailure") else { return request.roomIDs }
            for index in rooms.indices where request.roomIDs.contains(rooms[index].id) {
                switch request.action {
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
            return []
        }

        private var shell: some View {
            let rooms = step == .loaded ? rooms.filter { filter != .unread || $0.unreadMessages > 0 || $0.isMarkedUnread } : []
            return RoomNavigationShell(
                rooms: rooms,
                chats: SampleRoomListItem.chats(rooms, merges: RoomListFixtureRooms.merges),
                isLoading: step == .loading,
                imageLoader: nil,
                usesStack: Self.usesStack,
                filter: $filter,
                search: RoomListSearch(results: { _ in nil }, setActive: { _ in }),
                chatService: RoomListChatService(
                    perform: perform,
                    typingNames: { $0.contains("!oncall") ? ["Ines"] : [] }
                ),
                sync: sync,
                rail: RoomListRail(
                    spaces: [
                        ChatListRailSpace(id: "!devobsessed", name: "DevObsessed", badge: .count(2)),
                        ChatListRailSpace(id: "!family", name: "Family", badge: .dot),
                    ],
                    labels: [
                        ChatLabel(id: "work", name: "Work", colorIndex: 6, icon: "briefcase"),
                        ChatLabel(id: "friends", name: "Friends", colorIndex: 0, isMuted: true),
                    ],
                    labelBadges: ["work": .count(3)],
                    selection: $railSelection,
                    name: nil
                ),
                drawer: ChatListRailDrawer(isOpen: Self.isLaunched("-RoomListFixtureDrawer"))
            ) { _ in
                TimelineFixtureConversation(feed: TimelineFixtureFeed())
            }
        }
    }
#endif
