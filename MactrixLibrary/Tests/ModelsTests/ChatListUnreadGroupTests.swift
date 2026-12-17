import Foundation
import Models
import Testing

/// MATRIX-321: the chats that "Mark 12 Chats as Read" of a rail entry marks.
struct ChatListUnreadGroupTests {
    private var labels = ChatLabelDocument(labels: [
        ChatLabel(id: "work", name: "Work", rooms: ["!work", "!read", "!seth1"]),
        ChatLabel(id: "quiet", name: "Quiet", isMuted: true, inboxVisibility: .hidden, rooms: ["!quiet"]),
    ])
    private let spaces = RoomSpaceMap(parents: ["!slack": ["!sub"], "!sub": ["!acme"], "!work": ["!acme"]])
    private let seth = MergedChatDocument(merges: [MergedChat(id: "seth", name: "Seth", rooms: ["!seth1", "!seth2"])])
    private var inbox = InboxStateDocument()

    private func unread(_ roomId: String, _ change: (inout UnreadChatState) -> Void = { _ in }) -> UnreadChatState {
        var state = UnreadChatState(roomId: roomId, numUnreadNotifications: 1, numUnreadMessages: 1)
        change(&state)
        return state
    }

    private func read(_ roomId: String) -> UnreadChatState {
        UnreadChatState(roomId: roomId)
    }

    private func makeGroup(
        _ rail: ChatListRailFilter,
        _ states: [UnreadChatState],
        _ filter: ChatListFilter = .inbox,
        drafts: ChatListDrafts = ChatListDrafts(),
        loaded: [ChatListEntry] = []
    ) -> ChatListUnreadGroup {
        ChatListMerging.unreadGroup(
            rail: rail,
            filter: filter,
            states: Dictionary(uniqueKeysWithValues: states.map { ($0.roomId, $0) }),
            labels: labels,
            spaces: spaces,
            merges: seth,
            inbox: inbox,
            drafts: drafts,
            loadedEntries: { loaded }
        )
    }

    private func chats(_ group: ChatListUnreadGroup) -> Set<[String]> {
        Set(group.chats)
    }

    // MARK: The rail entry

    @Test
    func aLabelGivesItsUnreadChats() {
        let group = makeGroup(.label("work"), [unread("!work"), read("!read"), unread("!other")])
        #expect(chats(group) == [["!work"]])
        #expect(group.title == "Mark 1 Chat as Read")
    }

    /// A network is a space of its bridge. A chat in a sub-space counts too.
    @Test
    func aNetworkGivesTheUnreadChatsOfItsSpace() {
        let group = makeGroup(.space("!acme"), [unread("!work"), unread("!slack"), unread("!other")])
        #expect(chats(group) == [["!work"], ["!slack"]])
        #expect(group.title == "Mark 2 Chats as Read")
    }

    /// The Inbox does not show the chats of a label that is hidden from it.
    /// The label does.
    @Test
    func theInboxLeavesOutTheChatsOfAHiddenLabel() {
        let states = [unread("!other"), unread("!quiet")]
        #expect(chats(makeGroup(.inbox, states)) == [["!other"]])
        #expect(chats(makeGroup(.label("quiet"), states)) == [["!quiet"]])
    }

    @Test
    func anEntryWithNoUnreadChatIsEmpty() {
        let group = makeGroup(.label("work"), [read("!work"), unread("!other")])
        #expect(group.isEmpty)
        #expect(group.roomIds.isEmpty)
    }

    // MARK: The chats

    @Test
    func aMutedChatAndAMarkedChatCount() {
        let muted = unread("!muted") {
            $0.numUnreadNotifications = 0
            $0.isMuted = true
        }
        let marked = UnreadChatState(roomId: "!marked", isMarkedUnread: true)
        #expect(chats(makeGroup(.inbox, [muted, marked])) == [["!muted"], ["!marked"]])
    }

    /// One chat, and all its rooms, also a read one and one outside the label.
    @Test
    func aMergedChatIsOneChatWithAllItsRooms() {
        let group = makeGroup(.label("work"), [unread("!seth1"), read("!seth2")])
        #expect(group.chats == [["!seth1", "!seth2"]])
    }

    /// The label shows the merged chat for its one member, which is read.
    @Test
    func anUnreadMemberOutsideTheLabelDoesNotCount() {
        #expect(makeGroup(.label("work"), [read("!seth1"), unread("!seth2")]).isEmpty)
    }

    /// The row of the merged chat takes the mute of a member only when every
    /// member is muted, so this row is read (`ChatListMerging`).
    @Test
    func aMutedMemberBesideAReadOneDoesNotCount() {
        let muted = unread("!seth1") { $0.isMuted = true }
        #expect(makeGroup(.inbox, [muted, read("!seth2")]).isEmpty)
        #expect(makeGroup(.inbox, [muted]).chats == [["!seth1", "!seth2"]])
    }

    @Test
    mutating func anArchivedOrSnoozedChatCountsOnlyInItsList() {
        inbox.archive(["!archived"], at: .now)
        inbox.snooze(["!snoozed"], until: .now.addingTimeInterval(3600), at: .now)
        let states = [unread("!archived"), unread("!snoozed"), unread("!other")]
        #expect(chats(makeGroup(.inbox, states)) == [["!other"]])
        #expect(chats(makeGroup(.inbox, states, .archived)) == [["!archived"]])
        #expect(chats(makeGroup(.inbox, states, .snoozed)) == [["!snoozed"]])
    }

    // MARK: The list filter

    @Test
    func aLowPriorityChatCountsOnlyInItsList() {
        let states = [unread("!other"), unread("!low") { $0.isLowPriority = true }]
        #expect(chats(makeGroup(.inbox, states)) == [["!other"]])
        #expect(chats(makeGroup(.inbox, states, .lowPriority)) == [["!low"]])
    }

    /// The SDK's Unread filter shows no muted chat.
    @Test
    func theUnreadListHasNoChatWithoutNotifications() {
        let silent = unread("!silent") { $0.numUnreadNotifications = 0 }
        let marked = UnreadChatState(roomId: "!marked", isMarkedUnread: true)
        #expect(chats(makeGroup(.inbox, [silent, marked, unread("!other")], .unread)) == [["!marked"], ["!other"]])
    }

    @Test
    func draftsNarrowTheGroup() {
        let states = [unread("!dm"), unread("!group")]
        #expect(chats(makeGroup(.inbox, states, .drafts, drafts: ChatListDrafts(rooms: ["!dm": "Hi"]))) == [["!dm"]])
    }

    /// The SDK puts a chat with one direct target in People, and one with two
    /// in Groups (`is_dm()`). The app knows only if a chat has targets, so
    /// these lists mark nothing, and no chat that they do not show.
    @Test
    func peopleAndGroupsMarkNothing() {
        let states = [
            unread("!dm") { $0.isDirect = true },
            unread("!twoTargets") { $0.isDirect = true },
            unread("!group"),
        ]
        let people = makeGroup(.inbox, states, .people)
        let groups = makeGroup(.label("work"), states, .groups)
        #expect(people.isEmpty)
        #expect(groups.isEmpty)
        // The dimmed item tells why.
        #expect(people.title == "Not Available in People")
        #expect(groups.title == "Not Available in Groups")
        #expect(makeGroup(.inbox, [], .inbox).title == "Mark Chats as Read")
    }

    /// The list shows the Inbox for a label that is gone.
    @Test
    func aLabelThatIsGoneHasNoChats() {
        #expect(makeGroup(.label("gone"), [unread("!other")]).isEmpty)
        #expect(!makeGroup(.inbox, [unread("!other")]).isEmpty)
    }

    /// The last message decides it, and only the loaded rows have that.
    @Test
    func unansweredCountsTheLoadedChatsOnly() {
        func entry(_ id: String, isUnanswered: Bool) -> ChatListEntry {
            ChatListEntry(
                row: ChatListRowModel(id: id, title: id, unread: ChatListUnread(count: 1, isUnread: true)),
                isUnanswered: isUnanswered
            )
        }
        let loaded = [entry("!waits", isUnanswered: true), entry("!answered", isUnanswered: false)]
        let states = ["!waits", "!answered", "!notLoaded"].map { unread($0) }
        #expect(chats(makeGroup(.inbox, states, .unanswered, loaded: loaded)) == [["!waits"]])
    }

    // MARK: The note

    @Test
    func theNoteTellsHowManyChatsFailed() {
        let group = makeGroup(.inbox, [unread("!a"), unread("!b"), unread("!seth1"), unread("!seth2")])
        #expect(group.failure(ofRooms: []) == nil)
        #expect(group.failure(ofRooms: ["!seth1", "!seth2"])?.message == "Could not mark 1 chat as read")
        #expect(group.failure(ofRooms: ["!a", "!seth2"])?.message == "Could not mark 2 chats as read")
        #expect(group.failure(ofRooms: ["!a"])?.isFailure == true)
    }
}
