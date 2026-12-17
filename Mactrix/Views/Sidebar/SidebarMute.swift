import Core
import Models
import SwiftUI

// MATRIX-272: File > Mute Chat for the selected chat. The row menus have
// their own Mute item (`RoomContextMenu`, `MergedChatContextMenu`). Every
// entry point calls `SidebarMute.setMuted`: the room's notification mode on
// the server, so the mute syncs to every device.

@MainActor
enum SidebarMute {
    /// Mutes or unmutes the chat. The window shows a note when a room did
    /// not change (MATRIX-306), as it does for Archive.
    static func setMuted(_ muted: Bool, roomIds: [String], name: String, client: MatrixClient?, windowState: WindowState) {
        guard let client else { return }
        Task {
            guard await !client.setMuted(muted, roomIds: roomIds).isEmpty else { return }
            windowState.inboxNotice = .failed("\(muted ? "mute" : "unmute") \(name)")
        }
    }

    /// Moves a room to Low Priority or back (MATRIX-273). The window shows a
    /// note when that failed, and why when the app knows it (MATRIX-306).
    static func setLowPriority(_ isLowPriority: Bool, roomId: String, name: String, client: MatrixClient?, windowState: WindowState) {
        guard let controller = client?.lowPriorityMute else { return }
        Task {
            guard await !controller.setLowPriority(isLowPriority, roomIds: [roomId]).value.isEmpty else { return }
            windowState.inboxNotice = .failed(
                "move \(name) to \(isLowPriority ? "Low Priority" : "the Inbox")",
                because: controller.refusalReason
            )
        }
    }
}

extension FocusedValues {
    /// The key window's Mute command, published by `MuteCommandPublisher`.
    /// Nil when no chat is selected.
    @Entry var muteCommand: MuteCommand?
}

/// Publishes the window's `MuteCommand` for the File menu.
///
/// The closures get the window when they run and hold only `appState`, so
/// the command reads the live selection, rooms, and client (MATRIX-235).
struct MuteCommandPublisher: ViewModifier {
    @Environment(AppState.self) private var appState
    let windowState: WindowState

    func body(content: Content) -> some View {
        content.focusedSceneValue(\.muteCommand, command)
    }

    private var command: MuteCommand? {
        MuteCommand(
            windowState: windowState,
            target: { [appState] windowState in
                Self.target(client: appState.matrixClient, windowState: windowState)
            },
            perform: { [appState] target, windowState in
                let client = appState.matrixClient
                let name = windowState.chatSelection.map { SidebarInbox.name(of: $0, client: client) } ?? "chat"
                SidebarMute.setMuted(!target.isMuted, roomIds: target.roomIds, name: name, client: client, windowState: windowState)
            }
        )
    }

    /// The selected chat of the window: one room, or every member of a
    /// merged chat. A merged chat is muted, and in Low Priority (MATRIX-273),
    /// when every member is.
    @MainActor
    private static func target(client: MatrixClient?, windowState: WindowState) -> MuteCommand.Target? {
        guard let client, let selection = windowState.chatSelection else { return nil }
        let roomIds = SidebarInbox.roomIds(of: selection, client: client)
        guard !roomIds.isEmpty else { return nil }
        return MuteCommand.Target(
            roomIds: roomIds,
            isMuted: client.isMuted(roomIds: roomIds),
            isLowPriority: client.isLowPriority(roomIds: roomIds)
        )
    }
}
