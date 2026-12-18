import AppKit
import SnapshotTesting
import SwiftUI
import Testing
@testable import UI

/// MATRIX-309: the Mac's screen when the saved session did not open, with
/// Retry and Sign In, and while a new try runs. Local gate only, as the
/// other snapshots (contract R-8).
@MainActor
struct RestoreFailedSnapshotTests {
    private func screen(
        isTrying: Bool,
        canRetry: Bool = true,
        place: RestoreFailedView.Place
    ) -> NSHostingController<AnyView> {
        let controller = NSHostingController(
            rootView: AnyView(
                RestoreFailedView(isTrying: isTrying, canRetry: canRetry, retry: {}, place: place)
                    .frame(width: 480, height: 320)
                    .background(Color(NSColor.windowBackgroundColor))
            )
        )
        controller.view.frame.size = CGSize(width: 480, height: 320)
        controller.view.appearance = NSAppearance(named: .aqua)
        return controller
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func mainWindow() {
        assertSnapshot(of: screen(isTrying: false, place: .mainWindow(signIn: {})), as: .scaledImage)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func whileARestoreRuns() {
        assertSnapshot(of: screen(isTrying: true, place: .mainWindow(signIn: {})), as: .scaledImage)
    }

    /// A room window: the main window has Sign In.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func roomWindow() {
        assertSnapshot(of: screen(isTrying: false, place: .roomWindow(showMainWindow: {})), as: .scaledImage)
    }

    /// No Retry while the main window shows the sign-in.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func roomWindowDuringASignIn() {
        assertSnapshot(of: screen(isTrying: false, canRetry: false, place: .roomWindow(showMainWindow: {})), as: .scaledImage)
    }
}
