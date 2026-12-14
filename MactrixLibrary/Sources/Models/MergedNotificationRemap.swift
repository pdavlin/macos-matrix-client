import Foundation

/// How a local notification for a new message shows when its room may belong
/// to a merged chat (MATRIX-144, contract §4 M2.5: "member messages notify
/// with the merged chat's name and avatar and respect its mute").
///
/// Pure presentation logic, kept out of `MatrixNotifications` so the rule is
/// unit tested without `UNUserNotificationCenter` or an SDK notification.
///
/// Format. The notification today has a title `"<sender> (<room name>)"` and
/// the message text in the body (MATRIX-294); DMs use the same format, with
/// the other person's name as the room name. When the chat name is the
/// sender's name, the title is the sender alone (MATRIX-283). A member of a
/// merged chat keeps that format and puts the merged chat's name in place of
/// the room name. The body does not change. The source room's network or
/// account is not shown: the format has no field for it, and the parentheses
/// already hold the chat name.
///
/// Grouping. A member notification carries the merged chat's ID as its thread
/// identifier, so macOS stacks the notifications of every member together.
/// A room that is not merged keeps no thread identifier, the same as before
/// MATRIX-144.
///
/// Mute (orchestrator decision 2026-11-10): a merged chat is muted when every
/// member room is muted, and muting it mutes every member room. A member that
/// is muted while a sibling is not is an inconsistent state; the notification
/// then follows the member's own mute and does not post. This needs no code
/// here: per-room mute is a push rule, so the SDK does not report the event,
/// and the MATRIX-77 label mute is still read for the member room
/// (`NotificationDecision.decide(isMutedByLabel:isLowPriority:settings:)`).
/// A merged chat whose members are all muted therefore never notifies. The
/// low priority tag (MATRIX-272) is read for the member room the same way.
public struct MergedNotificationRemap: Equatable, Sendable {
    /// The notification title.
    public var title: String
    /// The chat's name: the merged chat's name, or the room's display name
    /// for a room that is not merged. MATRIX-146 uses it as the group name
    /// of a communication notification.
    public var chatName: String
    /// `UNNotificationContent.threadIdentifier`: the merged chat's ID, or nil
    /// (leave the content's default) for a room that is not merged.
    public var threadIdentifier: String?
    /// The rooms whose avatar the notification may show, best first. Use the
    /// first one that has an avatar. For a merged chat: its `avatarRoom` when
    /// that is still a member, then every member in order (the "first member
    /// room with an avatar" rule of `MergedChat.avatarRoom`). For a room that
    /// is not merged: that room only.
    public var avatarRoomCandidates: [String]
    /// The merged chat that holds the room, or nil.
    public var mergedChatId: String?

    public init(title: String, chatName: String, threadIdentifier: String?, avatarRoomCandidates: [String], mergedChatId: String?) {
        self.title = title
        self.chatName = chatName
        self.threadIdentifier = threadIdentifier
        self.avatarRoomCandidates = avatarRoomCandidates
        self.mergedChatId = mergedChatId
    }

    /// The title of a message notification, `"<sender> (<chat name>)"`. The
    /// same format `MatrixNotifications` used before MATRIX-144.
    ///
    /// MATRIX-283: the chat name shows only when it adds information. The
    /// SDK names a DM after the other person, so a DM from carter was
    /// `"carter (carter)"`. When the chat name is blank or is the sender's
    /// name (case and outer white space ignored), the title is the sender
    /// alone. The sender name is the SDK's, unchanged.
    ///
    /// - Parameters:
    ///   - senderDisplayName: the sender's display name, or the sender's user
    ///     ID when it has none.
    ///   - chatName: the room's display name, or the merged chat's name.
    public static func title(senderDisplayName: String, chatName: String) -> String {
        let chat = chatName.trimmingCharacters(in: .whitespacesAndNewlines)
        let sender = senderDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !chat.isEmpty, chat.compare(sender, options: .caseInsensitive) != .orderedSame else {
            return senderDisplayName
        }
        return "\(senderDisplayName) (\(chatName))"
    }

    /// Decides how a message notification from `roomId` shows.
    ///
    /// With an empty document (no merges) the result is the notification of
    /// before MATRIX-144: the room's own name, no thread identifier.
    ///
    /// Example: Seth writes in `!slack1`, which is a member of the merged chat
    /// "Seth" with ID `m1`. The title is `"Seth"` (MATRIX-283: the same name
    /// does not show twice), the thread identifier
    /// is `m1`, and a message from `!slack2` (the other member) stacks with it.
    ///
    /// - Parameters:
    ///   - roomId: the room the notification comes from.
    ///   - roomDisplayName: that room's display name.
    ///   - senderDisplayName: the sender's display name, or the sender's user
    ///     ID when it has none.
    ///   - document: the account's merged chats.
    /// - Returns: the title, thread identifier, and avatar rooms to use.
    public static func remap(
        roomId: String,
        roomDisplayName: String,
        senderDisplayName: String,
        document: MergedChatDocument
    ) -> MergedNotificationRemap {
        guard let merge = document.merge(containing: roomId) else {
            return MergedNotificationRemap(
                title: title(senderDisplayName: senderDisplayName, chatName: roomDisplayName),
                chatName: roomDisplayName,
                threadIdentifier: nil,
                avatarRoomCandidates: [roomId],
                mergedChatId: nil
            )
        }
        let trimmedName = merge.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let chatName = trimmedName.isEmpty ? roomDisplayName : trimmedName
        return MergedNotificationRemap(
            title: title(senderDisplayName: senderDisplayName, chatName: chatName),
            chatName: chatName,
            threadIdentifier: merge.id,
            avatarRoomCandidates: avatarRoomCandidates(of: merge),
            mergedChatId: merge.id
        )
    }

    /// The explicit avatar room when it is still a member, then every member
    /// in order, without repeats.
    private static func avatarRoomCandidates(of merge: MergedChat) -> [String] {
        var candidates: [String] = []
        if let avatarRoom = merge.avatarRoom, merge.rooms.contains(avatarRoom) {
            candidates.append(avatarRoom)
        }
        for room in merge.rooms where !candidates.contains(room) {
            candidates.append(room)
        }
        return candidates
    }
}
