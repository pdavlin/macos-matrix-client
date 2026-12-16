import Core
import Models
import SwiftUI
import UIKit

/// The chat list's chrome and placeholder rows while the launch restores the
/// saved session (MATRIX-297). `SignedInRoomNavigation` replaces it when the
/// client exists. Both draw `RoomNavigationShell`, so the launch looks like
/// the chat list from its first frame.
///
/// The controls show but do nothing: there is no session to act on. They are
/// not `disabled`, which would dim them and then flash. VoiceOver reads one
/// element, "Loading chats", with the sync line's text as its value.
///
/// The client build asks the server, so on a bad network the restore can
/// take long. The sync line then shows "Connecting…", as it does for a long
/// first load (`RoomListSync.firstLoadGrace`).
struct RestoringRoomNavigation: View {
    var usesStack = RoomNavigationLayout.usesStack(for: UIDevice.current.userInterfaceIdiom)

    /// The key of `SignedInRoomNavigation`, for the title of the same list.
    @SceneStorage("chatListFilter") private var storedFilter = ChatListFilter.inbox.rawValue

    private static let sync = RoomListSync(line: .connecting, isFirstLoad: true) {}

    var body: some View {
        FirstLoadGrace(isFirstLoad: true) { firstLoadIsLong in
            RoomNavigationShell(
                rooms: [SidebarRoom](),
                isLoading: true,
                imageLoader: nil,
                usesStack: usesStack,
                filter: .constant(ChatListFilter.iosChoice(restoring: storedFilter)),
                search: RoomListSearch(results: { _ in nil }, setActive: { _ in }),
                sync: Self.sync,
                rail: RoomListRail(spaces: [], labels: [], labelBadges: [:], selection: .constant(.inbox), name: nil)
            ) { _ in
                EmptyView()
            }
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Loading chats")
            .accessibilityValue(Self.accessibilityValue(firstLoadIsLong: firstLoadIsLong))
            .accessibilityIdentifier("restoringSession")
        }
    }

    /// The text of the sync line on screen, or no text while there is no
    /// line.
    static func accessibilityValue(firstLoadIsLong: Bool) -> Text {
        guard let line = RoomListSyncLineContent(sync.shownLine(firstLoadIsLong: firstLoadIsLong)) else {
            return Text(verbatim: "")
        }
        return Text(line.title)
    }
}
