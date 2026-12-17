import Core
@testable import MactrixiOS
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-320: the pill for a newer TestFlight build, over the bottom toolbar
/// of the chat list with rows behind it, and the same build in Settings.
@MainActor
final class UpdatePillSnapshotTests: SnapshotTestCase {
    func testPillLight() {
        assertScreen(of: list(), .light)
    }

    func testPillDark() {
        assertScreen(of: list(), .dark)
    }

    func testPillLargestTextLight() {
        assertScreen(of: list(), .light, textSize: Self.largest)
    }

    func testPillLargestTextDark() {
        assertScreen(of: list(), .dark, textSize: Self.largest)
    }

    /// MATRIX-319: the security banner is a row there. Its last button scrolls
    /// to a place over the pill.
    func testPillUnderTheSecurityBannerLargestTextLight() {
        let banner = SessionSecurityBanner(model: SessionSecurityModel(appState: AppState()), items: [.identityReset])
        assertScreen(of: list(banner: banner, count: 1), .light, textSize: Self.largest, scrolledToEnd: true)
    }

    /// MATRIX-321: the open drawer covers the pill, and its failure note is
    /// in the drawer.
    func testPillUnderTheOpenDrawerWithAFailureLight() async {
        let runner = RoomListActionRunner { try? await Task.sleep(for: .seconds(3600)) }
        await runner.markAsRead(ChatListUnreadGroup()) { _ in .failed("mark 3 chats as read") }
        var rail = RoomListRail.sample(selection: .inbox)
        rail.marking = RoomListRailMarking(unread: { _ in ChatListUnreadGroup() }, markAsRead: { _ in nil }, runner: runner)
        let shell = RoomNavigationShell(
            rooms: SampleRoomListItem.all,
            isLoading: false,
            imageLoader: nil,
            usesStack: true,
            filter: .constant(.inbox),
            rail: rail,
            drawer: ChatListRailDrawer(isOpen: true),
            actionRunner: runner
        ) { _ in
            EmptyView()
        }
        assertScreen(of: shell.environment(\.testFlightUpdates, .fixture()), .light)
        runner.failureTask?.cancel()
    }

    /// The sync line stays next to the toolbar, and the pill is over it.
    func testPillOverTheSyncLineLight() {
        assertScreen(of: list(sync: .offline), .light)
    }

    func testSettingsLight() {
        assertScreen(of: settings(), .light)
    }

    func testSettingsDark() {
        assertScreen(of: settings(), .dark)
    }

    func testSettingsLargestTextLight() {
        assertScreen(of: settings(), .light, textSize: Self.largest, scrolledToEnd: true)
    }

    // MARK: - Views

    private static let largest = UIContentSizeCategory.accessibilityExtraExtraExtraLarge

    private func list(
        sync: SyncStatusLine = .hidden,
        banner: SessionSecurityBanner? = nil,
        count: Int = 30
    ) -> some View {
        RoomNavigationShell(
            rooms: (0 ..< count).map { SampleRoomListItem(id: "!\($0)", title: "Sample chat \($0)") },
            isLoading: false,
            imageLoader: nil,
            usesStack: true,
            filter: .constant(.inbox),
            search: RoomListSearch(results: { _ in nil }, setActive: { _ in }),
            sync: RoomListSync(line: sync) {},
            banner: banner
        ) { _ in
            EmptyView()
        }
        .environment(\.testFlightUpdates, .fixture())
    }

    private func settings() -> some View {
        SettingsView(fixtureNotifications: .isOn)
            .environment(AppState())
            .environment(\.testFlightUpdates, .fixture())
    }
}
