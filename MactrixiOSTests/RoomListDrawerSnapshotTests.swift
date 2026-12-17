@testable import MactrixiOS
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-277: the rail drawer open over the iPhone room list (the Inbox,
/// two spaces, two labels, with the rail's badges and a muted label), in
/// light and dark, and with a label chosen (the drawer closed, the label's
/// name as the list title).
/// `RoomListDrawerTests` checks the drawer by frames on every version.
@MainActor
final class RoomListDrawerSnapshotTests: SnapshotTestCase {
    private typealias Item = SampleRoomListItem

    func testOpenDrawerLight() {
        assertScreen(of: shell(selection: .inbox, isOpen: true), .light)
    }

    func testOpenDrawerDark() {
        assertScreen(of: shell(selection: .inbox, isOpen: true), .dark)
    }

    /// The chosen label has the selected background.
    func testOpenDrawerWithALabelChosenLight() {
        assertScreen(of: shell(selection: .label("work"), isOpen: true), .light)
    }

    /// The drawer closed with a label chosen: the label's name is the title.
    func testLabelChosenLight() {
        assertScreen(of: shell(selection: .label("work"), isOpen: false), .light)
    }

    /// MATRIX-321: the open drawer covers the message under the list, so it
    /// shows the message too.
    func testOpenDrawerWithAFailureLight() async {
        let runner = RoomListActionRunner { try? await Task.sleep(for: .seconds(3600)) }
        await runner.markAsRead(ChatListUnreadGroup()) { _ in .failed("mark 3 chats as read") }
        assertScreen(of: shell(selection: .inbox, isOpen: true, runner: runner), .light)
        runner.failureTask?.cancel()
    }

    // MARK: - Views

    private func shell(selection: ChatListRailFilter, isOpen: Bool, runner: RoomListActionRunner? = nil) -> some View {
        var rail = RoomListRail.sample(selection: selection)
        rail.marking = runner.map { RoomListRailMarking(unread: { _ in ChatListUnreadGroup() }, markAsRead: { _ in nil }, runner: $0) }
        return RoomNavigationShell(
            rooms: Item.all,
            isLoading: false,
            imageLoader: nil,
            usesStack: true,
            filter: .constant(.inbox),
            rail: rail,
            drawer: ChatListRailDrawer(isOpen: isOpen),
            actionRunner: runner
        ) { _ in
            EmptyView()
        }
    }
}
