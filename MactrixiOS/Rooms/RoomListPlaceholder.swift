import Models
import SwiftUI

/// The chat list's shape while the rows load (MATRIX-297): the pinned grid
/// and the rows, redacted. They are the views of the real list (MATRIX-305),
/// so they have its metrics. No text, no spinner, and no motion. The launch
/// restore and the first load both show it, so they look like one state.
///
/// A section of the chat list, not a second list over it: the navigation
/// bar's large title is in the list's scroll view, so a second list took the
/// title with it when it faded out.
///
/// **The grid.** Before the load nothing tells how many favourites there
/// are, and a wrong guess moves every row by the height of the grid. So the
/// list keeps the count that it last showed (`RoomListFavouriteMemory`), and
/// the placeholder draws that many tiles: the favourites change seldom, so
/// the rows most often do not move. Before the first load on a device it
/// draws one full row of tiles.
///
/// VoiceOver reads one element: "Loading chats".
struct RoomListPlaceholder: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    /// Enough rows for the tallest screen, the 13-inch iPad in portrait.
    private static let rows: [ChatListRowModel] = {
        let titles = [13, 8, 17, 11, 15, 9, 14, 12]
        let previews = [64, 22, 58, 30, 70, 12, 60, 26]
        return (0 ..< 24).map { index in
            ChatListRowModel(
                id: "\(index)",
                title: String(repeating: "n", count: titles[index % titles.count]),
                preview: String(repeating: "nnnnn ", count: previews[index % previews.count] / 6),
                timestamp: "00:00"
            )
        }
    }()

    private static let tiles: [ChatListRowModel] = {
        let names = [6, 8, 5, 7]
        return (0 ..< RoomListFavouriteMemory.limit).map { index in
            ChatListRowModel(id: "tile\(index)", title: String(repeating: "n", count: names[index % names.count]))
        }
    }()

    var body: some View {
        let tileCount = RoomListGrid.showsGrid(isAccessibilitySize: typeSize.isAccessibilitySize)
            ? RoomListFavouriteMemory.count
            : 0
        Section {
            if tileCount > 0 {
                RoomListPinnedGrid(items: Self.tiles.prefix(tileCount)) { tile in
                    RoomListPinnedTileLabel(model: tile, isSelected: false, imageLoader: nil)
                }
                .redacted(reason: .placeholder)
                .modifier(LoadingElement(isSpoken: true))
            }
            ForEach(Self.rows) { row in
                RoomListRow(model: row, imageLoader: nil)
                    .redacted(reason: .placeholder)
                    .modifier(RoomListRowInsets())
                    .selectionDisabled()
                    .modifier(LoadingElement(isSpoken: tileCount == 0 && row.id == Self.rows.first?.id))
            }
        }
        .listSectionSeparator(.hidden, edges: .top)
    }

    /// The one element that VoiceOver reads, or a hidden one.
    private struct LoadingElement: ViewModifier {
        let isSpoken: Bool

        func body(content: Content) -> some View {
            if isSpoken {
                content
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Loading chats")
                    .accessibilityIdentifier("roomListLoading")
            } else {
                content
                    .accessibilityHidden(true)
            }
        }
    }
}

/// The number of favourites that the chat list last showed, for the next
/// launch's placeholder. A number only, with no chat data.
enum RoomListFavouriteMemory {
    static let key = "roomListFavouriteCount"
    /// Enough tiles for a tall screen.
    static let limit = 32

    static var count: Int {
        get {
            guard let stored = UserDefaults.standard.object(forKey: key) as? Int else { return RoomListGrid.columns }
            return min(max(stored, 0), limit)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: key)
        }
    }

    /// Whether the list shows the favourites that the next launch shows: the
    /// Inbox, with no filter and no space or label. `rail` is nil for a list
    /// with no rail.
    static func isCounted(filter: ChatListFilter, rail: ChatListRailFilter?) -> Bool {
        filter == .inbox && (rail ?? .inbox) == .inbox
    }

    /// For a sign-out: the next account has other favourites.
    static func remove() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}
