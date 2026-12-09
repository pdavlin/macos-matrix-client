@testable import MactrixiOS
import Models
import SnapshotTesting
import SwiftUI
import UIKit
import XCTest

/// MATRIX-277: the rail drawer open over the iPhone room list (the Inbox,
/// two spaces, two labels, with the rail's badges and a muted label), in
/// light and dark, and with a label chosen (the drawer closed, the label's
/// name as the list title).
///
/// The references hold for one simulator runtime and device
/// (`SnapshotRuntime`, in `ThreadSnapshotTests.swift`); another runtime, as
/// on CI, skips these tests. `RoomListDrawerTests` checks the drawer by
/// frames on every runtime. To record again: delete
/// `__Snapshots__/RoomListDrawerSnapshotTests`, run the tests one time
/// (they record and fail), then run them again.
@MainActor
final class RoomListDrawerSnapshotTests: XCTestCase {
    private typealias Item = SampleRoomListItem

    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(SnapshotRuntime.matchesReferences, SnapshotRuntime.skipReason)
    }

    func testOpenDrawerLight() {
        assertSnapshot(of: shell(selection: .inbox, isOpen: true), as: image(.light), named: "light")
    }

    func testOpenDrawerDark() {
        assertSnapshot(of: shell(selection: .inbox, isOpen: true), as: image(.dark), named: "dark")
    }

    /// The chosen label has the selected background.
    func testOpenDrawerWithALabelChosenLight() {
        assertSnapshot(of: shell(selection: .label("work"), isOpen: true), as: image(.light), named: "light")
    }

    /// The drawer closed with a label chosen: the label's name is the title.
    func testLabelChosenLight() {
        assertSnapshot(of: shell(selection: .label("work"), isOpen: false), as: image(.light), named: "light")
    }

    // MARK: - Views

    private func shell(selection: ChatListRailFilter, isOpen: Bool) -> some View {
        RoomNavigationShell(
            rooms: Item.all,
            isLoading: false,
            imageLoader: nil,
            usesStack: true,
            filter: .constant(.inbox),
            rail: RoomListRail.sample(selection: selection),
            drawer: ChatListRailDrawer(isOpen: isOpen)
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
