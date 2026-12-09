import SwiftUI

/// Closes the open room. The shell puts one in each room detail's
/// environment; outside the shell (previews, fixtures) it is nil.
struct CloseRoomAction {
    private let close: @MainActor () -> Void

    init(_ close: @escaping @MainActor () -> Void) {
        self.close = close
    }

    @MainActor
    func callAsFunction() {
        close()
    }
}

extension EnvironmentValues {
    /// The shell's action that closes the open room (MATRIX-104).
    @Entry var closeRoom: CloseRoomAction?
}

/// The navigation state after a room closes. A room that is no longer the
/// open one leaves the state as it is, so a late close (a call that returns
/// after the user moved on) never closes another room.
enum RoomClosing {
    /// The iPhone stack path: the closed room and everything pushed above it
    /// come off.
    static func path(_ path: [String], closing roomID: String) -> [String] {
        guard let index = path.firstIndex(of: roomID) else { return path }
        return Array(path[..<index])
    }

    /// The iPad selection: nil when the closed room was selected.
    static func selection(_ selection: String?, closing roomID: String) -> String? {
        selection == roomID ? nil : selection
    }
}
