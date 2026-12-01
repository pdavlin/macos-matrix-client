import Foundation

/// One chat a broadcast sends to (MATRIX-168; contract §11, 2026-11-16).
///
/// A broadcast sends one text message to each chat of the rail filter
/// (MATRIX-172: every chat the account has, see `BroadcastTargetList`).
/// A plain chat is one target. A merged chat is one target too: the message
/// goes to one member room, not to every member.
public struct BroadcastTarget: Identifiable, Equatable, Sendable {
    /// The sidebar row's ID: the room ID, or the merged chat's ID.
    public var id: String
    /// The row the sheet draws: the title and the avatar inputs.
    public var row: ChatListRowModel
    /// The room the message goes to.
    public var roomId: String
    /// The merged chat's ID, or nil for a plain chat.
    public var mergedChatId: String?

    public init(id: String, row: ChatListRowModel, roomId: String, mergedChatId: String? = nil) {
        self.id = id
        self.row = row
        self.roomId = roomId
        self.mergedChatId = mergedChatId
    }

    /// The chat's name, as the sidebar shows it.
    public var title: String {
        row.title
    }

    /// The targets of a rail filter: one per sidebar row, in sidebar order
    /// (the pinned grid, then the list).
    ///
    /// - The Inbox gives no target: a broadcast needs a label or a space.
    /// - A space is never a target. `items` holds chats only.
    /// - A merged chat gives one target. Its room comes from the merged
    ///   chat's send-target rule (`MergedSendTarget.resolve`) over the
    ///   members the filter shows, so a broadcast to a label never sends to
    ///   a member room outside that label. The sidebar does not know who
    ///   wrote last in each member room, so with the default (empty)
    ///   `activity` the rule gives the merged chat's default room when the
    ///   filter shows it, else the first member the filter shows.
    ///
    /// - Parameters:
    ///   - items: the rows the sidebar shows for `filter`
    ///     (`ChatListMerging.visible(entries:filter:labels:spaces:document:)`,
    ///     `ordered`).
    ///   - filter: the resolved rail filter.
    ///   - activity: the newest message times per member room ID, if known.
    ///   - now: the current time, for the send-target rule.
    public static func targets(
        items: [ChatListItem],
        filter: ChatListRailFilter,
        activity: [String: MergedSendTarget.RoomActivity] = [:],
        now: Date = .now
    ) -> [BroadcastTarget] {
        guard filter != .inbox else { return [] }
        var seen = Set<String>()
        return items.compactMap { item -> BroadcastTarget? in
            guard seen.insert(item.id).inserted else { return nil }
            switch item {
            case let .room(entry):
                return BroadcastTarget(id: entry.id, row: entry.row, roomId: entry.id)
            case let .merged(merged):
                guard let target = MergedSendTarget.resolve(
                    rooms: merged.memberRoomIds,
                    defaultRoom: merged.merge.effectiveDefaultRoom,
                    activity: activity,
                    manualPick: nil,
                    now: now
                ) else { return nil }
                return BroadcastTarget(id: merged.id, row: merged.row, roomId: target.roomId, mergedChatId: merged.id)
            }
        }
    }

    /// The targets of a rail filter, from the client's chat rooms. The
    /// parameters are those of
    /// `ChatListMerging.visible(entries:filter:labels:spaces:document:)`.
    public static func targets(
        entries: [ChatListEntry],
        filter: ChatListRailFilter,
        labels: ChatLabelDocument,
        spaces: RoomSpaceMap,
        document: MergedChatDocument,
        now: Date = .now
    ) -> [BroadcastTarget] {
        // A label the labels do not hold shows the Inbox.
        if case let .label(id) = filter, labels.label(id: id) == nil {
            return []
        }
        let visible = ChatListMerging.visible(
            entries: entries, filter: filter, labels: labels, spaces: spaces, document: document
        )
        return targets(items: visible.ordered, filter: filter, now: now)
    }
}

/// The image of a broadcast, with its caption (MATRIX-177).
public struct BroadcastImage: Equatable, Sendable {
    /// The image, as the composer holds it: the bytes or the file, and the
    /// measured size and thumbnail.
    public var attachment: ComposerAttachment
    /// The caption, or nil for none. Never blank.
    public var caption: String?

    public init(attachment: ComposerAttachment, caption: String?) {
        self.attachment = attachment
        self.caption = caption
    }
}

/// What a broadcast sends to each target (MATRIX-177).
public enum BroadcastMessage: Equatable, Sendable {
    /// A text message (MATRIX-168).
    case text(String)
    /// One image with an optional caption.
    case image(BroadcastImage)
}

/// The media URLs of the shared upload of a broadcast image (MATRIX-177):
/// the image, and its thumbnail if it has one.
public struct BroadcastUpload: Equatable, Sendable {
    /// The `mxc://` URL of the image.
    public var url: String
    /// The `mxc://` URL of the thumbnail, or nil for none.
    public var thumbnailUrl: String?

    public init(url: String, thumbnailUrl: String? = nil) {
        self.url = url
        self.thumbnailUrl = thumbnailUrl
    }
}

/// How a broadcast image reaches one chat (MATRIX-177; contract §11,
/// 2026-12-01).
///
/// The SDK has no call that uploads an encrypted file for later use, and
/// the app does not encrypt files itself (hard rule 1). So an unencrypted
/// chat gets the image from one shared, plain upload, and each encrypted
/// chat gets its own upload through its send queue, which encrypts it.
public enum BroadcastImageRoute: Equatable, Sendable {
    /// The `mxc://` URL of the one shared upload.
    case sharedUpload
    /// An upload for this chat only, through the room's send queue.
    case ownUpload

    /// The route for a chat.
    ///
    /// - Parameter encryption: the room's encryption state, or nil when the
    ///   client does not know the room.
    /// - Returns: `.sharedUpload` only for a room that is known to be
    ///   unencrypted. An unknown state counts as encrypted, so a plain file
    ///   never goes to an encrypted room.
    @MainActor
    public static func route(for encryption: EncryptionState?) -> BroadcastImageRoute {
        switch encryption {
        case .notEncrypted: .sharedUpload
        case .encrypted, .unknown, nil: .ownUpload
        }
    }

    /// The targets that get the shared upload.
    ///
    /// - Parameters:
    ///   - targets: the targets of the run.
    ///   - encryption: the encryption state of a room ID, or nil when the
    ///     client does not know the room.
    /// - Returns: the IDs of the targets whose room is known to be
    ///   unencrypted. Empty when every room is encrypted: then the run has
    ///   no shared upload.
    @MainActor
    public static func sharedUploadTargetIds(
        _ targets: [BroadcastTarget],
        encryption: (_ roomId: String) -> EncryptionState?
    ) -> Set<String> {
        Set(targets.filter { route(for: encryption($0.roomId)) == .sharedUpload }.map(\.id))
    }
}

/// What the broadcast sheet edits: the text, the image, and the checked
/// targets. Not stored anywhere (contract §11, 2026-11-16, decision 5).
public struct BroadcastDraft: Equatable, Sendable {
    /// The message, or the caption when the draft has an image.
    public var text: String
    /// The IDs of the checked targets.
    public var selectedIds: Set<String>
    /// The one image of the broadcast, or nil for a text (MATRIX-177).
    public var image: ComposerAttachment?

    public init(text: String = "", selectedIds: Set<String> = [], image: ComposerAttachment? = nil) {
        self.text = text
        self.selectedIds = selectedIds
        self.image = image
    }

    /// A new draft: no text, every target checked.
    public init(targets: [BroadcastTarget]) {
        self.init(text: "", selectedIds: Set(targets.map(\.id)))
    }

    /// The text that goes out: the draft text without the white space and
    /// the empty lines at its ends.
    public var outgoingText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The message that goes out: the image with the text as its caption,
    /// else the text. Nil for a draft with no image and a blank text.
    public var outgoingMessage: BroadcastMessage? {
        let text = outgoingText
        if let image {
            return .image(BroadcastImage(attachment: image, caption: text.isEmpty ? nil : text))
        }
        return text.isEmpty ? nil : .text(text)
    }

    /// The checked targets, in the order of `targets`.
    public func selectedTargets(in targets: [BroadcastTarget]) -> [BroadcastTarget] {
        targets.filter { selectedIds.contains($0.id) }
    }

    /// Whether the review step can open: at least one of `targets` is
    /// checked, and the draft has a text that is not blank, or an image
    /// whose measurement is done (the caption is optional).
    public func canReview(targets: [BroadcastTarget]) -> Bool {
        guard outgoingMessage != nil, image?.isReady ?? true else { return false }
        return targets.contains { selectedIds.contains($0.id) }
    }

    public mutating func setSelected(_ isSelected: Bool, id: String) {
        if isSelected {
            selectedIds.insert(id)
        } else {
            selectedIds.remove(id)
        }
    }

    public mutating func selectAll(_ targets: [BroadcastTarget]) {
        selectedIds = Set(targets.map(\.id))
    }

    public mutating func selectNone() {
        selectedIds = []
    }
}

/// The confirm rule of the review step (contract §11, 2026-11-16,
/// decision 4).
public enum BroadcastConfirmation {
    /// Above this number of targets, the user must type the count.
    public static let typedCountThreshold = 20

    /// Whether the review step shows the count field.
    public static func needsTypedCount(targetCount: Int) -> Bool {
        targetCount > typedCountThreshold
    }

    /// Whether the "Send to N Chats" button is enabled.
    ///
    /// - Parameters:
    ///   - targetCount: the number of checked targets.
    ///   - typedCount: the content of the count field.
    public static func isConfirmed(targetCount: Int, typedCount: String) -> Bool {
        guard targetCount > 0 else { return false }
        guard needsTypedCount(targetCount: targetCount) else { return true }
        return Int(typedCount.trimmingCharacters(in: .whitespaces)) == targetCount
    }
}

/// Reads a broadcast text for custom emoji tokens.
public enum BroadcastText {
    /// Whether the text can hold a `:name:` custom emoji token: two colons
    /// with one or more characters and no white space between them. A cheap
    /// test that decides if a target room's image packs must load before
    /// the send. `ComposerEmojiMarkup` decides what resolves.
    public static func mayHoldEmojiToken(_ text: String) -> Bool {
        var runLength: Int?
        for character in text {
            if character == ":" {
                if let length = runLength, length > 0 {
                    return true
                }
                runLength = 0
            } else if character.isWhitespace {
                runLength = nil
            } else if let length = runLength {
                runLength = length + 1
            }
        }
        return false
    }
}
