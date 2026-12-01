import Foundation
import MatrixRustSDK
import Models

// MARK: - Chat-list mapping (MATRIX-67)

// SDK → Models translation for the sidebar inbox. The wording rules live in
// `Models.ChatListLatestEvent.preview(isDirect:)`; this file only names which
// SDK case is which neutral kind. Content switches are exhaustive with no
// `default`, so a new SDK case breaks the build instead of silently showing
// no preview.

extension MatrixRustSDK.LatestEventValue {
    /// The room's latest event as the chat list describes it, or nil when the
    /// SDK has none.
    var chatListEvent: Models.ChatListLatestEvent? {
        switch self {
        case .none:
            return nil
        case let .remote(timestamp: timestamp, sender: sender, isOwn: isOwn, profile: profile, content: content):
            return content.chatListEvent(
                timestamp: timestamp,
                sender: ChatListSender(userId: sender, displayName: profile.readyDisplayName, isOwn: isOwn),
                hasSendFailure: false
            )
        case let .remoteInvite(timestamp: timestamp, inviter: inviter, inviterProfile: inviterProfile):
            return ChatListLatestEvent(
                timestamp: Self.date(timestamp),
                sender: ChatListSender(userId: inviter ?? "", displayName: inviterProfile.readyDisplayName, isOwn: false),
                content: .invite
            )
        case let .local(timestamp: timestamp, sender: sender, profile: profile, content: content, state: state):
            // A local echo is always the account's own event.
            return content.chatListEvent(
                timestamp: timestamp,
                sender: ChatListSender(userId: sender, displayName: profile.readyDisplayName, isOwn: true),
                hasSendFailure: state.isSendFailure
            )
        }
    }

    /// The SDK timestamp is milliseconds since the Unix epoch.
    static func date(_ timestamp: Timestamp) -> Date {
        Date(timeIntervalSince1970: TimeInterval(timestamp) / 1000)
    }
}

extension MatrixRustSDK.LatestEventValueLocalState {
    /// The send queue gave up on this local echo. The row shows a red error
    /// dot.
    var isSendFailure: Bool {
        switch self {
        case .cannotBeSent:
            return true
        case .isSending, .hasBeenSent:
            return false
        }
    }
}

extension MatrixRustSDK.ProfileDetails {
    /// The display name once the profile has loaded; nil while it is pending,
    /// unavailable, or failed, so the preview falls back to the localpart.
    var readyDisplayName: String? {
        guard case let .ready(displayName: displayName, displayNameAmbiguous: _, avatarUrl: _, status: _, call: _) = self else {
            return nil
        }
        return displayName
    }
}

extension MatrixRustSDK.TimelineItemContent {
    func chatListEvent(
        timestamp: Timestamp,
        sender: ChatListSender,
        hasSendFailure: Bool
    ) -> Models.ChatListLatestEvent {
        var sender = sender
        // A membership line names the member whose membership changed, which
        // is not always the event's sender (an invite, a kick).
        if case let .roomMembership(userId: userId, userDisplayName: userDisplayName, change: _, reason: _) = self {
            sender = ChatListSender(userId: userId, displayName: userDisplayName, isOwn: false)
        }
        return ChatListLatestEvent(
            timestamp: MatrixRustSDK.LatestEventValue.date(timestamp),
            sender: sender,
            content: chatListContent,
            hasSendFailure: hasSendFailure
        )
    }

    var chatListContent: Models.ChatListPreviewContent {
        switch self {
        case let .msgLike(content: content):
            return content.kind.chatListContent
        case let .roomMembership(userId: _, userDisplayName: _, change: change, reason: _):
            return .membership(Self.chatListMembershipChange(change))
        case .callInvite, .rtcNotification, .profileChange, .state, .failedToParseMessageLike, .failedToParseState:
            return .other
        }
    }

    private static func chatListMembershipChange(_ change: MatrixRustSDK.MembershipChange?) -> Models.ChatListMembershipChange {
        switch change {
        case .joined, .invitationAccepted:
            return .joined
        case .left:
            return .left
        case .invited:
            return .invited
        default:
            return .other
        }
    }
}

extension MatrixRustSDK.MsgLikeKind {
    var chatListContent: Models.ChatListPreviewContent {
        switch self {
        case let .message(content: content):
            return content.msgType.chatListContent
        case .sticker:
            return .sticker
        case let .poll(
            question: question,
            kind: _,
            maxSelections: _,
            answers: _,
            votes: _,
            endTime: _,
            hasBeenEdited: _
        ):
            return .poll(question: question)
        case .redacted:
            return .redacted
        case .unableToDecrypt:
            return .unableToDecrypt
        case .other:
            return .other
        case .liveLocation:
            return .location
        }
    }
}

extension MatrixRustSDK.MessageType {
    var chatListContent: Models.ChatListPreviewContent {
        switch self {
        case let .text(content: content):
            return .text(content.displayBody)
        case let .notice(content: content):
            return .text(content.body)
        case let .emote(content: content):
            return .emote(content.body)
        case .image:
            return .image
        case .video:
            return .video
        case .audio:
            return .audio
        case let .file(content: content):
            return .file(name: content.filename)
        case .gallery:
            return .gallery
        case .location:
            return .location
        case let .other(msgtype: _, body: body):
            return .text(body)
        }
    }
}

extension Models.ChatListFilter {
    /// The SDK room-list filter for this chat-list filter.
    ///
    /// Unread, People, and Groups refine the inbox, so they also exclude low
    /// priority rooms. Every kind is OR-ed with `.space`: the Spaces section
    /// and the space-child rows look up joined spaces in the same entries list,
    /// and a filter that dropped them would turn joined spaces into "Join"
    /// rows. The chat list itself skips spaces.
    var roomListFilter: RoomListEntriesDynamicFilterKind {
        roomListFilter(labelRooms: nil)
    }

    /// MATRIX-77: the filter narrowed to a label's rooms. Spaces still pass,
    /// for the reason above; the label narrows only the chats.
    ///
    /// MATRIX-206, MATRIX-207, MATRIX-224: Archived, Snoozed, and Drafts
    /// have no SDK kind: the caller narrows each to its rooms. Without a
    /// narrowing it shows no chat.
    func roomListFilter(labelRooms: [String]?) -> RoomListEntriesDynamicFilterKind {
        var chats = chatFilters
        if let labelRooms {
            chats.append(.identifiers(identifiers: labelRooms))
        } else if narrowsByRoomIds {
            chats.append(.identifiers(identifiers: []))
        }
        return .any(filters: [.space, .all(filters: chats)])
    }

    private var chatFilters: [RoomListEntriesDynamicFilterKind] {
        switch self {
        case .inbox:
            [.nonLowPriority]
        case .unanswered, .drafts:
            // MATRIX-224: they refine the Inbox. Unanswered drops chats
            // app-side; Drafts gets the draft rooms as its narrowing.
            [.nonLowPriority]
        case .unread:
            // SDK 26.11.11 renamed `.unread`; `.notifications` is its old rule.
            [.nonLowPriority, .readReceipts(expect: .notifications)]
        case .people:
            [.nonLowPriority, .category(expect: .people)]
        case .groups:
            [.nonLowPriority, .category(expect: .group)]
        case .lowPriority:
            [.lowPriority]
        case .archived, .snoozed:
            // Low priority or not: the narrowing picks the rooms.
            []
        }
    }
}

public extension SidebarRoom {
    /// The chat-list row for this room. `now` decides the timestamp bucket.
    /// `mutedByLabel` is MATRIX-77's label mute: every label that holds the
    /// room is muted.
    func chatListRow(now: Date = .now, mutedByLabel: Bool = false) -> Models.ChatListRowModel {
        let isDirect = roomInfo?.isDirect == true
        let preview = latestEvent?.preview(isDirect: isDirect)
        let unread = roomInfo.map { info in
            ChatListUnread(
                numUnreadMessages: info.numUnreadMessages,
                numUnreadNotifications: info.numUnreadNotifications,
                numUnreadMentions: info.numUnreadMentions,
                isMarkedUnread: info.isMarkedUnread,
                isMuted: info.isMuted,
                isMutedByLabel: mutedByLabel
            )
        } ?? ChatListUnread(isMutedByLabel: mutedByLabel)
        let people = chatListPeople

        return ChatListRowModel(
            id: id,
            title: room.displayName() ?? (isDirect ? "Unknown user" : "Unknown room"),
            avatarUrl: room.avatarUrl(),
            isDirect: isDirect,
            preview: preview?.text,
            timestamp: latestEvent.map { ChatListTimestamp.text(for: $0.timestamp, now: now) },
            unread: unread,
            hasSendFailure: preview?.hasSendFailure ?? false,
            network: people.network,
            heroes: people.heroes,
            otherMemberCount: people.otherMemberCount
        )
    }

    /// The faces, "+N" count, and network badge of this room's chat-list
    /// row. MATRIX-133: the loaded members stand in for missing heroes. The
    /// merged timeline's source note (MATRIX-142) reads the network from
    /// here too, so both show the same badge.
    var chatListPeople: Models.ChatListRowPeople {
        ChatListRowPeople(
            visibleHeroes: roomInfo?.chatListHeroes ?? [],
            heroUserIds: roomInfo?.heroes.map(\.userId) ?? [],
            joinedMembersCount: roomInfo?.joinedMembersCount,
            members: memberCluster
        )
    }

    /// The room's bridged network: the network of the chat-list badge, else
    /// the network of a service member, the bridge bot of a room with a name
    /// (MATRIX-147). The merged chat's source label and the reply rule
    /// (MATRIX-232, `ThreadedReplyRule`) read it, so they agree on the room.
    var network: ChatListNetwork? {
        chatListPeople.network ?? ChatListNetwork.detect(heroUserIds: roomInfo?.serviceMembers ?? [])
    }
}

extension MatrixRustSDK.RoomInfo {
    /// MATRIX-129: the heroes the chat-list avatar may show, in server order,
    /// without service members and bridge bots (`ChatListHero.visible`).
    var chatListHeroes: [Models.ChatListHero] {
        let candidates = heroes.map { (hero: MatrixRustSDK.RoomHero) -> Models.ChatListHero in
            Models.ChatListHero(userId: hero.userId, displayName: hero.displayName, avatarUrl: hero.avatarUrl)
        }
        return Models.ChatListHero.visible(candidates, serviceMembers: serviceMembers)
    }

    /// The user set the room's notification mode to mute. The row's mute
    /// glyph, and the Mute or Unmute item of a chat (MATRIX-272).
    public var isMuted: Bool {
        if case .mute = cachedUserDefinedNotificationMode {
            return true
        }
        return false
    }
}

extension MatrixRustSDK.RoomMembersIterator {
    /// MATRIX-133: every member the iterator holds, mapped for the chat-list
    /// member fallback. Reads one chunk the size of the whole list, as
    /// `LiveRoom.syncMembers()` does.
    func allChatListMembers() -> [Models.ChatListMember] {
        let members = nextChunk(chunkSize: len()) ?? []
        return members.map { (member: MatrixRustSDK.RoomMember) -> Models.ChatListMember in
            member.chatListMember
        }
    }
}

extension MatrixRustSDK.RoomMember {
    /// MATRIX-133: this member as the chat-list member fallback reads it.
    var chatListMember: Models.ChatListMember {
        Models.ChatListMember(
            userId: userId,
            displayName: displayName,
            avatarUrl: avatarUrl,
            isJoined: membership.isJoin,
            isIgnored: isIgnored,
            powerLevel: powerLevel.chatListPowerLevel
        )
    }
}

extension MatrixRustSDK.MembershipState {
    /// True for `join`. Every other state is not in the chat.
    var isJoin: Bool {
        switch self {
        case .join:
            return true
        case .ban, .invite, .knock, .leave, .custom:
            return false
        }
    }
}

extension MatrixRustSDK.PowerLevel {
    /// MATRIX-133: the power level as the member fallback sorts it.
    var chatListPowerLevel: Models.ChatListMember.PowerLevel {
        switch self {
        case .infinite:
            return .infinite
        case let .value(value: value):
            return .value(value)
        }
    }
}
