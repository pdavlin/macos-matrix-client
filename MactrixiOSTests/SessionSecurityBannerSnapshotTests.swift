import Core
@testable import MactrixiOS
import SwiftUI
import UIKit
import XCTest

/// MATRIX-274: the security banner on the iPhone room list, under the
/// navigation bar and above the rows: one item, the first-sign-in pair
/// (unverified and recovery key), and the identity-reset item.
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

    // MARK: - Views

    private func shell(_ items: [SessionSecurityItem]) -> some View {
        RoomNavigationShell(
            rooms: Item.all,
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
