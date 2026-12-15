import Models
import SwiftUI

/// The chat list's toolbar.
///
/// iPhone (MATRIX-296): the drawer button and the filter button are one
/// group at the leading side of the system bottom toolbar, then the search
/// field. Settings is at the trailing side of the navigation bar. Patrick
/// chose this layout from the MATRIX-295 mockups.
///
/// iPad (split view): the rail menu and the filter button at the leading
/// side of the sidebar's navigation bar, Settings at the trailing side. The
/// search field stays where `.searchable` puts it.
///
/// UIKit logs "Ignoring searchBarPlacementBarButtonItem because its vending
/// navigation item does not match the view controller's" one time for each
/// launch on iPhone. The cause is in SwiftUI, not in this code: a plain
/// `NavigationStack { List }` with `.searchable` and
/// `DefaultToolbarItem(kind: .search, placement: .bottomBar)` logs the same
/// line, also with the modifiers in the other order and with `.searchable`
/// on the stack. The log shows that the two navigation items have the same
/// search controller and item groups. The field shows in the bottom bar,
/// opens, and closes (MATRIX-296), so the line is harmless. All of this was
/// checked on iOS 27.0 only; the deployment target is 26.0.
struct RoomListToolbar: ToolbarContent {
    let usesStack: Bool
    /// The rail choices: the drawer button on iPhone, the menu on iPad.
    let rail: RoomListRail?
    let filter: Binding<ChatListFilter>?
    /// Puts the search field in the iPhone bottom bar.
    let hasSearch: Bool
    let openDrawer: @MainActor () -> Void
    let openSettings: @MainActor () -> Void

    var body: some ToolbarContent {
        if usesStack {
            if hasButtons {
                ToolbarItemGroup(placement: .bottomBar) {
                    if rail != nil {
                        Button("Spaces and Labels", systemImage: "sidebar.leading", action: openDrawer)
                            .accessibilityIdentifier("railDrawerButton")
                    }
                    if let filter {
                        RoomListFilterMenu(filter: filter)
                    }
                }
            }
            if hasSearch {
                if hasButtons {
                    ToolbarSpacer(.fixed, placement: .bottomBar)
                }
                DefaultToolbarItem(kind: .search, placement: .bottomBar)
            }
        } else {
            if let rail {
                ToolbarItem(placement: .topBarLeading) {
                    RoomListRailMenu(rail: rail)
                }
            }
            if let filter {
                ToolbarItem(placement: .topBarLeading) {
                    RoomListFilterMenu(filter: filter)
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Settings", systemImage: "gearshape", action: openSettings)
                .accessibilityIdentifier("settingsButton")
        }
    }

    /// The iPhone bottom bar has the drawer or the filter button: with
    /// neither (tests, previews), it has no empty group.
    private var hasButtons: Bool {
        rail != nil || filter != nil
    }
}
