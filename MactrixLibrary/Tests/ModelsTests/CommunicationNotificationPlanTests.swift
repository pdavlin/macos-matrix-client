import Foundation
import Models
import Testing

/// MATRIX-146: what a Mac message notification tells macOS about its
/// conversation.
struct CommunicationNotificationPlanTests {
    private let seth = MergedChat(id: "m-seth", name: "Seth", rooms: ["!slack1", "!signal1"], avatarRoom: "!signal1")

    private func remap(roomId: String, roomName: String, document: MergedChatDocument = MergedChatDocument()) -> MergedNotificationRemap {
        MergedNotificationRemap.remap(roomId: roomId, roomDisplayName: roomName, senderDisplayName: "Seth Smith", document: document)
    }

    // MARK: DMs

    /// The sender is the conversation: no group name, no group image.
    @Test func directMessageHasNoGroup() {
        let plan = CommunicationNotificationPlan.plan(
            room: .init(id: "!dm", avatarUrl: "mxc://x/room", isDirect: true),
            sender: .init(id: "@seth:x", displayName: "Seth Smith", avatarUrl: "mxc://x/seth"),
            remap: remap(roomId: "!dm", roomName: "Seth Smith"),
            avatarUrl: { _ in Issue.record("no other room is read for a DM"); return nil }
        )
        #expect(plan == CommunicationNotificationPlan(
            conversationIdentifier: "!dm",
            senderId: "@seth:x",
            senderDisplayName: "Seth Smith",
            senderAvatarUrl: "mxc://x/seth",
            groupName: nil,
            groupAvatarUrl: nil
        ))
        #expect(!plan.isGroup)
    }

    /// A bridged DM often has a room avatar and no member avatar.
    @Test func directMessageFallsBackToRoomAvatar() {
        let plan = CommunicationNotificationPlan.plan(
            room: .init(id: "!dm", avatarUrl: "mxc://x/room", isDirect: true),
            sender: .init(id: "@seth:x", displayName: nil, avatarUrl: nil),
            remap: remap(roomId: "!dm", roomName: "Seth Smith"),
            avatarUrl: { _ in nil }
        )
        #expect(plan.senderAvatarUrl == "mxc://x/room")
        #expect(plan.senderDisplayName == "@seth:x")
    }

    /// No avatar anywhere: the notification still has its intent.
    @Test func directMessageWithoutAnyAvatar() {
        let plan = CommunicationNotificationPlan.plan(
            room: .init(id: "!dm", avatarUrl: "", isDirect: true),
            sender: .init(id: "@seth:x", displayName: "  ", avatarUrl: nil),
            remap: remap(roomId: "!dm", roomName: "Seth Smith"),
            avatarUrl: { _ in nil }
        )
        #expect(plan.senderAvatarUrl == nil)
        #expect(plan.senderDisplayName == "@seth:x")
        #expect(plan.groupAvatarUrl == nil)
    }

    // MARK: Group chats

    @Test func groupHasRoomNameAndImage() {
        let plan = CommunicationNotificationPlan.plan(
            room: .init(id: "!group", avatarUrl: "mxc://x/group", isDirect: false),
            sender: .init(id: "@seth:x", displayName: "Seth Smith", avatarUrl: nil),
            remap: remap(roomId: "!group", roomName: "Pizza Box Audit Committee"),
            avatarUrl: { _ in nil }
        )
        #expect(plan == CommunicationNotificationPlan(
            conversationIdentifier: "!group",
            senderId: "@seth:x",
            senderDisplayName: "Seth Smith",
            senderAvatarUrl: nil,
            groupName: "Pizza Box Audit Committee",
            groupAvatarUrl: "mxc://x/group"
        ))
        #expect(plan.isGroup)
    }

    // MARK: Merged chats

    /// A merged chat of DMs is a group with the merged chat's name, and
    /// the image of its avatar room.
    @Test func mergedChatUsesMergedNameAndAvatarRoom() {
        let plan = CommunicationNotificationPlan.plan(
            room: .init(id: "!slack1", avatarUrl: "mxc://x/slack", isDirect: true),
            sender: .init(id: "@slack_seth:x", displayName: "Seth Smith", avatarUrl: "mxc://x/seth"),
            remap: remap(roomId: "!slack1", roomName: "Seth Smith (DevObsessed)", document: MergedChatDocument(merges: [seth])),
            avatarUrl: { $0 == "!signal1" ? "mxc://x/signal" : nil }
        )
        #expect(plan.conversationIdentifier == "m-seth")
        #expect(plan.groupName == "Seth")
        #expect(plan.groupAvatarUrl == "mxc://x/signal")
        #expect(plan.senderAvatarUrl == "mxc://x/seth")
    }

    /// The avatar room has no avatar: the next member that has one.
    @Test func mergedChatFallsBackToNextMemberAvatar() {
        let plan = CommunicationNotificationPlan.plan(
            room: .init(id: "!slack1", avatarUrl: "mxc://x/slack", isDirect: true),
            sender: .init(id: "@slack_seth:x", displayName: "Seth Smith", avatarUrl: nil),
            remap: remap(roomId: "!slack1", roomName: "Seth Smith (DevObsessed)", document: MergedChatDocument(merges: [seth])),
            avatarUrl: { _ in nil }
        )
        #expect(plan.groupAvatarUrl == "mxc://x/slack")
        #expect(plan.senderAvatarUrl == nil)
    }

    /// No member has an avatar: a group with no image.
    @Test func mergedChatWithoutAvatars() {
        let plan = CommunicationNotificationPlan.plan(
            room: .init(id: "!slack1", avatarUrl: nil, isDirect: false),
            sender: .init(id: "@slack_seth:x", displayName: "Seth Smith", avatarUrl: nil),
            remap: remap(roomId: "!slack1", roomName: "Seth Smith", document: MergedChatDocument(merges: [seth])),
            avatarUrl: { _ in nil }
        )
        #expect(plan.groupName == "Seth")
        #expect(plan.groupAvatarUrl == nil)
    }

    // MARK: MATRIX-284: the iOS push (no merged chats)

    /// A DM push: the sender's picture, no group.
    @Test func pushDirectMessageHasSenderImageAndNoGroup() {
        let plan = CommunicationNotificationPlan.plan(
            room: .init(id: "!dm", avatarUrl: nil, isDirect: true),
            sender: .init(id: "@carter:x", displayName: "carter", avatarUrl: "mxc://x/carter"),
            remap: MergedNotificationRemap.remap(
                roomId: "!dm",
                roomDisplayName: "carter",
                senderDisplayName: "carter",
                document: MergedChatDocument()
            ),
            avatarUrl: { _ in nil }
        )
        #expect(plan.senderAvatarUrl == "mxc://x/carter")
        #expect(plan.senderDisplayName == "carter")
        #expect(plan.groupName == nil)
        #expect(plan.groupAvatarUrl == nil)
        #expect(plan.conversationIdentifier == "!dm")
    }

    /// A group push: the group's name and picture, and the sender with
    /// the sender's picture.
    @Test func pushGroupHasGroupNameImageAndSender() {
        let plan = CommunicationNotificationPlan.plan(
            room: .init(id: "!group", avatarUrl: "mxc://x/group", isDirect: false),
            sender: .init(id: "@carter:x", displayName: "carter", avatarUrl: "mxc://x/carter"),
            remap: MergedNotificationRemap.remap(
                roomId: "!group",
                roomDisplayName: "Pizza Box Audit Committee",
                senderDisplayName: "carter",
                document: MergedChatDocument()
            ),
            avatarUrl: { _ in nil }
        )
        #expect(plan.groupName == "Pizza Box Audit Committee")
        #expect(plan.groupAvatarUrl == "mxc://x/group")
        #expect(plan.senderDisplayName == "carter")
        #expect(plan.senderAvatarUrl == "mxc://x/carter")
        #expect(plan.isGroup)
    }

    /// A bridged DM that the account data does not mark as direct: the room
    /// has the sender's name (case ignored), so it is a DM, as the
    /// MATRIX-283 title reads it. The room's picture is the sender's.
    @Test func roomNamedAfterTheSenderIsADirectMessage() {
        let plan = CommunicationNotificationPlan.plan(
            room: .init(id: "!bridged", avatarUrl: "mxc://x/room", isDirect: false),
            sender: .init(id: "@carter:x", displayName: "carter", avatarUrl: nil),
            remap: MergedNotificationRemap.remap(
                roomId: "!bridged",
                roomDisplayName: " Carter ",
                senderDisplayName: "carter",
                document: MergedChatDocument()
            ),
            avatarUrl: { _ in nil }
        )
        #expect(!plan.isGroup)
        #expect(plan.groupAvatarUrl == nil)
        #expect(plan.senderAvatarUrl == "mxc://x/room")
    }
}
