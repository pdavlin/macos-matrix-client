import Core
import Models
import SwiftUI

// MATRIX-272: File > Mute Chat for the selected chat. The row menus have
// their own Mute item (`RoomContextMenu`, `MergedChatContextMenu`). Every
// entry point calls `MatrixClient.setMuted(_:roomIds:)`: the room's
// notification mode on the server, so the mute syncs to every device.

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
            perform: { [appState] target in
                Task { await appState.matrixClient?.setMuted(!target.isMuted, roomIds: target.roomIds) }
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
