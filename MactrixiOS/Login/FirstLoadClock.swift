import SwiftUI

/// When a scene began to show the first load of a session (MATRIX-297).
///
/// The sync line shows nothing for the first seconds of a load
/// (`RoomListSync.firstLoadGrace`). Two shells show one load, the restoring
/// shell and then the signed-in shell, so the start is here, in the
/// `SessionGate` above both, and the second shell does not count again.
///
/// The sign-in screen clears the start, so a later sign-in in the same
/// process has its own. So does the background: a load that waits for the
/// foreground starts when the user sees it.
struct FirstLoadClock: Equatable {
    private(set) var start: ContinuousClock.Instant?

    /// - Parameter phase: the phase the scene shows, or nil while the scene
    ///   is in the background.
    mutating func show(_ phase: SessionLifecycle.Phase?, at now: ContinuousClock.Instant = .now) {
        switch phase {
        case .restoring, .restoreFailed, .signedIn:
            if start == nil { start = now }
        case .signedOut, .softLoggedOut, nil:
            start = nil
        }
    }
}

extension EnvironmentValues {
    /// When the first load of the session began to show
    /// (`FirstLoadClock`). `SessionGate` sets it.
    @Entry var firstLoadStart: ContinuousClock.Instant?
}

/// Tells its content whether the first load is long: whether
/// `RoomListSync.firstLoadGrace` ended since `firstLoadStart`. The content
/// must always draw a view, because the timer is attached to it.
struct FirstLoadGrace<Content: View>: View {
    let isFirstLoad: Bool
    @ViewBuilder let content: (_ firstLoadIsLong: Bool) -> Content

    @Environment(\.firstLoadStart) private var start
    /// The start whose grace ended while this view showed.
    @State private var endedStart: ContinuousClock.Instant?

    var body: some View {
        content(isLong)
            .task(id: isFirstLoad ? start : nil) {
                guard isFirstLoad, let start else { return }
                do {
                    try await Task.sleep(until: start + RoomListSync.firstLoadGrace, clock: .continuous)
                } catch {
                    // Cancelled: the list loaded, or the view went away.
                    return
                }
                endedStart = start
            }
    }

    /// Also compares with the clock, so a shell that replaces another after
    /// the grace is right in its first frame.
    private var isLong: Bool {
        guard isFirstLoad, let start else { return false }
        return endedStart == start || RoomListSync.firstLoadIsLong(start: start, now: .now)
    }
}
