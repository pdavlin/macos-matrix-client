import Models
import SwiftUI
import UI

/// The room list: the iPhone stack root and the iPad sidebar. Rows are
/// `NavigationLink(value:)` with the chat ID. In a `NavigationStack` the link
/// pushes onto the path; in a `NavigationSplitView` sidebar it sets the
/// `selection` binding. Pass `nil` for a stack so the list is not selectable.
///
/// MATRIX-305 (design C): the invites, then the favourites as a grid, then
/// every other chat in one list by recency (`RoomListLayout`). The rows and
/// the tiles have actions (`RoomListChatActions`). The list is opaque, with
/// no glass.
///
/// MATRIX-247: while the search field holds a query, the list shows the
/// search results in place of the chats. A result is a link with the room
/// id too, so a tap opens the room as a tap on a row does.
///
/// MATRIX-248: a merged chat is one row. MATRIX-280: its link holds the
/// merged chat's ID, so a tap opens the merged chat. A search result of a
/// merged chat names its newest member room; `chatShowing` turns that into
/// the merged chat's ID.
struct RoomListView<Item: RoomListItem>: View {
    let chats: [RoomListChat<Item>]
    /// The search results, best first, or nil to show the chats.
    var searchResults: [QuickSwitcherRoom]?
    /// The chat ID that shows a room ID: the room's merged chat, else the
    /// room (`MergedChatSelection.selection(showing:document:)`).
    var chatShowing: @MainActor (String) -> String = { $0 }
    /// Whether an empty list shows the placeholder rows (MATRIX-297) and not
    /// the filter's empty state.
    let isLoading: Bool
    let imageLoader: (any UI.ImageLoader)?
    let selection: Binding<String?>?
    /// The verification and recovery banner as the first row (MATRIX-319).
    /// The search results do not have it: a banner can be taller than the
    /// screen, and the results would start under it.
    var banner: SessionSecurityBanner?
    /// The list's filter, for the empty state and the inbox actions.
    var filter: ChatListFilter = .inbox
    /// Loads the next page of rooms. Called when the last row shows.
    var loadMore: (@MainActor () -> Void)?
    /// The actions and the typing state of the chats.
    var service = RoomListChatService()
    /// Runs the actions, and tells how they ended.
    var actionRunner = RoomListActionRunner()
    /// Whether this list's number of favourites is the next launch's
    /// (`RoomListFavouriteMemory.isCounted(filter:rail:)`).
    var countsFavourites = false
    /// Opens a chat ID, for a tile of the grid: a tile is not a link.
    var openChat: @MainActor (String) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = RoomListLayout(chats: chats)
        let showsPlaceholder = isLoading && searchResults == nil && layout.isEmpty
        let banner = banner?.isEmpty == false ? banner : nil

        Group {
            if let selection {
                List(selection: selection) {
                    content(layout, showsPlaceholder: showsPlaceholder, banner: banner)
                }
            } else {
                List {
                    content(layout, showsPlaceholder: showsPlaceholder, banner: banner)
                }
            }
        }
        .listStyle(.plain)
        .modifier(RoomListEndOverBar(lastRowID: searchResults.map { $0.last?.id } ?? layout.lastChatID))
        .overlay {
            if let searchResults {
                if searchResults.isEmpty {
                    ContentUnavailableView.search
                        .accessibilityIdentifier("roomSearchEmpty")
                }
            } else if layout.isEmpty, !isLoading, banner == nil {
                RoomListEmptyState(filter: filter)
            }
        }
        .scrollDisabled(showsPlaceholder && banner == nil)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: showsPlaceholder)
        .sensoryFeedback(trigger: actionRunner.outcome) { _, outcome in
            outcome?.hasFailed == true ? .error : .impact(weight: .light)
        }
        .onChange(of: countsFavourites && !layout.isEmpty ? layout.favourites.count : nil, initial: true) { _, count in
            if let count { RoomListFavouriteMemory.count = count }
        }
    }

    @ViewBuilder
    private func content(
        _ layout: RoomListLayout<Item>,
        showsPlaceholder: Bool,
        banner: SessionSecurityBanner?
    ) -> some View {
        if searchResults == nil, let banner {
            Section {
                banner
                    // Its ideal height. With the height that the list
                    // proposes, a button or a title can cut its text to one
                    // line, also when the row has space for two.
                    .fixedSize(horizontal: false, vertical: true)
                    // The buttons with no style of their own. With the
                    // list's default style, a tap anywhere on the row is a
                    // tap on them.
                    .buttonStyle(.borderless)
                if layout.isEmpty, !isLoading {
                    // Under the banner, and not behind it.
                    RoomListEmptyState(filter: filter)
                }
            }
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listSectionSeparator(.hidden)
        }
        if let searchResults {
            ForEach(searchResults) { room in
                NavigationLink(value: chatShowing(ChatListSearch.roomToOpen(room))) {
                    RoomSearchRow(room: room, imageLoader: imageLoader)
                }
                .navigationLinkIndicatorVisibility(.hidden)
                .modifier(RoomListRowInsets())
            }
        } else if showsPlaceholder {
            RoomListPlaceholder()
        } else {
            if !layout.invites.isEmpty {
                Section("Invites") {
                    rows(layout.invites, isInvite: true, lastChatID: layout.lastChatID)
                }
                .listSectionSeparator(.hidden, edges: .top)
            }
            Section {
                if !RoomListGrid.showsGrid(isAccessibilitySize: typeSize.isAccessibilitySize) {
                    rows(layout.favourites, showsFavouriteMark: true, lastChatID: layout.lastChatID)
                } else if !layout.favourites.isEmpty {
                    grid(layout.favourites, lastChatID: layout.lastChatID)
                }
                rows(layout.list, lastChatID: layout.lastChatID)
            }
            .listSectionSeparator(.hidden, edges: .top)
        }
    }

    private func rows(
        _ chats: [RoomListChat<Item>],
        isInvite: Bool = false,
        showsFavouriteMark: Bool = false,
        lastChatID: String?
    ) -> some View {
        ForEach(chats) { chat in
            RoomListChatRow(
                model: chat.model,
                actions: isInvite ? nil : actions(of: chat),
                roomIDs: chat.rowRooms.map(\.id),
                isInvite: isInvite,
                showsFavouriteMark: showsFavouriteMark,
                imageLoader: imageLoader,
                service: service,
                perform: { perform($0, on: chat) },
                appearance: RoomListChatAppearance(chat: chat, loadMore: chat.id == lastChatID ? loadMore : nil)
            )
            .equatable()
        }
        // Not in the row: the list does not see insets in an `Equatable`
        // view.
        .modifier(RoomListRowInsets())
    }

    private func grid(_ favourites: [RoomListChat<Item>], lastChatID: String?) -> some View {
        RoomListPinnedGrid(items: favourites) { chat in
            RoomListPinnedTile(
                model: chat.model,
                isSelected: selection?.wrappedValue == chat.id,
                imageLoader: imageLoader,
                actions: actions(of: chat),
                perform: { perform($0, on: chat) },
                open: { openChat(chat.id) }
            )
            .equatable()
            .modifier(RoomListChatAppearance(chat: chat, loadMore: chat.id == lastChatID ? loadMore : nil))
        }
    }

    private func actions(of chat: RoomListChat<Item>) -> RoomListChatActions {
        RoomListChatActions(
            chat: chat,
            placement: filter.inboxPlacement,
            isOpen: selection?.wrappedValue == chat.id,
            isLowPriority: service.isLowPriority
        )
    }

    private func perform(_ request: RoomListActionRequest, on chat: RoomListChat<Item>) {
        Task { await actionRunner.perform(request, chat: chat.model.title, service: service) }
    }
}

/// Keeps the last row over the bar under the list (MATRIX-299). When a
/// message comes while the list is scrolled to its end, the list moves up
/// with the bar. Else the bar would cover the last chat until the user
/// scrolls. A list at its top does not move.
///
/// The list is not at its end while it scrolls there, so the follow keeps
/// the end for the time of the scroll. Then a second message during the
/// scroll also moves the list up. The follow ends after 0.5 s, when the
/// list arrives, when it moves away from the end, or at a touch: so a list
/// that another scroll took to its top stays there. The completion of
/// `withAnimation` does not wait for a scroll of the list, so the follow
/// has a time limit.
private struct RoomListEndOverBar: ViewModifier {
    let lastRowID: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The end of the follow. In the past: no follow.
    @State private var followsEndUntil = Date.distantPast

    private struct End: Equatable {
        let inset: CGFloat
        let offset: CGFloat
        let isScrolledTo: Bool
    }

    func body(content: Content) -> some View {
        ScrollViewReader { proxy in
            content
                .onScrollGeometryChange(for: End.self) { geometry in
                    let inset = geometry.contentInsets.bottom
                    let top = geometry.contentOffset.y
                    let end = top + geometry.containerSize.height - inset
                    return End(
                        inset: inset,
                        offset: top,
                        isScrolledTo: top > 1 - geometry.contentInsets.top && end >= geometry.contentSize.height - 1
                    )
                } action: { old, new in
                    if new.isScrolledTo || new.offset < old.offset - 1 {
                        followsEndUntil = .distantPast
                    }
                    let follows = Date.now < followsEndUntil
                    guard !new.isScrolledTo, old.isScrolledTo || follows, new.inset > old.inset, let lastRowID else {
                        return
                    }
                    let animation: Animation? = reduceMotion ? nil : .easeOut(duration: 0.2)
                    followsEndUntil = animation == nil ? .distantPast : .now.addingTimeInterval(0.5)
                    withAnimation(animation) {
                        proxy.scrollTo(lastRowID, anchor: .bottom)
                    }
                }
                .onScrollPhaseChange { _, phase in
                    if phase == .tracking || phase == .interacting {
                        followsEndUntil = .distantPast
                    }
                }
        }
    }
}

/// The insets of the list's rows, the same for the placeholder's.
struct RoomListRowInsets: ViewModifier {
    func body(content: Content) -> some View {
        content.listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 0, trailing: 16))
    }
}

/// Tells a chat's rooms that a row or a tile of it is on the screen, for
/// the avatar's members (MATRIX-278), and loads the next page when the last
/// chat shows (MATRIX-247).
struct RoomListChatAppearance: ViewModifier {
    /// The chat is the last one, so it loads the next page.
    let loadsMore: Bool
    private let didAppear: @MainActor () -> Void
    private let didDisappear: @MainActor () -> Void

    /// `loadMore` is nil for a chat that is not the last one.
    @MainActor
    init(chat: RoomListChat<some RoomListItem>, loadMore: (@MainActor () -> Void)?) {
        loadsMore = loadMore != nil
        didAppear = {
            chat.rowRooms.forEach { $0.chatListRowDidAppear() }
            loadMore?()
        }
        didDisappear = { chat.rowRooms.forEach { $0.chatListRowDidDisappear() } }
    }

    func body(content: Content) -> some View {
        content
            .onAppear(perform: didAppear)
            .onDisappear(perform: didDisappear)
    }
}

/// One chat of the list: its row, as a link with the chat ID, and its
/// actions.
///
/// Each room change evaluates the list, and SwiftUI then also evaluates the
/// rows that it keeps from before, off the screen too. The row is
/// `Equatable` on what it shows and does, so a chat that did not change
/// costs the comparison and not its link, actions, and menu (measured for
/// MATRIX-305 with 300 chats).
///
/// The row reads the typing state itself, and not the list: a typing notice
/// evaluates the rows and not the list.
struct RoomListChatRow: View, Equatable {
    let model: ChatListRowModel
    let actions: RoomListChatActions?
    /// The chat's rooms. The row shows their typing state.
    let roomIDs: [String]
    let isInvite: Bool
    let showsFavouriteMark: Bool
    let imageLoader: (any UI.ImageLoader)?
    let service: RoomListChatService
    let perform: @MainActor (RoomListActionRequest) -> Void
    let appearance: RoomListChatAppearance

    /// The image loader, the service, and `perform` are left out. The first
    /// two are the session's, and they stay while the list shows. `perform`
    /// adds only the chat's name, which is in `model`.
    nonisolated static func == (lhs: RoomListChatRow, rhs: RoomListChatRow) -> Bool {
        lhs.model == rhs.model && lhs.actions == rhs.actions && lhs.roomIDs == rhs.roomIDs
            && lhs.isInvite == rhs.isInvite && lhs.showsFavouriteMark == rhs.showsFavouriteMark
            && lhs.appearance.loadsMore == rhs.appearance.loadsMore
    }

    var body: some View {
        NavigationLink(value: model.id) {
            RoomListRow(model: typingModel, showsFavouriteMark: showsFavouriteMark, imageLoader: imageLoader)
                .task(id: roomIDs) {
                    guard !isInvite else { return }
                    await service.watchTyping(roomIDs)
                }
        }
        .navigationLinkIndicatorVisibility(.hidden)
        .modifier(RoomListRowActions(chatName: model.title, actions: actions, perform: perform))
        .accessibilityIdentifier("roomRow-\(model.id)")
        .modifier(appearance)
    }

    private var typingModel: ChatListRowModel {
        var model = model
        model.typingNames = isInvite ? [] : service.typingNames(roomIDs)
        return model
    }
}

/// One search result (MATRIX-247): the avatar and the name with the metrics
/// of the list's rows (MATRIX-305), and the room's alias under the name when it has one.
///
/// MATRIX-248: a merged chat's result has the merged name and avatar. An
/// archived or snoozed chat shows its ⌘K mark ("Archived", "Snoozed until
/// …", the result's `detail`) in place of the alias, as ⌘K shows the detail
/// in place of the alias.
struct RoomSearchRow: View {
    let room: QuickSwitcherRoom
    let imageLoader: (any UI.ImageLoader)?

    @ScaledMetric(relativeTo: .body) private var scale: CGFloat = 1

    var body: some View {
        HStack(spacing: 12) {
            // MATRIX-278: the ⌘K result's avatar, image or initials.
            UI.ChatListAvatar(model: room.avatarModel, size: RoomListRow.avatarSize(scale: scale), imageLoader: imageLoader)
            VStack(alignment: .leading, spacing: 2) {
                Text(room.name)
                    .lineLimit(1)
                if let subtitle = room.detail ?? room.canonicalAlias {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("roomSearchResult")
    }
}

struct RoomListEmptyState: View {
    var filter: ChatListFilter = .inbox

    var body: some View {
        switch filter {
        case .unread:
            // MATRIX-290.
            empty("No Unread Chats", description: "Chats with unread messages appear here.")
        case .lowPriority:
            empty("No Low Priority Chats", description: "Chats marked as low priority appear here.")
        case .archived:
            empty("No Archived Chats", description: "Chats you archive appear here.")
        case .snoozed:
            empty("No Snoozed Chats", description: "Chats you snooze appear here.")
        case .drafts:
            // MATRIX-253.
            empty("No Drafts", description: "Chats with a message you started appear here.")
        case .inbox, .unanswered, .people, .groups:
            ContentUnavailableView(
                "No Rooms",
                systemImage: "bubble.left.and.bubble.right",
                description: Text("Rooms and direct messages appear here.")
            )
            .accessibilityIdentifier("roomListEmpty")
        }
    }

    private func empty(_ title: LocalizedStringKey, description: LocalizedStringKey) -> some View {
        ContentUnavailableView(title, systemImage: filter.systemImage, description: Text(description))
            .accessibilityIdentifier("roomListEmpty")
    }
}
