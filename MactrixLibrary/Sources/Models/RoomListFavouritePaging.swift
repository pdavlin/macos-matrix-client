/// Whether the pinned grid lacks a favourite, so the list loads its next page
/// (MATRIX-305). The iOS chat list and the Mac sidebar use it (MATRIX-310).
///
/// The SDK's list has the newest 100 rooms, and one page more each time. A
/// favourite that had no message for a long time is on a later page. The
/// unread tracker knows the tag of every room, so the list loads pages until
/// it holds each favourite, after the first rows show.
public struct RoomListFavouritePaging: Equatable, Sendable {
    /// The list must hold a favourite that it does not hold.
    public let isFavouriteMissing: Bool
    /// The tracker has the rooms, and the list holds each favourite.
    public let isComplete: Bool
    /// The rooms of the list. A page that adds no room leaves this value as
    /// it was, so the next page waits for the next change.
    public let roomCount: Int
    /// The SDK learns from sync how many rooms there are. Before that, it
    /// can ignore the request for a page.
    public let hasRun: Bool

    /// - Parameters:
    ///   - chats: every room's state (`UnreadChatsTracker.chats`).
    ///   - loadedRoomIDs: the rooms that the list holds.
    ///   - narrowing: the rooms of the space or the label, or nil.
    ///   - hidden: the rooms that the app leaves out of the list.
    public init(
        filter: ChatListFilter,
        chats: [String: UnreadChatState],
        loadedRoomIDs: [String],
        narrowing: [String]?,
        hidden: Set<String>,
        hasRun: Bool
    ) {
        let loaded = Set(loadedRoomIDs)
        let narrowing = narrowing.map(Set.init)
        // The Inbox's SDK filter leaves out the Low Priority rooms. The other
        // filters show few chats, and Unread has a rule of the SDK's own.
        isFavouriteMissing = filter == .inbox && !loaded.isEmpty && chats.values.contains { chat in
            chat.isFavourite && !chat.isLowPriority && !loaded.contains(chat.roomId)
                && !hidden.contains(chat.roomId) && narrowing?.contains(chat.roomId) != false
        }
        isComplete = !chats.isEmpty && !isFavouriteMissing
        roomCount = loaded.count
        self.hasRun = hasRun
    }

    /// Loads the next page when a favourite is missing. Run it in a task with
    /// this value as its ID.
    ///
    /// When the filter changes, the list holds the rooms of the old filter
    /// for a short time. The wait lets the new rooms come and cancel the
    /// task: the SDK never takes a page back.
    public func loadPage(after wait: Duration = .milliseconds(300), _ load: @MainActor () -> Void) async {
        guard isFavouriteMissing, await (try? Task.sleep(for: wait)) != nil else { return }
        await load()
    }
}
