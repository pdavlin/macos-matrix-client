import Core
@testable import MactrixiOS
import SwiftUI
import UIKit
import XCTest

/// MATRIX-274: the security banner on the iPhone room list, under the
/// navigation bar and above the rows: one item, the first-sign-in pair
/// (unverified and recovery key), and the identity-reset item. MATRIX-319:
/// at the largest text size, the start and the end of a banner that is
/// taller than the screen.
/// `SessionSecurityBannerLayoutTests` checks the same layout by frames on
/// every version.
@MainActor
final class SessionSecurityBannerSnapshotTests: SnapshotTestCase {
    private typealias Item = SampleRoomListItem

    func testOneItemLight() {
        assertScreen(of: shell([.unverified(requested: false)]), .light)
    }

    func testUnverifiedAndRecoveryLight() {
        assertScreen(of: shell([.unverified(requested: false), .recoveryKeyNeeded]), .light)
    }

    func testUnverifiedAndRecoveryDark() {
        assertScreen(of: shell([.unverified(requested: false), .recoveryKeyNeeded]), .dark)
    }

    func testIdentityResetLight() {
        assertScreen(of: shell([.identityReset]), .light)
    }

    /// The title has all its lines.
    func testLargestTextStartLight() {
        assertScreen(of: shell([.identityReset]), .light, textSize: .accessibilityExtraExtraExtraLarge)
    }

    /// The last line of the text and both buttons, with a chat under them.
    func testLargestTextEndDark() {
        assertScreen(
            of: shell([.identityReset], rooms: Array(Item.all.prefix(1))),
            .dark,
            textSize: .accessibilityExtraExtraExtraLarge,
            scrolledToEnd: true
        )
    }

    // MARK: - Views

    private func shell(_ items: [SessionSecurityItem], rooms: [Item] = Item.all) -> some View {
        RoomNavigationShell(
            rooms: rooms,
            isLoading: false,
            imageLoader: nil,
            usesStack: true,
            filter: .constant(.inbox),
            banner: SessionSecurityBanner(model: SessionSecurityModel(appState: AppState()), items: items)
        ) { _ in
            EmptyView()
        }
    }
}
