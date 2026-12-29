import Core
import MatrixRustSDK
import Models
import OSLog

/// The composer's target for a live room or thread (MATRIX-86, MATRIX-245).
///
/// It makes the calls the Mac `ChatInputView` makes, and no others: the body
/// goes through `messageEventContentFromMarkdown`, then the shared
/// `LiveTimeline.send(_:replyingTo:openThreadRoot:)`. The reply target is the
/// shared `LiveTimeline.sendReplyTo`, which the row's Reply action sets.
///
/// MATRIX-246: the shared route (`Models.ReplyRoute`) picks the destination,
/// as on the Mac (MATRIX-232). A reply in a room whose network puts every
/// reply in a thread (`ThreadedReplyRule`), or a reply to a thread root,
/// goes into the thread of its target through a thread-focused SDK
/// timeline. Any other reply from the room timeline is a plain reply. On a
/// thread timeline every message goes into its thread.
///
/// MATRIX-252: the row's Edit action sets the shared
/// `LiveTimeline.pendingComposerEdit` (`requestEdit(of:)`). The composer
/// takes it from here, and the save goes through the shared
/// `LiveTimeline.edit(_:with:)`, as on the Mac.
///
/// MATRIX-253: the draft goes to the SDK's draft store of the room, for the
/// timeline's thread root, with the calls and the draft types of the Mac
/// (`ChatInputView+Draft`). A save or a clear on the room timeline also
/// goes to the chat list's draft cache.
@MainActor
final class LiveComposerTarget: ComposerTarget {
    struct TimelineNotReadyError: Error {}

    /// The edit to save is not the one the composer started.
    struct UnknownEditError: Error {}

    /// The `openThreadRoot` that the composer gives the shared route: always
    /// nil. The Mac passes the thread its panel shows beside the room
    /// (MATRIX-216). On iOS the thread screen covers the room, so the room
    /// composer is never on screen with a thread, and the thread screen's
    /// own composer has the thread as its focus.
    nonisolated static let openThreadRoot: String? = nil

    let timeline: LiveTimeline
    /// The client whose image packs resolve the `:name:` tokens of an edit
    /// (MATRIX-156), as on the Mac. Nil before a session is restored.
    let client: MatrixClient?
    /// The chat list's draft cache (MATRIX-224): the client's, unless a
    /// test gives one.
    let drafts: ChatListDraftsModel?

    /// The SDK side of the edit in progress (MATRIX-252).
    private var editTarget: MessageEditTarget?
    /// The reply target from before the edit, or nil.
    private var suspendedReply: MatrixRustSDK.EventTimelineItem?

    init(timeline: LiveTimeline, client: MatrixClient? = nil, drafts: ChatListDraftsModel? = nil) {
        self.timeline = timeline
        self.client = client
        self.drafts = drafts ?? client?.composerDrafts
    }

    var reply: ComposerReply? {
        timeline.sendReplyTo.map(ComposerReply.init(item:))
    }

    func cancelReply() {
        timeline.sendReplyTo = nil
    }

    func send(body: String) async throws {
        let msg = messageEventContentFromMarkdown(md: body)
        guard try await timeline.send(
            msg,
            replyingTo: timeline.sendReplyTo,
            openThreadRoot: Self.openThreadRoot,
            textLength: body.count
        ) else {
            throw TimelineNotReadyError()
        }
        // Enqueued: the send queue owns it from here.
        timeline.requestScrollToBottom()
    }

    /// MATRIX-285: the same route as a text message, through the shared
    /// `LiveTimeline.sendMedia(_:draftText:replyingTo:openThreadRoot:)`.
    func sendMedia(_ attachments: [ComposerAttachment], draftText: String) async throws {
        guard try await timeline.sendMedia(
            attachments,
            draftText: draftText,
            replyingTo: timeline.sendReplyTo,
            openThreadRoot: Self.openThreadRoot
        ) else {
            throw TimelineNotReadyError()
        }
        timeline.requestScrollToBottom()
    }

    func noteTyping() async {
        do {
            try await timeline.room.room.typingNotice(isTyping: true)
        } catch {
            Logger.composerIOS.warning("failed to send typing notice: \(error)")
        }
    }

    // MARK: - Edit (MATRIX-252)

    var pendingEditId: String? {
        timeline.pendingComposerEdit?.id
    }

    func takePendingEdit() -> ComposerEditRequest? {
        guard let target = timeline.pendingComposerEdit else { return nil }
        timeline.pendingComposerEdit = nil
        editTarget = target
        // MATRIX-156: the save resolves emoji against the message's room.
        client?.loadImagePacks(forRoom: timeline.room.id)
        return ComposerEditRequest(id: target.id, kind: target.kind, originalDraftText: target.originalDraftText)
    }

    func suspendReply() {
        suspendedReply = timeline.sendReplyTo
        timeline.sendReplyTo = nil
    }

    func resumeReply(restores: Bool) {
        if restores {
            timeline.sendReplyTo = suspendedReply
        }
        suspendedReply = nil
    }

    func saveEdit(_ request: ComposerEditRequest, content: ComposerEditContent) async throws {
        guard let target = editTarget, target.id == request.id else { throw UnknownEditError() }
        let packs = client?.imagePacks.packs(forRoom: timeline.room.id) ?? []
        try await timeline.edit(target, with: content.resolvingEmoji(in: packs))
    }

    // MARK: - Draft (MATRIX-253)

    var canRestoreDraftEvents: Bool {
        timeline.timeline != nil
    }

    func loadDraft() async -> ComposerDraftLoad {
        do {
            guard let draft = try await timeline.room.room.loadComposerDraft(threadRoot: timeline.focusedThreadId) else {
                return .empty
            }
            return .draft(text: draft.plainText, kind: ComposerDraftKind(draft.draftType))
        } catch {
            Logger.composerIOS.error("failed to load draft: \(error)")
            return .failed
        }
    }

    /// The match commits the reply, or the SDK side of the edit, only when
    /// the composer says so: the user can change the composer during the
    /// lookup.
    func findDraftEvent(_ kind: ComposerDraftKind) async -> ComposerDraftEventMatch? {
        guard let inner = timeline.timeline else { return nil }
        let eventId: String
        switch kind {
        case .newMessage: return nil
        case let .reply(id), let .edit(id): eventId = id
        }
        let item: MatrixRustSDK.EventTimelineItem
        do {
            item = try await inner.getEventTimelineItemByEventId(eventId: eventId)
        } catch {
            Logger.composerIOS.error("failed to find the draft's message: \(error)")
            return nil
        }
        guard case .edit = kind else {
            return ComposerDraftEventMatch(edit: nil) { [timeline] in
                timeline.sendReplyTo = item
            }
        }
        guard let target = MessageEditTarget(event: item) else {
            Logger.composerIOS.error("the draft's edit target is not editable: \(eventId)")
            return nil
        }
        let request = ComposerEditRequest(id: target.id, kind: target.kind, originalDraftText: target.originalDraftText)
        return ComposerDraftEventMatch(edit: request) { [weak self] in
            guard let self else { return }
            editTarget = target
            // MATRIX-156: the save resolves emoji against the message's room.
            client?.loadImagePacks(forRoom: timeline.room.id)
        }
    }

    func saveDraft(_ content: ComposerDraftContent) async -> Bool {
        let room = timeline.room.room
        let threadRoot = timeline.focusedThreadId
        do {
            if content.isEmpty {
                try await room.clearComposerDraft(threadRoot: threadRoot)
                reportDraftToChatList(nil)
                return true
            }
            // A local echo has no event ID yet, so its edit is not saved.
            guard let draftType = Self.sdkDraftType(content.kind, edit: editTarget.map { ($0.id, $0.itemId) }) else {
                return false
            }
            let draft = ComposerDraft(plainText: content.text, htmlText: nil, draftType: draftType, attachments: [])
            try await room.saveComposerDraft(draft: draft, threadRoot: threadRoot)
            reportDraftToChatList(draft)
            return true
        } catch {
            Logger.composerIOS.error("failed to save draft: \(error)")
            return false
        }
    }

    /// The SDK's draft type of `kind`, or nil for an edit that cannot be
    /// saved: of a local echo, or not of the message this target edits.
    ///
    /// - Parameters:
    ///   - kind: the composer's draft kind.
    ///   - edit: the ID and the SDK item ID of the message this target
    ///     edits, or nil.
    nonisolated static func sdkDraftType(
        _ kind: ComposerDraftKind,
        edit: (id: String, itemId: MatrixRustSDK.EventOrTransactionId)?
    ) -> ComposerDraftType? {
        switch kind {
        case .newMessage:
            return .newMessage
        case let .reply(id):
            return .reply(eventId: id)
        case let .edit(id):
            guard let edit, edit.id == id, case let .eventId(eventId) = edit.itemId else { return nil }
            return .edit(eventId: eventId)
        }
    }

    /// Only the room timeline's draft shows on the chat list row.
    private func reportDraftToChatList(_ draft: ComposerDraft?) {
        guard timeline.focusedThreadId == nil else { return }
        drafts?.roomDraftDidChange(roomId: timeline.room.id, draft: draft)
    }
}

extension ComposerDraftKind {
    /// The kind of the SDK draft type.
    init(_ type: ComposerDraftType) {
        switch type {
        case .newMessage: self = .newMessage
        case let .reply(eventId): self = .reply(id: eventId)
        case let .edit(eventId): self = .edit(id: eventId)
        }
    }
}

extension ComposerReply {
    /// The preview of the SDK reply target `item`.
    init(item: MatrixRustSDK.EventTimelineItem) {
        self.init(
            id: item.eventOrTransactionId.id,
            senderName: item.fingerprintSenderName,
            preview: item.content.description
        )
    }
}
