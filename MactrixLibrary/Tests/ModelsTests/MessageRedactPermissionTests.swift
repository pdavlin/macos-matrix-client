import Models
import Testing

/// MATRIX-252: the iOS menu gives the action model the own part of the
/// room's redact permission, because the iOS fence deletes own messages only.
struct MessageRedactPermissionTests {
    private static let member = MessageRedactPermission(canRedactOwn: true, canRedactOther: false)
    private static let moderator = MessageRedactPermission(canRedactOwn: true, canRedactOther: true)

    private func menu(isOwn: Bool, _ permission: MessageRedactPermission) -> [MessageAction] {
        let subject = MessageActionSubject(
            content: .text,
            isOwn: isOwn,
            eventId: "$event",
            canBeRepliedTo: true,
            isPinned: false,
            copyableText: "hello",
            redactPermission: permission
        )
        return MessageActionModel.items(for: subject, on: .contextMenu).map(\.action)
    }

    @Test func ownMessagesOnlyDropsTheModeratorPart() {
        #expect(Self.moderator.ownMessagesOnly == Self.member)
        #expect(Self.member.ownMessagesOnly == Self.member)
    }

    @Test func ownMessagesOnlyKeepsAForbiddenOwnDeleteForbidden() {
        #expect(MessageRedactPermission(canRedactOwn: false, canRedactOther: true).ownMessagesOnly == .none)
        #expect(MessageRedactPermission.none.ownMessagesOnly == .none)
    }

    @Test func aModeratorGetsDeleteOnOwnMessagesOnly() {
        let ownOnly = Self.moderator.ownMessagesOnly
        #expect(menu(isOwn: true, ownOnly).last == .redact)
        #expect(!menu(isOwn: false, ownOnly).contains(.redact))
    }
}
