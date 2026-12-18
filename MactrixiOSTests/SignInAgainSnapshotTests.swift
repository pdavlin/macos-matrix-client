import Core
@testable import MactrixiOS
import SwiftUI
import UIKit
import XCTest

/// MATRIX-324: "Sign In Again" after a soft logout, with the user ID filled
/// in, and after a wrong password.
@MainActor
final class SignInAgainSnapshotTests: SnapshotTestCase {
    func testSignInAgainLight() {
        assertScreen(of: screen(), .light)
    }

    func testSignInAgainDark() {
        assertScreen(of: screen(), .dark)
    }

    func testWrongPasswordLight() {
        assertScreen(of: screen(errorMessage: "Invalid username or password"), .light)
    }

    private func screen(errorMessage: String? = nil) -> SignInAgainView {
        SignInAgainView(
            account: SoftLogoutAccount(userID: "@dev:example.org", homeserverURL: "https://example.org", deviceID: "DEVICE"),
            errorMessage: errorMessage,
            signIn: { _, _ in },
            signOut: {}
        )
    }
}
