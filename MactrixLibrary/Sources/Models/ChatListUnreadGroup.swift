import Foundation

/// The unread chats of one rail entry (the Inbox, a space, or a label), for
/// "Mark 12 Chats as Read" in the entry's menu (MATRIX-321).
///
/// A value from the time when the menu was made, so the action marks the
/// chats that its number counted, also one with a message from the last
/// second.
public struct ChatListUnreadGroup: Equatable, Sendable {
    /// The rooms of each unread chat: one room, or every member of a merged
    /// chat, as for Mark as Read of one chat.
    public let chats: [[String]]
    /// The list filter whose list cannot have the item, for its title.
    private var unavailableIn: ChatListFilter?

    /// The unread chats of `items`.
    public init(items: [ChatListItem] = []) {
        chats = items.filter(\.row.unread.isUnread).map { $0.mergedChat?.merge.rooms ?? [$0.id] }
    }

    /// No chats, because the list of `filter` cannot have the item.
    public static func unavailable(in filter: ChatListFilter) -> ChatListUnreadGroup {
        var group = ChatListUnreadGroup()
        group.unavailableIn = filter
        return group
    }

    public var isEmpty: Bool {
        chats.isEmpty
    }

    public var roomIds: [String] {
        chats.flatMap(\.self)
    }

    /// The menu item's title. With no unread chat the item is dimmed.
    public var title: String {
        if let unavailableIn {
            return "Not Available in \(unavailableIn.title)"
        }
        return switch chats.count {
        case 0: "Mark Chats as Read"
        case 1: "Mark 1 Chat as Read"
        default: "Mark \(chats.count) Chats as Read"
        }
    }

    /// The note that tells how many chats did not change, or nil when each
    /// one did. A merged chat with one failed member did not.
    public func failure(ofRooms failed: Set<String>) -> InboxNotice? {
        let count = chats.count { !failed.isDisjoint(with: $0) }
        return count == 0 ? nil : .failed("mark \(count == 1 ? "1 chat" : "\(count) chats") as read")
    }
}

public extension ChatListMerging {
    /// The unread chats that the chat list shows after a click or a tap on a
    /// rail entry (MATRIX-321): the rail filter with the list filter, which
    /// the click keeps.
    ///
    /// The chat list holds only the first pages of the selected entry, so
    /// this reads the state of every room of the account. The rail filter,
    /// the inbox states, and the merged chats are the list's own rule
    /// (`visible(entries:filter:labels:spaces:document:inbox:placement:)`).
    ///
    /// People and Groups give no chat: see the code.
    ///
    /// - Parameters:
    ///   - rail: the rail entry.
    ///   - filter: the list filter.
    ///   - states: the unread state of every room by room ID.
    ///   - loadedEntries: the entries that the chat list holds. Read only
    ///     for Unanswered, which needs the last message. The list holds the
    ///     chats of the selected entry, so for another entry the number can
    ///     be too low, and the action never marks a chat it cannot decide.
    static func unreadGroup(
        rail: ChatListRailFilter,
        filter: ChatListFilter,
        states: [String: UnreadChatState],
        labels: ChatLabelDocument,
        spaces: RoomSpaceMap,
        merges: MergedChatDocument = MergedChatDocument(),
        inbox: InboxStateDocument = InboxStateDocument(),
        drafts: ChatListDrafts = ChatListDrafts(),
        loadedEntries: () -> [ChatListEntry] = { [] }
    ) -> ChatListUnreadGroup {
        // The list shows the Inbox for a label that is gone, but the item of
        // that label has no chats.
        if case let .label(id) = rail, labels.label(id: id) == nil {
            return ChatListUnreadGroup()
        }
        let entries: [ChatListEntry]
        switch filter {
        case .people, .groups:
            // The SDK's rule (`is_dm()`) reads the number of direct targets,
            // which the bindings do not give: a chat with two can be in the
            // other list. So these two lists mark nothing.
            return .unavailable(in: filter)
        case .unanswered:
            entries = loadedEntries()
        case .inbox, .unread, .drafts, .lowPriority, .archived, .snoozed:
            let mutedByLabel = labels.labelMutedRoomIds
            let mergedRooms = Set(merges.merges.flatMap(\.rooms))
            // Most rooms are read, and a read room is in no group. A merged
            // chat needs its read members too, for its mute.
            entries = states.values
                .filter { filter.holds($0) && ($0.isUnread || mergedRooms.contains($0.roomId)) }
                .map { ChatListEntry(state: $0, isMutedByLabel: mutedByLabel.contains($0.roomId)) }
        }
        let visible = visible(
            entries: entries,
            filter: rail,
            labels: labels,
            spaces: spaces,
            document: merges,
            inbox: inbox,
            placement: filter.inboxPlacement
        )
        return ChatListUnreadGroup(items: visible.withDrafts(drafts).filtered(for: filter).ordered)
    }
}

private extension UnreadChatState {
    var isUnread: Bool {
        numUnreadMessages > 0 || numUnreadNotifications > 0 || isMarkedUnread
    }
}

private extension ChatListEntry {
    /// An entry with the unread state only, for `unreadGroup`.
    init(state: UnreadChatState, isMutedByLabel: Bool) {
        self.init(
            row: ChatListRowModel(
                id: state.roomId,
                title: "",
                unread: ChatListUnread(
                    numUnreadMessages: state.numUnreadMessages,
                    numUnreadNotifications: state.numUnreadNotifications,
                    numUnreadMentions: 0,
                    isMarkedUnread: state.isMarkedUnread,
                    isMuted: state.isMuted,
                    isMutedByLabel: isMutedByLabel
                )
            ),
            isMarkedUnread: state.isMarkedUnread
        )
    }
}

private extension ChatListFilter {
    /// The SDK's part of the list filter (`roomListFilter` in Core) for a
    /// room's state. The inbox states, the drafts, and Unanswered are the
    /// app's part.
    func holds(_ state: UnreadChatState) -> Bool {
        switch self {
        case .inbox, .unanswered, .drafts: !state.isLowPriority
        case .unread: !state.isLowPriority && (state.numUnreadNotifications > 0 || state.isMarkedUnread)
        case .people, .groups: false
        case .lowPriority: state.isLowPriority
        case .archived, .snoozed: true
        }
    }
}
