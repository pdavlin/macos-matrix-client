import Core
@testable import MactrixiOS
import SnapshotTesting
import SwiftUI
import UIKit
import XCTest

/// MATRIX-274: the security banner on the iPhone room list, under the
/// navigation bar and above the rows: one item, the first-sign-in pair
/// (unverified and recovery key), and the identity-reset item.
///
/// The references hold for one simulator runtime and device
/// (`SnapshotRuntime`, in `ThreadSnapshotTests.swift`); another runtime, as
/// on CI, skips these tests. `SessionSecurityBannerLayoutTests` checks the
/// same layout by frames on every runtime. To record again: delete
/// `__Snapshots__/SessionSecurityBannerSnapshotTests`, run the tests one
/// time (they record and fail), then run them again.
@MainActor
final class SessionSecurityBannerSnapshotTests: XCTestCase {
    private typealias Item = SampleRoomListItem

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(SnapshotRuntime.matchesReferences, SnapshotRuntime.skipReason)
    }

    func testOneItemLight() {
        assertSnapshot(of: shell([.unverified(requested: false)]), as: image(.light), named: "light")
    }

    func testUnverifiedAndRecoveryLight() {
        assertSnapshot(of: shell([.unverified(requested: false), .recoveryKeyNeeded]), as: image(.light), named: "light")
    }

    func testUnverifiedAndRecoveryDark() {
        assertSnapshot(of: shell([.unverified(requested: false), .recoveryKeyNeeded]), as: image(.dark), named: "dark")
    }

    func testIdentityResetLight() {
        assertSnapshot(of: shell([.identityReset]), as: image(.light), named: "light")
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
        .frame(width: 402, height: 874)
    }

    /// A fixed light or dark appearance, so the image does not follow the
    /// simulator's.
    private func image<Content: View>(_ style: UIUserInterfaceStyle) -> Snapshotting<Content, UIImage> {
        .image(layout: .sizeThatFits, traits: UITraitCollection(userInterfaceStyle: style))
    }
}
