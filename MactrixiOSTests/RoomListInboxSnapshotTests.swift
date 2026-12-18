@testable import MactrixiOS
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-248: the chat list with a merged chat as one row, the Archived
/// list and its empty state, the Snoozed list (MATRIX-268: the "Snoozed
/// until" note under each name) and its empty state, and the search
/// results with a merged chat and the archived and snoozed marks, in light
/// and dark. MATRIX-290: the Unread empty state and the filter choices.
/// MATRIX-253: the Drafts list, with the "Draft:" line of a room and of a
/// merged chat, and its empty state.
@MainActor
final class RoomListInboxSnapshotTests: SnapshotTestCase {
    private typealias Item = SampleRoomListItem

    // MARK: Merged chat

    func testMergedChatRowLight() {
        assertScreen(of: inboxShell(), .light)
    }

    func testMergedChatRowDark() {
        assertScreen(of: inboxShell(), .dark)
    }

    // MARK: Archived and Snoozed

    func testArchivedListLight() {
        assertScreen(of: archivedShell(), .light)
    }

    func testArchivedListDark() {
        assertScreen(of: archivedShell(), .dark)
    }

    /// MATRIX-268: each row of the Snoozed list says when its snooze ends,
    /// a room and a merged chat alike.
    func testSnoozedListLight() {
        assertScreen(of: snoozedShell(), .light)
    }

    func testSnoozedListDark() {
        assertScreen(of: snoozedShell(), .dark)
    }

    func testNoArchivedChats() {
        assertScreen(of: emptyShell(.archived), .light)
    }

    func testNoSnoozedChats() {
        assertScreen(of: emptyShell(.snoozed), .light)
    }

    // MARK: Unread (MATRIX-290)

    func testNoUnreadChats() {
        assertScreen(of: emptyShell(.unread), .light)
    }

    /// The filter button's choices, as its popover shows them, with
    /// Unread shown.
    func testFilterChoicesLight() {
        assertPicture(of: filterChoices(), .light)
    }

    func testFilterChoicesDark() {
        assertPicture(of: filterChoices(), .dark)
    }

    // MARK: Drafts (MATRIX-253)

    func testDraftsListLight() {
        assertScreen(of: draftsShell(), .light)
    }

    func testDraftsListDark() {
        assertScreen(of: draftsShell(), .dark)
    }

    func testNoDrafts() {
        assertScreen(of: emptyShell(.drafts), .light)
    }

    // MARK: Search marks

    func testSearchResultsWithMarksLight() {
        assertScreen(of: searchList(), .light)
    }

    func testSearchResultsWithMarksDark() {
        assertScreen(of: searchList(), .dark)
    }

    // MARK: - Views

    private static let rooms = Item.sethMembers + Item.all

    /// "!dm1" is archived; the merged chat with Seth is in the Inbox.
    private static var inbox: InboxStateDocument {
        var inbox = InboxStateDocument()
        inbox.archive(["!dm1"], at: Date(timeIntervalSince1970: 1_800_000_000))
        return inbox
    }

    private func inboxShell() -> some View {
        shell(filter: .inbox, chats: Item.chats(Self.rooms, inbox: Self.inbox))
    }

    private func archivedShell() -> some View {
        shell(filter: .archived, chats: Item.chats(Self.rooms, inbox: Self.inbox, filter: .archived))
    }

    /// "!dm2" is snoozed for an hour and the merged chat with Seth until
    /// tomorrow, from the sample lists' now.
    private func snoozedShell() -> some View {
        let now = Item.newest
        var inbox = InboxStateDocument()
        inbox.snooze(["!dm2"], until: now.addingTimeInterval(3600), at: now)
        inbox.snooze(["!seth-wa", "!seth-signal"], until: now.addingTimeInterval(24 * 3600), at: now)
        return shell(filter: .snoozed, chats: Item.chats(Self.rooms, inbox: inbox, filter: .snoozed))
    }

    /// A room and the merged chat with Seth have a draft.
    private func draftsShell() -> some View {
        let drafts = ChatListDrafts(rooms: ["!dm1": "See you at 6"], merges: ["merged-seth": "Did you get the tickets?"])
        return shell(filter: .drafts, chats: Item.chats(Self.rooms, filter: .drafts, drafts: drafts))
    }

    private func filterChoices() -> some View {
        RoomListFilterChoices(selection: .unread) { _ in }
            .background(Color(.systemBackground))
    }

    private func emptyShell(_ filter: ChatListFilter) -> some View {
        shell(filter: filter, chats: [])
    }

    private func shell(filter: ChatListFilter, chats: [RoomListChat<Item>]) -> some View {
        RoomNavigationShell(
            rooms: Self.rooms,
            chats: chats,
            isLoading: false,
            imageLoader: nil,
            usesStack: true,
            filter: .constant(filter)
        ) { _ in
            EmptyView()
        }
    }

    /// The results as `ChatListSearch` builds them: the merged chat with
    /// Seth (snoozed), an archived room, and a room in the Inbox.
    private func searchList() -> some View {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let directory = [
            QuickSwitcherRoom(id: "!seth-wa", name: "Seth (WhatsApp)", isDirect: true, recencyRank: 0),
            QuickSwitcherRoom(id: "!seth-signal", name: "Seth (Signal)", isDirect: true, recencyRank: 4),
            QuickSwitcherRoom(id: "!sets", name: "Set designers", canonicalAlias: "#sets:example.org", recencyRank: 7),
            QuickSwitcherRoom(id: "!old", name: "Settlers book club", recencyRank: 140),
        ]
        var inbox = InboxStateDocument()
        inbox.archive(["!old"], at: now)
        inbox.snooze(["!seth-wa", "!seth-signal"], until: now.addingTimeInterval(3600), at: now)
        let results = ChatListSearch.results(
            in: directory,
            query: "set",
            merges: Item.sethMerge,
            inbox: inbox,
            now: now
        ) ?? []
        return NavigationStack {
            RoomListView(
                chats: Item.all.map { RoomListChat.room($0) },
                searchResults: results,
                isLoading: false,
                imageLoader: nil,
                selection: nil
            )
        }
    }
}
