import AppKit
import SnapshotTesting
import SwiftUI
import Testing
@testable import UI

/// MATRIX-324: the Mac's "Sign In Again" after a soft logout, with the user
/// ID filled in, and after a wrong password. Local gate only, as the other
/// snapshots (contract R-8). The screen has text fields, so the tests use
/// `assertTextFieldSnapshot` (MATRIX-158). No picture while the sign-in
/// runs: its spinner moves.
@MainActor
struct SignInAgainSnapshotTests {
    private func screen(
        password: String = "",
        errorMessage: String? = nil
    ) -> NSHostingController<AnyView> {
        let controller = NSHostingController(
            rootView: AnyView(
                SignInAgainView(
                    userID: "@dev:example.org",
                    username: .constant("@dev:example.org"),
                    password: .constant(password),
                    isSigningIn: false,
                    errorMessage: errorMessage,
                    signIn: {},
                    signOut: {}
                )
                .frame(width: 560, height: 480)
                .background(Color(NSColor.windowBackgroundColor))
            )
        )
        controller.view.frame.size = CGSize(width: 560, height: 480)
        controller.view.appearance = NSAppearance(named: .aqua)
        return controller
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func empty() {
        assertTextFieldSnapshot(of: screen(), as: .scaledImage)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func wrongPassword() {
        assertTextFieldSnapshot(of: screen(password: "secret", errorMessage: "Invalid username or password"), as: .scaledImage)
    }
}
