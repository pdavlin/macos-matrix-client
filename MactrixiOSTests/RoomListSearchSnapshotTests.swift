@testable import MactrixiOS
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-247: the chat search results, the empty search, and the Low
/// Priority list with its title and filter menu, in light and dark.
@MainActor
final class RoomListSearchSnapshotTests: SnapshotTestCase {
    private typealias Item = SampleRoomListItem

    // MARK: Search results

    func testSearchResultsLight() {
        assertScreen(of: list(searchResults: Self.results), .light)
    }

    func testSearchResultsDark() {
        assertScreen(of: list(searchResults: Self.results), .dark)
    }

    func testNoSearchResults() {
        assertScreen(of: list(searchResults: []), .light)
    }

    // MARK: Low Priority

    func testLowPriorityListLight() {
        assertScreen(of: lowPriorityShell(), .light)
    }

    func testLowPriorityListDark() {
        assertScreen(of: lowPriorityShell(), .dark)
    }

    // MARK: - Views

    private static let results = [
        QuickSwitcherRoom(id: "!old", name: "Book club", canonicalAlias: "#books:example.org", recencyRank: 140),
        QuickSwitcherRoom(id: "!dm", name: "Bob (Signal)", isDirect: true, directUserId: "@signal_bob:example.org", recencyRank: 3),
        QuickSwitcherRoom(id: "!eng", name: "#backend (Slack)", recencyRank: 12),
    ]

    private func list(searchResults: [QuickSwitcherRoom]) -> some View {
        NavigationStack {
            RoomListView(
                chats: Item.all.map { RoomListChat.room($0) },
                searchResults: searchResults,
                isLoading: false,
                imageLoader: nil,
                selection: nil
            )
        }
    }

    private func lowPriorityShell() -> some View {
        RoomNavigationShell(
            rooms: [Item](),
            isLoading: false,
            imageLoader: nil,
            usesStack: true,
            filter: .constant(.lowPriority)
        ) { _ in
            EmptyView()
        }
    }
}
