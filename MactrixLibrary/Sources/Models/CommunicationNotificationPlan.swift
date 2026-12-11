import Foundation

/// What a message notification tells the system about its conversation, so
/// that it shows as a communication notification (MATRIX-146): the sender's
/// avatar, and for a group chat or a merged chat the chat's name and image.
///
/// Pure logic, kept out of `MatrixNotifications` so the rule is unit tested
/// without the Intents framework or an SDK notification. Core turns a plan
/// into an `INSendMessageIntent`.
///
/// Rules.
/// - A DM that is not merged has no group: the sender is the conversation.
///   A sender with no avatar then uses the room's avatar, which for a
///   bridged DM is often the only picture of the person. MATRIX-284: a room
///   that is not marked as direct but whose name is blank or is the sender's
///   name is a DM too (the MATRIX-283 title rule).
/// - The iOS Notification Service Extension (MATRIX-284) uses the same
///   plan, with no merged chats.
/// - A group chat has the room's name and avatar.
/// - A merged chat (MATRIX-144) is a group, also when its members are DMs:
///   it has the merged chat's name and the avatar of the first room in
///   `MergedNotificationRemap.avatarRoomCandidates` that has one.
/// - The conversation identifier is the merged chat's ID, or the room ID.
///   It is the same value as the notification's thread identifier.
public struct CommunicationNotificationPlan: Equatable, Sendable {
    /// `INSendMessageIntent.conversationIdentifier`.
    public var conversationIdentifier: String
    /// The sender's Matrix user ID.
    public var senderId: String
    /// The sender's display name, or the user ID when it has none.
    public var senderDisplayName: String
    /// The mxc URL of the sender's picture, or nil.
    public var senderAvatarUrl: String?
    /// `INSendMessageIntent.speakableGroupName`, or nil for a DM.
    public var groupName: String?
    /// The mxc URL of the group's picture, or nil. Always nil for a DM.
    public var groupAvatarUrl: String?

    public init(
        conversationIdentifier: String,
        senderId: String,
        senderDisplayName: String,
        senderAvatarUrl: String?,
        groupName: String?,
        groupAvatarUrl: String?
    ) {
        self.conversationIdentifier = conversationIdentifier
        self.senderId = senderId
        self.senderDisplayName = senderDisplayName
        self.senderAvatarUrl = senderAvatarUrl
        self.groupName = groupName
        self.groupAvatarUrl = groupAvatarUrl
    }

    /// Whether macOS shows the notification as a group conversation.
    public var isGroup: Bool {
        groupName != nil
    }

    /// The room a message notification comes from.
    public struct Room: Equatable, Sendable {
        /// The room ID.
        public var id: String
        /// The room's avatar, from the notification.
        public var avatarUrl: String?
        /// Whether the room is a DM.
        public var isDirect: Bool

        public init(id: String, avatarUrl: String?, isDirect: Bool) {
            self.id = id
            self.avatarUrl = avatarUrl
            self.isDirect = isDirect
        }
    }

    /// The sender of a message notification.
    public struct Sender: Equatable, Sendable {
        /// The sender's user ID.
        public var id: String
        /// The sender's display name, or nil.
        public var displayName: String?
        /// The sender's avatar, or nil.
        public var avatarUrl: String?

        public init(id: String, displayName: String?, avatarUrl: String?) {
            self.id = id
            self.displayName = displayName
            self.avatarUrl = avatarUrl
        }
    }

    /// Makes the plan of a message notification.
    ///
    /// - Parameters:
    ///   - room: the room the message comes from.
    ///   - sender: the sender.
    ///   - remap: the merged-chat presentation of the notification.
    ///   - avatarUrl: the avatar of another room of the merged chat, or nil.
    ///     Not called for `room`, whose avatar is `room.avatarUrl`.
    /// - Returns: the plan.
    public static func plan(
        room: Room,
        sender: Sender,
        remap: MergedNotificationRemap,
        avatarUrl: (String) -> String?
    ) -> CommunicationNotificationPlan {
        let senderName = nonEmpty(sender.displayName) ?? sender.id
        let senderAvatar = nonEmpty(sender.avatarUrl)
        guard remap.mergedChatId != nil || !(room.isDirect || chatIsSender(remap.chatName, senderName: senderName)) else {
            return CommunicationNotificationPlan(
                conversationIdentifier: room.id,
                senderId: sender.id,
                senderDisplayName: senderName,
                senderAvatarUrl: senderAvatar ?? nonEmpty(room.avatarUrl),
                groupName: nil,
                groupAvatarUrl: nil
            )
        }
        var groupAvatar: String?
        for candidate in remap.avatarRoomCandidates {
            groupAvatar = nonEmpty(candidate == room.id ? room.avatarUrl : avatarUrl(candidate))
            if groupAvatar != nil { break }
        }
        return CommunicationNotificationPlan(
            conversationIdentifier: remap.mergedChatId ?? room.id,
            senderId: sender.id,
            senderDisplayName: senderName,
            senderAvatarUrl: senderAvatar,
            groupName: remap.chatName,
            groupAvatarUrl: groupAvatar
        )
    }

    /// MATRIX-284: a chat whose name is blank or is the sender's name (case
    /// and outer white space ignored) is a DM, as the MATRIX-283 title rule
    /// reads it: a bridged DM that the account data does not mark as direct.
    private static func chatIsSender(_ chatName: String, senderName: String) -> Bool {
        let chat = chatName.trimmingCharacters(in: .whitespacesAndNewlines)
        let sender = senderName.trimmingCharacters(in: .whitespacesAndNewlines)
        return chat.isEmpty || chat.compare(sender, options: .caseInsensitive) == .orderedSame
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }
}
