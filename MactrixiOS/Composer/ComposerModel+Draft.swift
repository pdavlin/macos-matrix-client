import Foundation
import SwiftUI

/// What a saved draft replies to or edits (MATRIX-253), with no SDK types:
/// the SDK's `ComposerDraftType`.
enum ComposerDraftKind: Equatable {
    case newMessage
    /// A reply to the message with this event or transaction ID.
    case reply(id: String)
    /// An edit of the message with this ID.
    case edit(id: String)
}

/// The draft that the composer's state makes (MATRIX-253).
struct ComposerDraftContent: Equatable {
    let text: String
    let kind: ComposerDraftKind
    /// While the composer edits, the text from before the edit. The merged
    /// chat's draft in memory keeps that text (`MergedComposerDrafts`).
    var textBeforeEdit: String?

    /// An empty composer with no reply and no edit: the draft is cleared, as
    /// on the Mac.
    var isEmpty: Bool {
        text.isEmpty && kind == .newMessage
    }
}

/// The answer of a draft read (`ComposerTarget.loadDraft()`).
enum ComposerDraftLoad: Equatable {
    /// The store holds no draft.
    case empty
    case draft(text: String, kind: ComposerDraftKind)
    /// The read failed, so what the store holds is not known.
    case failed
}

/// The message of a saved reply or edit, found but not yet in effect
/// (`ComposerTarget.findDraftEvent(_:)`). The composer commits it only if
/// the user changed nothing while the target looked for it.
struct ComposerDraftEventMatch {
    /// The edit to start, or nil for a reply.
    let edit: ComposerEditRequest?
    /// Puts the reply, or the target's side of the edit, in effect.
    let commit: @MainActor () -> Void
}

/// Where the composer's draft load is (MATRIX-253).
enum ComposerDraftPhase: Equatable {
    case notLoaded
    /// A read or a restore runs.
    case loading
    /// The saved text is in the field. The reply or the edit waits for
    /// `ComposerTarget.canRestoreDraftEvents`.
    case waitingForEvent(ComposerDraftKind, savedText: String)
    case loaded
}

/// The composer draft on iOS (MATRIX-253), with the rules of the Mac
/// (`ChatInputView+Draft`):
///
/// - The draft loads once, before any save. A save before the load ends
///   does nothing, so a load never loses a draft.
/// - A loaded draft goes only into a composer with no text and no edit.
///   When the user started first, the user's state wins, and the next save
///   writes it. A reply that the user chose first ("Reply in Thread" with a
///   quote) stays, and the saved text comes back with it as plain text, as
///   on the Mac: the saved reply or edit does not come back.
/// - A saved reply or edit comes back only if the field still holds the
///   saved text and the user chose no reply or edit while the target looked
///   for its message. Else the user's state stays, as when the message is
///   not found.
/// - A failed read leaves the store unknown: no empty draft is written
///   until a draft with content is saved, so the failure clears nothing.
/// - An empty composer with no reply and no edit clears the draft. A reply
///   saves as a reply, an edit as an edit, else a new message. A reply or an
///   edit whose event is not found keeps the text only.
/// - The composer saves after a pause in typing, when it leaves the screen,
///   when the app goes to the background, and after a send.
/// - The saves run one after the other, and each reads the state when it
///   runs. A save of the content the store already holds is skipped.
extension ComposerModel {
    /// The pause in typing after which the draft saves.
    static let draftSavePause: Duration = .seconds(1)

    /// Whether a change of the scene phase to `phase` saves the draft: the
    /// app goes to the background, where the system can end it.
    static func savesDraft(entering phase: ScenePhase) -> Bool {
        phase == .background
    }

    /// Whether the draft load has ended, so saves can run.
    var isDraftLoaded: Bool {
        draftPhase == .loaded
    }

    /// The draft that the composer's state makes now.
    func draftContent(reply: ComposerReply?) -> ComposerDraftContent {
        let kind: ComposerDraftKind = if let edit {
            .edit(id: edit.request.id)
        } else if let reply {
            .reply(id: reply.id)
        } else {
            .newMessage
        }
        return ComposerDraftContent(text: text, kind: kind, textBeforeEdit: edit?.previousText)
    }

    /// Reads the saved draft one time and puts it in the field.
    func loadDraft(from target: ComposerTarget) async {
        guard draftPhase == .notLoaded else { return }
        draftPhase = .loading
        let (savedText, kind): (String, ComposerDraftKind)
        switch await target.loadDraft() {
        case .failed:
            savedDraft = nil
            draftPhase = .loaded
            return
        case .empty:
            savedDraft = ComposerDraftContent(text: "", kind: .newMessage)
            draftPhase = .loaded
            return
        case let .draft(text, draftKind):
            (savedText, kind) = (text, draftKind)
        }
        // What the store holds. A state that differs is written at the next
        // save.
        savedDraft = ComposerDraftContent(text: savedText, kind: kind)
        // The user typed or started an edit first.
        guard text.isEmpty, edit == nil else {
            draftPhase = .loaded
            return
        }
        text = savedText
        restoredText = savedText
        // A reply the user chose first stays, with the saved text only.
        if kind == .newMessage || target.reply != nil {
            draftPhase = .loaded
            return
        }
        draftPhase = .waitingForEvent(kind, savedText: savedText)
        await restoreDraftEvent(on: target)
    }

    /// Restores the saved reply or edit when the target can find its event.
    /// The composer calls it again when `canRestoreDraftEvents` changes.
    func restoreDraftEvent(on target: ComposerTarget) async {
        guard case let .waitingForEvent(kind, savedText) = draftPhase, target.canRestoreDraftEvents else { return }
        draftPhase = .loading
        defer { draftPhase = .loaded }
        // The user changed the text, or chose a reply or an edit.
        let isUnchanged = { self.text == savedText && self.edit == nil && target.reply == nil }
        guard isUnchanged(), let match = await target.findDraftEvent(kind), isUnchanged() else { return }
        match.commit()
        if let request = match.edit {
            // As the Mac `restoreEdit`: the draft text stays in the field,
            // and no text from before the edit comes back after it.
            edit = ComposerEditState(request: request, previousText: "")
        }
    }

    /// Whether the field's text is the text a draft load put there, which
    /// is no typing. Each restore answers true one time.
    func takeRestoredText() -> Bool {
        defer { restoredText = nil }
        return restoredText != nil && restoredText == text
    }

    /// Saves the draft after `pause`. A change in the pause cancels the
    /// task, so only the last change saves.
    func saveDraftAfterPause(to target: ComposerTarget, pause: Duration = draftSavePause) async {
        do {
            try await Task.sleep(for: pause)
        } catch {
            return
        }
        await saveDraft(to: target)
    }

    /// Saves the draft now, after the saves before it. The save goes on when
    /// the caller's task is cancelled.
    func saveDraft(to target: ComposerTarget) async {
        let previous = draftSave
        let save = Task {
            await previous?.value
            await self.writeDraft(to: target)
        }
        draftSave = save
        await save.value
    }

    private func writeDraft(to target: ComposerTarget) async {
        guard isDraftLoaded else { return }
        let content = draftContent(reply: target.reply)
        guard content != savedDraft else { return }
        // After a failed read, a clear could remove a draft the user has
        // not seen.
        guard savedDraft != nil || !content.isEmpty else { return }
        if await target.saveDraft(content) {
            savedDraft = content
        }
    }
}
