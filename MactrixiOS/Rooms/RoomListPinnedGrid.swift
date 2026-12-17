import Models
import SwiftUI
import UI

/// The grid of the favourites at the top of the chat list (MATRIX-305), one
/// row of the list. The placeholder draws it too (`RoomListPlaceholder`).
struct RoomListPinnedGrid<Data: RandomAccessCollection, Tile: View>: View where Data.Element: Identifiable {
    let items: Data
    @ViewBuilder let tile: (Data.Element) -> Tile

    var body: some View {
        LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: RoomListGrid.columns),
            spacing: 4
        ) {
            ForEach(items, content: tile)
        }
        .padding(.vertical, 4)
        .listRowInsets(EdgeInsets(top: 0, leading: 4, bottom: 0, trailing: 4))
        .listRowSeparator(.hidden)
        .selectionDisabled()
    }
}

/// A favourite in the grid: the avatar with the unread mark on its corner,
/// and the name under it (a person's first name, as on the Mac).
///
/// The tile is a `Menu`: a tap opens the chat, a long press opens the menu.
/// With `contextMenu`, the list lifts its whole row and shows the menu of
/// the first tile for every tile (seen on iOS 27.0).
///
/// `Equatable`, as `RoomListChatRow`.
struct RoomListPinnedTile: View, Equatable {
    let model: ChatListRowModel
    /// The chat is open beside the list (iPad).
    let isSelected: Bool
    let imageLoader: (any UI.ImageLoader)?
    let actions: RoomListChatActions?
    let perform: @MainActor (RoomListActionRequest) -> Void
    let open: @MainActor () -> Void

    @State private var showsSnooze = false

    nonisolated static func == (lhs: RoomListPinnedTile, rhs: RoomListPinnedTile) -> Bool {
        lhs.model == rhs.model && lhs.isSelected == rhs.isSelected && lhs.actions == rhs.actions
    }

    var body: some View {
        Menu {
            if let actions {
                RoomListChatMenu(actions: actions, perform: perform)
            }
        } label: {
            RoomListPinnedTileLabel(model: model, isSelected: isSelected, imageLoader: imageLoader)
        } primaryAction: {
            open()
        }
        .menuOrder(.fixed)
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(model.accessibilityLabel)
        .accessibilityValue(model.spokenPreviewAndTime)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { open() }
        .accessibilityActions {
            if let actions {
                if let read = actions.read {
                    RoomListActionButton(request: read, perform: perform)
                }
                RoomListTrailingActions(actions: actions, perform: perform) { showsSnooze = true }
                RoomListActionButton(request: actions.favourite, perform: perform)
            }
        }
        .accessibilityIdentifier("pinnedTile-\(model.id)")
        .modifier(RoomListSnoozeDialog(chatName: model.title, actions: actions, isPresented: $showsSnooze, perform: perform))
    }
}

/// What a tile draws.
struct RoomListPinnedTileLabel: View {
    let model: ChatListRowModel
    let isSelected: Bool
    let imageLoader: (any UI.ImageLoader)?

    private static let avatarSize: CGFloat = 64
    private static let ringWidth: CGFloat = 2

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        VStack(spacing: 6) {
            RoomListAvatar(model: model, size: Self.avatarSize * min(max(scale, 0.9), 1.1), imageLoader: imageLoader)
                .overlay(alignment: .topTrailing) {
                    // A clear ring around the mark, as the network badge
                    // has (MATRIX-194), so it reads on any avatar and on
                    // the selected background.
                    mark
                        .hidden()
                        .background {
                            if RoomListUnreadMark.isShown(for: model) {
                                Capsule()
                                    .padding(-Self.ringWidth)
                                    .blendMode(.destinationOut)
                            }
                        }
                }
                .compositingGroup()
                .overlay(alignment: .topTrailing) { mark }
            Text(model.pinnedTitle)
                .font(.footnote)
                .fontWeight(model.unread.isUnread ? .semibold : .regular)
                .lineLimit(1)
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .background {
            if isSelected {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(Color(.systemFill))
            }
        }
        .contentShape(.rect)
    }

    private var mark: some View {
        RoomListUnreadMark(model: model)
            .offset(x: 4, y: -2)
    }
}
