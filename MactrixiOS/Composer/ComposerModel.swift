import Core
import Foundation
import Models
import Observation
import OSLog

/// Pure send rules for the iOS composer (MATRIX-86).
enum ComposerRules {
    /// The body the composer sends for `text`: surrounding whitespace and
    /// newlines are trimmed, inner newlines are kept. Nil when nothing is left.
    static func outgoingBody(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// The send button is enabled when there is a body and no send is in
    /// flight.
    static func canSend(text: String, isSending: Bool) -> Bool {
        !isSending && outgoingBody(text) != nil
    }

    /// MATRIX-285: with attachments the button sends them, with the text as
    /// the caption or with no caption.
    static func canSend(text: String, hasAttachments: Bool, isSending: Bool) -> Bool {
        hasAttachments ? !isSending : canSend(text: text, isSending: isSending)
    }

    /// The send button in edit mode (MATRIX-252). An edit cannot empty a
    /// text message (`ComposerEdit.saveDecision` keeps editing), so a blank
    /// text disables the button. A blank caption removes the caption.
    static func canSaveEdit(kind: ComposerEditKind, text: String, isSending: Bool) -> Bool {
        if isSending { return false }
        switch kind {
        case .message: return outgoingBody(text) != nil
        case .caption: return true
        }
    }
}

/// The message a send will reply to, reduced to what the preview bar draws.
struct ComposerReply: Equatable {
    /// The target's event or transaction id: a new target is a new preview.
    let id: String
    let senderName: String
    let preview: String
}

/// A message the composer edits (MATRIX-252), with no SDK types. The live
/// target keeps the SDK side (`Core.MessageEditTarget`) under `id`.
struct ComposerEditRequest: Equatable {
    /// The event or transaction ID of the message.
    let id: String
    /// Whether the edit replaces the body or the caption.
    let kind: ComposerEditKind
    /// The text the composer starts with, as draft text.
    let originalDraftText: String
}

/// One edit in the composer (MATRIX-252): the message, and the text from
/// before the edit, which comes back when the edit ends. The iOS twin of the
/// Mac `ComposerEditSession`.
struct ComposerEditState: Equatable {
    let request: ComposerEditRequest
    let previousText: String

    /// The one-line preview of the original text that the edit bar shows.
    var previewText: String {
        ComposerEdit.previewText(fromDraftText: request.originalDraftText)
    }
}

/// What the composer sends through (MATRIX-86). The live target wraps the
/// room's `LiveTimeline`; the DEBUG fixture has its own.
@MainActor
protocol ComposerTarget: AnyObject {
    /// The current reply target, or nil for a plain message.
    var reply: ComposerReply? { get }
    func cancelReply()
    /// Enqueues `body`, as a reply when `reply` is set. Throws when the
    /// message never reached the send queue. A later failure surfaces on the
    /// local echo instead.
    func send(body: String) async throws
    /// The user typed into a non-empty composer.
    func noteTyping() async
    /// The composer's text changed (MATRIX-280). The default sends a typing
    /// notice for a text that is not empty (`noteTyping()`).
    func textDidChange(isEmpty: Bool) async
    /// The composer's text or attachments changed (MATRIX-285). The default
    /// is `textDidChange(isEmpty:)`: attachments alone send no typing notice.
    func contentDidChange(isTextEmpty: Bool, hasAttachments: Bool) async

    // MARK: Media (MATRIX-285)

    /// Starts a media send of `attachments` with `draftText` as the caption,
    /// as a reply when `reply` is set, through the shared
    /// `LiveTimeline.sendMedia(_:draftText:replyingTo:openThreadRoot:)`.
    /// Throws when the send never started. A later failure shows on the
    /// local echo instead.
    func sendMedia(_ attachments: [ComposerAttachment], draftText: String) async throws

    // MARK: Edit (MATRIX-252)

    /// The ID of the edit that a message action asked for, or nil. The
    /// composer watches it.
    var pendingEditId: String? { get }
    /// Returns the edit that a message action asked for, and clears it.
    func takePendingEdit() -> ComposerEditRequest?
    /// Puts the reply target aside while an edit runs, as the Mac composer
    /// does: Send never sends an edit with a reply bar on screen.
    func suspendReply()
    /// Ends the reply pause. `restores` puts the reply from before the edit
    /// back. False drops it, because a new reply took its place.
    func resumeReply(restores: Bool)
    /// Sends the edit through the shared `LiveTimeline.edit(_:with:)`.
    func saveEdit(_ request: ComposerEditRequest, content: ComposerEditContent) async throws

    // MARK: Draft (MATRIX-253)

    /// Whether a saved reply or edit can be found now: the live target
    /// needs the SDK timeline.
    var canRestoreDraftEvents: Bool { get }
    /// Reads the saved draft.
    func loadDraft() async -> ComposerDraftLoad
    /// Finds the message of a saved reply or edit, and changes nothing
    /// until the match is committed. Nil when it is not found, or for an
    /// edit, when it cannot be edited.
    func findDraftEvent(_ kind: ComposerDraftKind) async -> ComposerDraftEventMatch?
    /// Writes `content` as the draft, or clears the draft when the content
    /// is empty.
    ///
    /// - Returns: false when nothing was written: an edit of a local echo,
    ///   or an error.
    func saveDraft(_ content: ComposerDraftContent) async -> Bool
    /// A loaded draft put text in the field. That is no typing, so no
    /// typing notice goes.
    func draftDidRestore(hasContent: Bool) async
}

/// A target with no media send: the DEBUG fixture.
struct ComposerMediaUnsupportedError: Error {}

/// The defaults for a target with no edits and no media: the DEBUG fixture.
extension ComposerTarget {
    func textDidChange(isEmpty: Bool) async {
        guard !isEmpty else { return }
        await noteTyping()
    }

    func contentDidChange(isTextEmpty: Bool, hasAttachments _: Bool) async {
        await textDidChange(isEmpty: isTextEmpty)
    }

    func sendMedia(_: [ComposerAttachment], draftText _: String) async throws {
        throw ComposerMediaUnsupportedError()
    }

    var pendingEditId: String? { nil }

    func takePendingEdit() -> ComposerEditRequest? {
        nil
    }

    func suspendReply() {}

    func resumeReply(restores _: Bool) {}

    func saveEdit(_: ComposerEditRequest, content _: ComposerEditContent) async throws {}

    var canRestoreDraftEvents: Bool { true }

    func loadDraft() async -> ComposerDraftLoad {
        .empty
    }

    func findDraftEvent(_: ComposerDraftKind) async -> ComposerDraftEventMatch? {
        nil
    }

    func saveDraft(_: ComposerDraftContent) async -> Bool {
        true
    }

    func draftDidRestore(hasContent _: Bool) async {}
}

/// The composer's text and send state (MATRIX-86), its edit mode
/// (MATRIX-252), and its saved draft (MATRIX-253, `ComposerModel+Draft`).
@MainActor @Observable
final class ComposerModel {
    var text = ""
    private(set) var isSending = false
    /// The edit in progress, or nil. The draft load sets it for a saved edit.
    var edit: ComposerEditState?
    /// MATRIX-179: the Apple Music links of the message that waits for the
    /// Songlink prompt, or nil when no prompt is open.
    private(set) var musicLinkOffer: OutboundMusicLinks?
    /// MATRIX-285: the pending attachments, the list the Mac composer uses.
    /// Edit mode keeps them for later, out of sight, as on the Mac.
    let attachments = ComposerAttachmentList()
    /// The imports that run now: a photo, a file, or a pasted item that is
    /// still copied. Send waits for them, so no picked item is left out.
    private(set) var pendingImports = 0

    // MARK: Draft state (MATRIX-253)

    /// Where the draft load is. No save runs before it is `.loaded`.
    var draftPhase: ComposerDraftPhase = .notLoaded
    /// What the store holds, as far as this composer knows: a save that
    /// would write the same content is skipped. Nil after a failed read,
    /// when it is not known: then no empty draft is written, so the failure
    /// clears nothing.
    @ObservationIgnored var savedDraft: ComposerDraftContent?
    /// The text that a draft load put in the field, until the content hook
    /// sees it (`takeRestoredText()`).
    @ObservationIgnored var restoredText: String?
    /// The last save in the queue: the saves run one after the other.
    @ObservationIgnored var draftSave: Task<Void, Never>?

    var canSend: Bool {
        if let edit {
            return ComposerRules.canSaveEdit(kind: edit.request.kind, text: text, isSending: isSending)
        }
        return ComposerRules.canSend(
            text: text,
            hasAttachments: !attachments.isEmpty,
            isSending: isSending || pendingImports > 0
        )
    }

    /// Whether the attach button and the attachment chips show: not in edit
    /// mode, as on the Mac.
    var canAttach: Bool {
        edit == nil
    }

    /// Sends the text through `target`, or saves the edit in edit mode.
    ///
    /// The field clears at once, so the next message can start while this one
    /// is enqueued. When the enqueue fails, nothing reached the send queue, so
    /// no local echo carries a retry: the text comes back unless the user has
    /// typed something new, and the reply target stays.
    func send(to target: ComposerTarget) async {
        if let edit {
            await saveEdit(edit, to: target)
            return
        }
        if !attachments.isEmpty {
            await sendMedia(to: target)
            return
        }
        guard !isSending, let body = ComposerRules.outgoingBody(text) else { return }
        // MATRIX-179: a message with an Apple Music song or album link waits
        // for the Songlink prompt. Any other message sends at once.
        if let offer = OutboundMusicLinks(draftText: text) {
            musicLinkOffer = offer
            return
        }
        await enqueue(body, to: target)
    }

    /// The Songlink prompt's choice for `offer` (MATRIX-179). A text that
    /// changed while the prompt was open sends nothing.
    func chooseMusicLinkSend(_ choice: MusicLinkSendChoice, for offer: OutboundMusicLinks, to target: ComposerTarget) async {
        musicLinkOffer = nil
        guard text == offer.draftText,
              let outgoing = offer.outgoingText(for: choice),
              let body = ComposerRules.outgoingBody(outgoing)
        else { return }
        await enqueue(body, to: target)
    }

    /// Closes the Songlink prompt with no send: a tap outside the dialog.
    func dismissMusicLinkOffer() {
        musicLinkOffer = nil
    }

    /// Enqueues `body` and clears the field. A refused enqueue puts the text
    /// back.
    private func enqueue(_ body: String, to target: ComposerTarget) async {
        guard !isSending else { return }
        let draft = text
        isSending = true
        text = ""
        defer { isSending = false }
        do {
            try await target.send(body: body)
            target.cancelReply()
        } catch {
            Logger.composerIOS.error("failed to enqueue message: \(error)")
            if text.isEmpty {
                text = draft
            }
            return
        }
        // MATRIX-253: the sent text is no draft now. After `cancelReply()`,
        // so no empty reply draft is written.
        await saveDraft(to: target)
    }

    // MARK: - Media (MATRIX-285)

    /// Adds the files that `load` copies (`ComposerAttachmentImport`). The
    /// send button stays off until the copy ends.
    func importAttachments(_ load: () async -> [URL]) async {
        pendingImports += 1
        defer { pendingImports -= 1 }
        let urls = await load()
        attachments.add(fileURLs: urls)
    }

    /// Sends the attachments with the text as the caption, as the Mac
    /// composer does: one attachment by its type, two or more as a gallery.
    ///
    /// The send waits for the measurements, so the chips and the text stay
    /// until the send starts. When it never starts, they stay, so nothing is
    /// lost. Once it starts, the send queue owns it: the local echo shows the
    /// upload, and a failure shows on the echo with retry and discard.
    private func sendMedia(to target: ComposerTarget) async {
        guard !isSending else { return }
        isSending = true
        defer { isSending = false }
        let measured = await attachments.measuredAttachments()
        let draft = text
        do {
            try await target.sendMedia(measured, draftText: draft)
        } catch {
            Logger.composerIOS.error("failed to start media send: \(error)")
            return
        }
        // Only what went out: a chip added during the measurement stays.
        for attachment in measured {
            attachments.remove(attachment.id)
        }
        if text == draft {
            text = ""
        }
        target.cancelReply()
        await saveDraft(to: target)
    }

    // MARK: - Edit mode (MATRIX-252)

    /// Starts the edit that a message action asked for, if there is one. The
    /// field holds the original text. The reply and the text from before
    /// wait until the edit ends. A second edit keeps the text and the reply
    /// from before the first one, as on the Mac.
    ///
    /// - Returns: true if an edit started.
    @discardableResult
    func beginPendingEdit(from target: ComposerTarget) -> Bool {
        guard let request = target.takePendingEdit() else { return false }
        if edit == nil {
            target.suspendReply()
        }
        edit = ComposerEditState(request: request, previousText: edit?.previousText ?? text)
        text = request.originalDraftText
        return true
    }

    /// Leaves edit mode and puts back the text and the reply from before the
    /// edit. The cancel button and a finished save both end here.
    func endEdit(target: ComposerTarget) {
        guard let edit else { return }
        self.edit = nil
        text = edit.previousText
        target.resumeReply(restores: true)
    }

    /// A Reply chosen in edit mode ends the edit and keeps the new reply, as
    /// on the Mac.
    func leaveEditForReply(target: ComposerTarget) {
        guard let edit, target.reply != nil else { return }
        self.edit = nil
        text = edit.previousText
        target.resumeReply(restores: false)
    }

    /// Send in edit mode. `ComposerEdit.saveDecision` decides, as on the
    /// Mac. On a failure the composer stays in edit mode, so nothing is lost.
    private func saveEdit(_ edit: ComposerEditState, to target: ComposerTarget) async {
        guard !isSending else { return }
        let decision = ComposerEdit.saveDecision(
            kind: edit.request.kind,
            originalDraftText: edit.request.originalDraftText,
            draftText: text
        )
        switch decision {
        case .keepEditing:
            return
        case .finishWithoutSending:
            endEdit(target: target)
        case let .send(content):
            isSending = true
            defer { isSending = false }
            do {
                try await target.saveEdit(edit.request, content: content)
            } catch {
                Logger.composerIOS.error("failed to edit message: \(error)")
                return
            }
            // The user can start another edit while the call runs.
            guard self.edit == edit else { return }
            endEdit(target: target)
            await saveDraft(to: target)
        }
    }
}

extension Logger {
    static let composerIOS = Logger(subsystem: "io.davlin.matrixclient.ios", category: "composer")
}
