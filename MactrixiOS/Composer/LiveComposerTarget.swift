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

    /// The SDK side of the edit in progress (MATRIX-252).
    private var editTarget: MessageEditTarget?
    /// The reply target from before the edit, or nil.
    private var suspendedReply: MatrixRustSDK.EventTimelineItem?

    init(timeline: LiveTimeline, client: MatrixClient? = nil) {
        self.timeline = timeline
        self.client = client
    }

    var reply: ComposerReply? {
        timeline.sendReplyTo.map(ComposerReply.init(item:))
    }

    func cancelReply() {
        timeline.sendReplyTo = nil
    }

    func send(body: String) async throws {
        let msg = messageEventContentFromMarkdown(md: body)
        guard try await timeline.send(msg, replyingTo: timeline.sendReplyTo, openThreadRoot: Self.openThreadRoot) else {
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
