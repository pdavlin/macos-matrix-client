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
    /// No draft, or the read failed.
    case empty
    case draft(text: String, kind: ComposerDraftKind)
}

/// Where the composer's draft load is (MATRIX-253).
enum ComposerDraftPhase: Equatable {
    case notLoaded
    /// A read or a restore runs.
    case loading
    /// The text is in the field. The reply or the edit waits for
    /// `ComposerTarget.canRestoreDraftEvents`.
    case waitingForEvent(ComposerDraftKind)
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
///   quote) stays, and the saved text comes back with it, as on the Mac. A
///   saved edit does not come back over that reply: the text stays out.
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
        let load = await target.loadDraft()
        guard case let .draft(savedText, kind) = load else {
            savedDraft = ComposerDraftContent(text: "", kind: .newMessage)
            draftPhase = .loaded
            return
        }
        // The user typed or started an edit first.
        guard text.isEmpty, edit == nil else {
            draftPhase = .loaded
            return
        }
        if target.reply != nil {
            // The user chose a reply first: it stays, with the saved text.
            // The store holds another state, so the next save writes it.
            if case .edit = kind {
                draftPhase = .loaded
                return
            }
            text = savedText
            restoredText = savedText
            draftPhase = .loaded
            return
        }
        text = savedText
        restoredText = savedText
        savedDraft = ComposerDraftContent(text: savedText, kind: kind)
        if kind == .newMessage {
            draftPhase = .loaded
            return
        }
        draftPhase = .waitingForEvent(kind)
        await restoreDraftEvent(on: target)
    }

    /// Restores the saved reply or edit when the target can find its event.
    /// The composer calls it again when `canRestoreDraftEvents` changes.
    func restoreDraftEvent(on target: ComposerTarget) async {
        guard case let .waitingForEvent(kind) = draftPhase, target.canRestoreDraftEvents else { return }
        draftPhase = .loading
        switch kind {
        case .newMessage:
            break
        case let .reply(id):
            if edit == nil, target.reply == nil {
                await target.restoreReply(id: id)
            }
        case let .edit(id):
            // As the Mac `restoreEdit`: the draft text stays in the field,
            // and no text from before the edit comes back after it.
            if edit == nil, let request = await target.restoreEdit(id: id), edit == nil {
                edit = ComposerEditState(request: request, previousText: "")
            }
        }
        draftPhase = .loaded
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
        if await target.saveDraft(content) {
            savedDraft = content
        }
    }
}
