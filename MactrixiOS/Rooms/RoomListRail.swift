import Models
import SwiftUI
import Tokens
import UI

/// The rail choices of the room list (MATRIX-277): what the Mac rail lists,
/// the Inbox, the spaces, and the labels, in the Mac rail's order and with
/// its badges. A choice narrows the room list through the Mac's rule
/// (`ChatListRailFilter`) and combines with the list filter menu as the
/// Mac rail combines with its list filters.
///
/// The iPhone shows the choices in a drawer (`RoomListDrawerOverlay`), the
/// iPad in a menu on the sidebar (`RoomListRailMenu`).
struct RoomListRail {
    /// The space items (`MatrixClient.railSpaces`), in rail order.
    var spaces: [ChatListRailSpace]
    /// The labels, in document order.
    var labels: [ChatLabel]
    /// The label badges by label ID.
    var labelBadges: [String: ChatLabelBadge]
    /// The selection, resolved: a label or a space that is not on the rail
    /// shows as the Inbox, as on the Mac.
    let selection: Binding<ChatListRailFilter>
    /// The selected space's or label's name, or nil for the Inbox.
    var name: String?
    /// Mark as Read for the chats of a choice (MATRIX-321). Nil: the drawer's
    /// rows have no menu.
    var marking: RoomListRailMarking?

    /// One choice: what it selects, its name, its menu symbol, and its badge.
    struct Choice: Identifiable {
        let filter: ChatListRailFilter
        let name: String
        let systemImage: String
        let badge: ChatLabelBadge

        var id: ChatListRailFilter {
            filter
        }
    }

    /// Every choice in the rail's order (`ChatListRailNavigation.items`):
    /// the Inbox, the spaces, then the labels.
    var choices: [Choice] {
        ChatListRailNavigation.items(spaces: spaces, labels: labels).map { item in
            switch item.filter {
            case .inbox:
                Choice(filter: .inbox, name: item.name, systemImage: "tray", badge: .none)
            case let .space(id):
                Choice(
                    filter: item.filter,
                    name: item.name,
                    systemImage: ChatListActiveFilter.spaceSymbol,
                    badge: spaces.first { $0.id == id }?.badge ?? .none
                )
            case let .label(id):
                Choice(
                    filter: item.filter,
                    name: item.name,
                    systemImage: labels.first { $0.id == id }?.icon ?? ChatListActiveFilter.labelSymbol,
                    badge: labelBadges[id] ?? .none
                )
            }
        }
    }
}

/// Mark as Read for the chats of a rail choice (MATRIX-321).
struct RoomListRailMarking {
    /// The unread chats that the list shows after a tap on the choice.
    let unread: @MainActor (ChatListRailFilter) -> ChatListUnreadGroup
    /// Returns the message of a failure.
    let markAsRead: @MainActor (ChatListUnreadGroup) async -> InboxNotice?
    /// Tells how it ended, as for the actions of one chat.
    let runner: RoomListActionRunner
}

/// The long-press menu of a drawer row, with the same action for VoiceOver.
/// With no unread chat the item is dimmed, as on the Mac: without a menu, the
/// end of the long press would choose the row.
private struct RoomListRailRowMenu: ViewModifier {
    let choice: ChatListRailFilter
    let marking: RoomListRailMarking?

    func body(content: Content) -> some View {
        content
            .contextMenu {
                if let marking {
                    RoomListRailMarkButton(choice: choice, marking: marking, hidesWhenEmpty: false)
                }
            }
            .accessibilityActions {
                if let marking {
                    RoomListRailMarkButton(choice: choice, marking: marking, hidesWhenEmpty: true)
                }
            }
    }
}

/// "Mark 12 Chats as Read" of a drawer row. A view of its own, so the
/// chats are counted only when the menu or VoiceOver asks for the item, and
/// not at each change of the unread chats.
private struct RoomListRailMarkButton: View {
    let choice: ChatListRailFilter
    let marking: RoomListRailMarking
    let hidesWhenEmpty: Bool

    var body: some View {
        let group = marking.unread(choice)
        if !hidesWhenEmpty || !group.isEmpty {
            Button(group.title, systemImage: RoomListAction.markAsRead.systemImage) {
                Task { await marking.runner.markAsRead(group, with: marking.markAsRead) }
            }
            .disabled(group.isEmpty)
        }
    }
}

/// The drawer's list (MATRIX-277): the Inbox, then a Spaces section and a
/// Labels section, as the Mac rail stacks them. Each row draws the rail
/// item's icon (the space's picture or initials, the label's icon), its
/// name, and its badge. A tap calls `choose`.
struct RoomListRailList: View {
    let rail: RoomListRail
    let imageLoader: (any UI.ImageLoader)?
    let choose: (ChatListRailFilter) -> Void

    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 28

    /// The space between the panel's edges and the rows and headers. The
    /// list's default is not the same on each iOS version (MATRIX-315): on
    /// 27.0 it is 16 pt, and on 27.3 it gets smaller with the list's
    /// distance from the screen's edge, to 0 at the panel's trailing edge.
    private static let rowInset: CGFloat = 16

    var body: some View {
        let selection = rail.selection.wrappedValue
        List {
            Section {
                RoomListRailRow(title: "Inbox", isSelected: selection == .inbox) {
                    choose(.inbox)
                } icon: {
                    RoundedRectangle(cornerRadius: LabelToken.railIconCornerRadius * iconSize / LabelToken.railIconSize, style: .continuous)
                        .fill(LabelToken.neutralFill)
                        .frame(width: iconSize, height: iconSize)
                        .overlay {
                            Image(systemName: "tray.fill")
                                .font(.system(size: LabelToken.railGlyphSize * iconSize / LabelToken.railIconSize, weight: .semibold))
                        }
                }
                .modifier(RoomListRailRowMenu(choice: .inbox, marking: rail.marking))
            } footer: {
                if rail.spaces.isEmpty, rail.labels.isEmpty {
                    Text("Your spaces, and the labels you make on your Mac, show here.")
                        .listRowSeparator(.hidden, edges: .bottom)
                        .listRowBackground(Color.clear)
                }
            }
            .listRowInsets(.horizontal, Self.rowInset)
            if !rail.spaces.isEmpty {
                Section("Spaces") {
                    ForEach(rail.spaces) { space in
                        RoomListRailRow(title: space.name, badge: space.badge, isSelected: selection == .space(space.id)) {
                            choose(.space(space.id))
                        } icon: {
                            SpaceRailIcon(space: space, imageLoader: imageLoader, size: iconSize)
                        }
                        .modifier(RoomListRailRowMenu(choice: .space(space.id), marking: rail.marking))
                    }
                }
                .listRowInsets(.horizontal, Self.rowInset)
            }
            if !rail.labels.isEmpty {
                Section("Labels") {
                    ForEach(rail.labels) { label in
                        RoomListRailRow(
                            title: label.name,
                            badge: rail.labelBadges[label.id] ?? .none,
                            isSelected: selection == .label(label.id),
                            isMuted: label.isMuted
                        ) {
                            choose(.label(label.id))
                        } icon: {
                            LabelIcon(label: label, size: iconSize)
                        }
                        .modifier(RoomListRailRowMenu(choice: .label(label.id), marking: rail.marking))
                    }
                }
                .listRowInsets(.horizontal, Self.rowInset)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .accessibilityIdentifier("railDrawerList")
        // The open drawer covers the message under the chat list.
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if let failure = rail.marking?.runner.failure {
                RoomListFailureLine(text: failure.notice.message)
            }
        }
    }
}

/// One row of the drawer: the item's icon, its name, the muted mark, and
/// the rail's badge. The selected row has the rail's selected background.
private struct RoomListRailRow<Icon: View>: View {
    let title: String
    var badge: ChatLabelBadge = .none
    let isSelected: Bool
    var isMuted = false
    let action: () -> Void
    @ViewBuilder let icon: Icon

    private var accessibilityText: String {
        var parts = [title]
        if isMuted {
            parts.append("muted")
        }
        if let badgeText = badge.accessibilityDescription {
            parts.append(badgeText)
        }
        return parts.joined(separator: ", ")
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                icon
                    .opacity(isMuted ? LabelToken.railMutedOpacity : 1)
                Text(title)
                    .fontWeight(isSelected ? .semibold : .regular)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if isMuted {
                    Image(systemName: "bell.slash.fill")
                        .imageScale(.small)
                        .foregroundStyle(.secondary)
                }
                LabelBadgeView(badge: badge)
                    .fixedSize()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // The separator does not follow the row insets.
        .alignmentGuide(.listRowSeparatorTrailing) { $0[.trailing] }
        .listRowBackground(
            RoundedRectangle(cornerRadius: LabelToken.railItemCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(isSelected ? LabelToken.railSelectedOpacity : 0))
                .padding(.horizontal, 8)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("railDrawerRow")
    }
}

/// The iPad's rail choices (MATRIX-277): a menu on the sidebar's toolbar
/// with the Inbox, the spaces, and the labels. The icon fills while the
/// list shows a space or a label.
struct RoomListRailMenu: View {
    let rail: RoomListRail

    var body: some View {
        Menu {
            Picker("Show", selection: rail.selection) {
                ForEach(rail.choices) { choice in
                    Label {
                        Text(choice.name)
                        if let note = choice.badge.accessibilityDescription {
                            Text(note)
                        }
                    } icon: {
                        Image(systemName: choice.systemImage)
                    }
                    .tag(choice.filter)
                }
            }
        } label: {
            Label(
                "Spaces and Labels",
                systemImage: rail.selection.wrappedValue == .inbox ? "square.stack" : "square.stack.fill"
            )
        }
        .accessibilityIdentifier("railMenu")
    }
}
