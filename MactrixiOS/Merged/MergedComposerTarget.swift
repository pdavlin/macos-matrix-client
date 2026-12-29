import Core
import MatrixRustSDK
import Models
import OSLog
import SwiftUI
import UI

/// The composer's target for a merged chat (MATRIX-280): the iOS
/// `ComposerBar` over the Mac's shared `MergedComposerSession`.
///
/// The session picks the member room, with the Mac's rules: a reply or an
/// edit goes to the room of its message, and a new message goes to the
/// send target (`MergedSendTarget.resolve`: the manual pick, else the room
/// of the newest activity, else the default room). Every call goes to that
/// member's `LiveTimeline`, with the calls of `LiveComposerTarget`.
///
/// MATRIX-253: the draft is the Mac's: one text for each merged chat, in
/// memory for the app session (`MergedComposerSession.saveDraft`,
/// `MergedComposerDrafts`), because the target room can change while the
/// user writes. No member room's SDK draft is read or written. A reply or
/// an edit is not kept.
@MainActor
final class MergedComposerTarget: ComposerTarget {
    let session: MergedComposerSession
    /// The client whose image packs resolve the `:name:` tokens of an edit
    /// (MATRIX-156). Nil before a session is restored.
    let client: MatrixClient?

    /// The edit in progress, on the member timeline of its message.
    private var editTarget: (timeline: LiveTimeline, target: MessageEditTarget)?
    /// The reply from before the edit, on its member timeline, or nil.
    private var suspendedReply: (timeline: LiveTimeline, item: MatrixRustSDK.EventTimelineItem)?

    init(session: MergedComposerSession, client: MatrixClient?) {
        self.session = session
        self.client = client
    }

    var reply: ComposerReply? {
        session.replyTimeline?.sendReplyTo.map(ComposerReply.init(item:))
    }

    func cancelReply() {
        session.reply.wrappedValue = nil
    }

    /// Sends through the member that the session picks now. A reply goes
    /// with its message only when that member holds it, which the session's
    /// reply mode makes so.
    func send(body: String) async throws {
        let (target, replyTo) = try destination()
        let msg = messageEventContentFromMarkdown(md: body)
        guard try await target.send(
            msg,
            replyingTo: replyTo,
            openThreadRoot: LiveComposerTarget.openThreadRoot,
            textLength: body.count
        ) else {
            throw LiveComposerTarget.TimelineNotReadyError()
        }
        // The member timeline has no container: the merged one scrolls.
        session.requestScrollToBottom()
    }

    /// MATRIX-285: media goes to the same member as text, the one the "To:"
    /// chip shows, through the shared `LiveTimeline.sendMedia`.
    func sendMedia(_ attachments: [ComposerAttachment], draftText: String) async throws {
        let (target, replyTo) = try destination()
        guard try await target.sendMedia(
            attachments,
            draftText: draftText,
            replyingTo: replyTo,
            openThreadRoot: LiveComposerTarget.openThreadRoot
        ) else {
            throw LiveComposerTarget.TimelineNotReadyError()
        }
        session.requestScrollToBottom()
    }

    /// The member timeline that the session picks now, and the reply that
    /// goes with the message.
    private func destination() throws -> (LiveTimeline, MatrixRustSDK.EventTimelineItem?) {
        guard let target = session.composerTimeline else {
            Logger.composerIOS.error("merged send: no member room to send to")
            throw LiveComposerTarget.TimelineNotReadyError()
        }
        let replyMember = session.replyTimeline
        return (target, Self.reply(replyMember?.sendReplyTo, heldBy: replyMember, sendingThrough: target))
    }

    /// The reply that goes with a message, text or media: the member's reply
    /// only when the message goes through that member, because a Matrix
    /// reply must be in the room of its event. The session's reply mode
    /// makes the target that member, so this is a guard.
    nonisolated static func reply<Member: AnyObject, Item>(
        _ item: Item?,
        heldBy replyMember: Member?,
        sendingThrough target: Member
    ) -> Item? {
        replyMember === target ? item : nil
    }

    func noteTyping() async {
        session.composerTextDidChange(isTyping: true)
    }

    /// The Mac composer's calls on every text change: the target stays still
    /// while the field has text, and the typing notice goes to the target
    /// only (`MergedChatRouting.composerTypingNotices`).
    func textDidChange(isEmpty: Bool) async {
        await contentDidChange(isTextEmpty: isEmpty, hasAttachments: false)
    }

    /// MATRIX-285: attachments keep the target still too, as on the Mac
    /// (`composerContentDidChange(hasContent:)` counts text or attachments).
    /// Only text is typing.
    func contentDidChange(isTextEmpty: Bool, hasAttachments: Bool) async {
        session.composerContentDidChange(hasContent: !isTextEmpty || hasAttachments)
        session.composerTextDidChange(isTyping: !isTextEmpty)
    }

    // MARK: - Edit (MATRIX-252)

    var pendingEditId: String? {
        session.members.lazy.compactMap(\.pendingComposerEdit).first?.id
    }

    /// Takes the edit a row asked its member timeline for. The session's
    /// target moves to that member until the edit ends.
    func takePendingEdit() -> ComposerEditRequest? {
        guard let member = session.members.first(where: { $0.pendingComposerEdit != nil }),
              let target = member.pendingComposerEdit
        else { return nil }
        member.pendingComposerEdit = nil
        editTarget = (member, target)
        session.editDidBegin(in: member)
        client?.loadImagePacks(forRoom: member.room.id)
        return ComposerEditRequest(id: target.id, kind: target.kind, originalDraftText: target.originalDraftText)
    }

    func suspendReply() {
        if let timeline = session.replyTimeline, let item = timeline.sendReplyTo {
            suspendedReply = (timeline, item)
        }
        session.reply.wrappedValue = nil
    }

    func resumeReply(restores: Bool) {
        if restores, let suspendedReply {
            suspendedReply.timeline.sendReplyTo = suspendedReply.item
        }
        suspendedReply = nil
        editTarget = nil
        session.editDidEnd()
    }

    func saveEdit(_ request: ComposerEditRequest, content: ComposerEditContent) async throws {
        guard let editTarget, editTarget.target.id == request.id else { throw LiveComposerTarget.UnknownEditError() }
        let packs = client?.imagePacks.packs(forRoom: editTarget.timeline.room.id) ?? []
        try await editTarget.timeline.edit(editTarget.target, with: content.resolvingEmoji(in: packs))
    }

    // MARK: - Draft (MATRIX-253)

    func loadDraft() async -> ComposerDraftLoad {
        let text = session.draftText
        return text.isEmpty ? .empty : .draft(text: text, kind: .newMessage)
    }

    /// Writes the text only. While the composer edits, that is the text from
    /// before the edit (`MergedComposerDrafts.textToKeep`).
    func saveDraft(_ content: ComposerDraftContent) async -> Bool {
        session.saveDraft(composerText: content.text, textBeforeEdit: content.textBeforeEdit)
        // MATRIX-224: the merged chat's row shows the draft.
        client?.composerDrafts.mergedDraftDidChange(mergeId: session.merge.id, text: session.draftText)
        return true
    }

    /// A loaded draft keeps the target still, as typed text does, with no
    /// typing notice.
    func draftDidRestore(hasContent: Bool) async {
        session.composerContentDidChange(hasContent: hasContent)
    }
}

/// The member room a merged chat's composer sends to (MATRIX-280): the
/// Mac's target chip (`UI.ComposerTargetPicker`), "To: Slack • DevObsessed"
/// with the reason, and its menu to pick another member room or to go back
/// to the automatic choice. During a reply or an edit the chip shows the
/// message's room with no menu.
///
/// The Mac puts the chip beside the reply or edit bar. The phone is too
/// narrow for both on one line, so the chip has its own row over the bars.
struct MergedComposerTargetRow: View {
    let session: MergedComposerSession

    var body: some View {
        if let target = session.composerTarget {
            MergedComposerTargetChip(options: session.targetOptions, target: target) { session.pick($0) }
        }
    }
}

/// The target chip's row, from plain values, so a test can draw it.
struct MergedComposerTargetChip: View {
    /// The member rooms that loaded, in member order.
    let options: [ComposerTargetOption]
    let target: MergedSendTarget
    /// The picked room ID, or nil for the automatic choice.
    let onSelect: (String?) -> Void

    var body: some View {
        // The chip has its own width, and a long room name can be wider than
        // the composer's field (MATRIX-301).
        ScrollView(.horizontal, showsIndicators: false) {
            UI.ComposerTargetPicker(
                options: options,
                selectedRoomId: target.roomId,
                reason: target.reason,
                onSelect: onSelect
            )
            .padding(.horizontal, 12)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .padding(.top, 10)
        .accessibilityIdentifier("mergedComposerTarget")
    }
}
