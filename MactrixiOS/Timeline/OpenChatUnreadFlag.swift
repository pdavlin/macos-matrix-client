import Core
import SwiftUI

/// Clears the marked-unread flag of a chat that opens (MATRIX-305). The read
/// receipt of an open timeline leaves the flag set.
///
/// A flag that another device set can come from sync a short time after the
/// chat opened, so this looks again for a few seconds, one time for each open
/// of the chat. A flag that the user set on this device in that time stays.
struct OpenChatUnreadFlag: ViewModifier {
    /// The room, or every member of a merged chat. None for a thread.
    let roomIDs: [String]
    var checks = 5
    var pause = Duration.seconds(1)

    @Environment(AppState.self) private var appState
    /// The screen also appears again when a thread screen closes.
    @State private var didOpen = false

    func body(content: Content) -> some View {
        content.task {
            guard !didOpen, !roomIDs.isEmpty else { return }
            didOpen = true
            let openedAt = ContinuousClock.now
            for _ in 0 ..< checks where !Task.isCancelled {
                await appState.matrixClient?.clearUnreadFlag(roomIds: roomIDs, openedAt: openedAt)
                try? await Task.sleep(for: pause)
            }
        }
    }
}
