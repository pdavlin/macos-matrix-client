import Core
import MatrixRustSDK
import Models
import SwiftUI
import UI

// MATRIX-167: the app-side glue for spaces on the sidebar rail. The filter
// rules are in `Models/ChatListRailFilter.swift`; Core's `MatrixClient+Rail`
// feeds them from the client, for the Mac rail and the iOS rail drawer
// (MATRIX-277). These functions bind them to the window's selection.

/// What the rail and the chat list read from the client for the space filter.
@MainActor
enum SidebarRail {
    /// The account's chat rooms (`MatrixClient.railChatIds`).
    static func chatIds(client: MatrixClient) -> Set<String> {
        client.railChatIds
    }

    /// The rail's space items with their unread marks
    /// (`MatrixClient.railSpaces`).
    static func spaces(client: MatrixClient?) -> [ChatListRailSpace] {
        client?.railSpaces ?? []
    }

    /// The rail's space items with no unread marks: the same items, in the
    /// same order, as `spaces(client:)`. The Go menu's ⌘1…⌘9 and ⇧⌘] / ⇧⌘[
    /// read them (MATRIX-217).
    static func spaceItems(client: MatrixClient) -> [ChatListRailSpace] {
        client.railSpaceItems
    }

    /// The filter the window shows: its rail selection, or the Inbox when
    /// the selected label or space is not on the rail.
    static func filter(client: MatrixClient?, windowState: WindowState) -> ChatListRailFilter {
        client?.resolvedRailFilter(windowState.railFilter) ?? .inbox
    }

    /// The room IDs the SDK room list is narrowed to for the window's
    /// filter, or nil for the Inbox.
    static func narrowingRoomIds(client: MatrixClient?, windowState: WindowState) -> [String]? {
        client?.railNarrowingRoomIds(windowState.railFilter)
    }

    /// The chat list's title for the window's filter: the space's or the
    /// label's name, or nil for the Inbox.
    static func filterName(client: MatrixClient?, windowState: WindowState) -> String? {
        client?.railFilterName(windowState.railFilter)
    }
}

/// The rooms of one space (MATRIX-167): what the sidebar's Spaces section
/// showed, opened from the rail item's "Browse Rooms…".
///
/// A click on a room opens it in the window and closes the sheet.
struct SpaceBrowserSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(WindowState.self) private var windowState
    @Environment(\.dismiss) private var dismiss

    let request: SpaceBrowserRequest

    private var space: SidebarSpaceRoom? {
        appState.matrixClient?.spaceService?.spaceRooms.first { $0.id == request.spaceId }
    }

    private var selection: Binding<String?> {
        Binding(
            get: { nil },
            set: { itemId in
                guard let itemId else { return }
                let document = appState.matrixClient?.mergedChats?.document ?? MergedChatDocument()
                // MATRIX-188: a click, so the composer takes the focus.
                windowState.open(MergedChatSelection.selection(forItemId: itemId, document: document), from: .click)
                dismiss()
            }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if let space {
                List(selection: selection) {
                    SpaceDisclosureGroup(space: space, isExpanded: true)
                }
            } else {
                ContentUnavailableView("This space is no longer joined", systemImage: "square.grid.2x2")
                    .frame(maxHeight: .infinity)
            }
            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 420, height: 480)
    }
}
