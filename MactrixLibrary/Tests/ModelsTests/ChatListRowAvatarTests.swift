import Foundation
@testable import Models
import Testing

/// MATRIX-278: the avatar cases the iOS chat list draws with the Mac's rule
/// (`ChatListRowModel.avatarChoice`): a DM with only a hero avatar, a group
/// with a room avatar, and a merged chat whose members are DMs.
struct ChatListRowAvatarTests {
    private static let base = Date(timeIntervalSince1970: 1_800_000_000)

    private let justin = ChatListHero(
        userId: "@signal_justin:example.org",
        displayName: "Justin",
        avatarUrl: "mxc://example.org/justin"
    )
    private let justinNoImage = ChatListHero(userId: "@whatsapp_justin:example.org", displayName: "Justin")

    private func dm(_ id: String, hero: ChatListHero, minutesAgo: Double) -> ChatListEntry {
        ChatListEntry(
            row: ChatListRowModel(id: id, title: "Justin", isDirect: true, heroes: [hero], otherMemberCount: 1),
            lastActivity: Self.base.addingTimeInterval(-minutesAgo * 60)
        )
    }

    private func mergedRow(_ entries: [ChatListEntry], merge: MergedChat) -> ChatListRowModel? {
        ChatListMerging.items(entries: entries, document: MergedChatDocument(merges: [merge]))
            .first { $0.id == merge.id }?
            .mergedChat?
            .row
    }

    @Test
    func directChatWithOnlyAHeroAvatarDrawsTheHeroImage() {
        let row = ChatListRowModel(id: "!dm", title: "Justin", isDirect: true, heroes: [justin], otherMemberCount: 1)
        #expect(row.avatarChoice == .image(
            url: "mxc://example.org/justin",
            placeholder: .person(displayName: "Justin", userId: justin.userId)
        ))
        #expect(row.hasAvatarImage)
    }

    @Test
    func groupWithARoomAvatarDrawsTheRoomImageAndNoCluster() {
        let heroes = [
            justin,
            ChatListHero(userId: "@ana:example.org", displayName: "Ana"),
            ChatListHero(userId: "@cy:example.org", displayName: "Cy"),
        ]
        let row = ChatListRowModel(
            id: "!group",
            title: "Book club",
            avatarUrl: "mxc://example.org/book-club",
            isDirect: false,
            heroes: heroes,
            otherMemberCount: 3
        )
        #expect(row.avatarChoice == .image(
            url: "mxc://example.org/book-club",
            placeholder: .room(title: "Book club", roomId: "!group")
        ))
    }

    @Test
    func groupWithoutARoomAvatarDrawsTheCluster() {
        let heroes = [justin, ChatListHero(userId: "@ana:example.org", displayName: "Ana")]
        let row = ChatListRowModel(id: "!group", title: "Book club", heroes: heroes, otherMemberCount: 2)
        #expect(row.avatarChoice == .cluster(heroes: heroes))
    }

    /// The merged chat with Justin: no member has a room avatar. The first
    /// member whose hero has an image gives the merged row its avatar.
    @Test
    func mergedDirectChatsTakeTheFirstMemberWithAHeroImage() throws {
        let merge = MergedChat(id: "m-justin", name: "Justin", rooms: ["!wa", "!signal"])
        let entries = [
            dm("!wa", hero: justinNoImage, minutesAgo: 1),
            dm("!signal", hero: justin, minutesAgo: 2),
        ]
        let row = try #require(mergedRow(entries, merge: merge))
        #expect(row.isDirect)
        #expect(row.heroes == [justin])
        #expect(row.avatarChoice == .image(
            url: "mxc://example.org/justin",
            placeholder: .person(displayName: "Justin", userId: justin.userId)
        ))
    }

    /// The merged chat's chosen avatar room wins, also over a member with
    /// an image; with no image anywhere the row draws the person's initials.
    @Test
    func mergedDirectChatsWithoutImagesDrawTheChosenMembersInitials() throws {
        let merge = MergedChat(id: "m-justin", name: "Justin", rooms: ["!signal", "!wa"], avatarRoom: "!wa")
        let entries = [
            dm("!signal", hero: justin, minutesAgo: 1),
            dm("!wa", hero: justinNoImage, minutesAgo: 2),
        ]
        let row = try #require(mergedRow(entries, merge: merge))
        #expect(row.avatarChoice == .initials(.person(displayName: "Justin", userId: justinNoImage.userId)))
    }
}
