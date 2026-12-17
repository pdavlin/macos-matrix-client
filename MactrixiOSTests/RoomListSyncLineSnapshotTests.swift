import Core
@testable import MactrixiOS
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-242: the chat list's sync line at the bottom of the list: "Sync
/// stopped" and "Offline" with Retry, "Connecting…" with no button, and no
/// line while sync runs, in light and dark.
@MainActor
final class RoomListSyncLineSnapshotTests: SnapshotTestCase {
    private typealias Item = SampleRoomListItem

    func testSyncStoppedLight() {
        assertScreen(of: shell(.stopped), .light)
    }

    func testSyncStoppedDark() {
        assertScreen(of: shell(.stopped), .dark)
    }

    func testOfflineLight() {
        assertScreen(of: shell(.offline), .light)
    }

    func testConnectingLight() {
        assertScreen(of: shell(.connecting), .light)
    }

    /// Sync runs: the list has no line.
    func testNoLineWhileSyncRuns() {
        assertScreen(of: shell(.hidden), .light)
    }

    // MARK: - Views

    private func shell(_ line: SyncStatusLine) -> some View {
        RoomNavigationShell(
            rooms: Item.all,
            isLoading: false,
            imageLoader: nil,
            usesStack: true,
            filter: .constant(.inbox),
            sync: RoomListSync(line: line) {}
        ) { _ in
            EmptyView()
        }
    }
}
