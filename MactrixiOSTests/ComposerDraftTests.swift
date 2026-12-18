@testable import Core
@testable import MactrixiOS
import MatrixRustSDK
import Models
import SwiftUI
import XCTest

/// MATRIX-253: a composer target that answers a draft read and records the
/// draft calls.
@MainActor
final class DraftTarget: ComposerTarget {
    var reply: ComposerReply?
    var load = ComposerDraftLoad.empty
    var loads = 0
    var canRestoreDraftEvents = true
    var replies: [String: ComposerReply] = [:]
    var edits: [String: ComposerEditRequest] = [:]
    var pendingEdit: ComposerEditRequest?
    var saves: [ComposerDraftContent] = []
    var restoredContent: [Bool] = []

    func cancelReply() {
        reply = nil
    }

    func send(body _: String) async throws {}

    func noteTyping() async {}

    var pendingEditId: String? {
        pendingEdit?.id
    }

    func takePendingEdit() -> ComposerEditRequest? {
        defer { pendingEdit = nil }
        return pendingEdit
    }

    func loadDraft() async -> ComposerDraftLoad {
        loads += 1
        return load
    }

    /// Runs inside the lookup of a saved reply or edit: the user acts
    /// while the target waits for the SDK.
    var duringFind: @MainActor () -> Void = {}
    /// The edits whose target side was committed.
    var committedEdits: [String] = []

    func findDraftEvent(_ kind: ComposerDraftKind) async -> ComposerDraftEventMatch? {
        duringFind()
        switch kind {
        case .newMessage:
            return nil
        case let .reply(id):
            guard let found = replies[id] else { return nil }
            return ComposerDraftEventMatch(edit: nil) { self.reply = found }
        case let .edit(id):
            guard let found = edits[id] else { return nil }
            return ComposerDraftEventMatch(edit: found) { self.committedEdits.append(id) }
        }
    }

    func saveDraft(_ content: ComposerDraftContent) async -> Bool {
        saves.append(content)
        return true
    }

    func draftDidRestore(hasContent: Bool) async {
        restoredContent.append(hasContent)
    }
}

/// MATRIX-253: the iOS composer draft's rules in the model, over a
/// recording target.
@MainActor
final class ComposerDraftTests: XCTestCase {
    private let ada = ComposerReply(id: "$question", senderName: "Ada", preview: "Lunch?")
    private let editRequest = ComposerEditRequest(id: "$mine", kind: .message, originalDraftText: "Original")

    private func content(_ text: String, _ kind: ComposerDraftKind = .newMessage, before: String? = nil) -> ComposerDraftContent {
        ComposerDraftContent(text: text, kind: kind, textBeforeEdit: before)
    }

    // MARK: - Load

    func testNoSaveRunsBeforeTheLoad() async {
        let target = DraftTarget()
        let model = ComposerModel()
        model.text = "early"

        await model.saveDraft(to: target)

        XCTAssertTrue(target.saves.isEmpty)
        XCTAssertFalse(model.isDraftLoaded)
    }

    func testTheLoadPutsTheTextInTheFieldOneTime() async {
        let target = DraftTarget()
        target.load = .draft(text: "See you", kind: .newMessage)
        let model = ComposerModel()

        await model.loadDraft(from: target)
        model.text = ""
        await model.loadDraft(from: target)

        XCTAssertEqual(target.loads, 1)
        XCTAssertEqual(model.text, "")
        XCTAssertTrue(model.isDraftLoaded)
    }

    func testALoadedDraftIsNotSavedAgain() async {
        let target = DraftTarget()
        target.load = .draft(text: "See you", kind: .newMessage)
        let model = ComposerModel()

        await model.loadDraft(from: target)
        await model.saveDraft(to: target)

        XCTAssertEqual(model.text, "See you")
        XCTAssertTrue(target.saves.isEmpty)
    }

    /// The user typed first: the user's text stays, and the next save
    /// writes it.
    func testTheUsersTextWinsOverTheLoadedDraft() async {
        let target = DraftTarget()
        target.load = .draft(text: "Old", kind: .newMessage)
        let model = ComposerModel()
        model.text = "New"

        await model.loadDraft(from: target)
        await model.saveDraft(to: target)

        XCTAssertEqual(model.text, "New")
        XCTAssertEqual(target.saves, [content("New")])
    }

    /// "Reply in Thread" with a quote sets the reply before the load ends:
    /// the reply stays, the saved text comes back, and the next save writes
    /// the new reply.
    func testAReplyTheUserChoseKeepsTheSavedText() async {
        let other = ComposerReply(id: "$other", senderName: "Bo", preview: "Hi")
        for kind in [ComposerDraftKind.newMessage, .reply(id: other.id)] {
            let target = DraftTarget()
            target.load = .draft(text: "Old", kind: kind)
            target.replies[other.id] = other
            target.reply = ada
            let model = ComposerModel()

            await model.loadDraft(from: target)
            await model.saveDraft(to: target)

            XCTAssertEqual(model.text, "Old")
            XCTAssertEqual(target.reply, ada)
            XCTAssertTrue(model.isDraftLoaded)
            XCTAssertEqual(target.saves, [content("Old", .reply(id: ada.id))])
        }
    }

    /// As on the Mac: a saved edit's text comes back as plain text with a
    /// reply the user chose, and the edit does not.
    func testAReplyTheUserChoseGetsTheTextOfASavedEdit() async {
        let target = DraftTarget()
        target.load = .draft(text: "Fixed", kind: .edit(id: editRequest.id))
        target.edits[editRequest.id] = editRequest
        target.reply = ada
        let model = ComposerModel()

        await model.loadDraft(from: target)
        await model.saveDraft(to: target)

        XCTAssertEqual(model.text, "Fixed")
        XCTAssertNil(model.edit)
        XCTAssertTrue(target.committedEdits.isEmpty)
        XCTAssertEqual(target.reply, ada)
        XCTAssertEqual(target.saves, [content("Fixed", .reply(id: ada.id))])
    }

    func testTheLoadedTextIsNoTyping() async {
        let target = DraftTarget()
        target.load = .draft(text: "See you", kind: .newMessage)
        let model = ComposerModel()

        await model.loadDraft(from: target)

        XCTAssertTrue(model.takeRestoredText())
        XCTAssertFalse(model.takeRestoredText())
    }

    func testTypedTextIsTyping() async {
        let model = ComposerModel()
        await model.loadDraft(from: DraftTarget())
        model.text = "Hi"

        XCTAssertFalse(model.takeRestoredText())
    }

    // MARK: - Reply and edit

    /// A saved reply waits for the SDK timeline. The text shows at once, and
    /// no save runs before the reply is back.
    func testASavedReplyWaitsForItsEvent() async {
        let target = DraftTarget()
        target.load = .draft(text: "Yes", kind: .reply(id: ada.id))
        target.replies[ada.id] = ada
        target.canRestoreDraftEvents = false
        let model = ComposerModel()

        await model.loadDraft(from: target)
        XCTAssertEqual(model.text, "Yes")
        XCTAssertEqual(model.draftPhase, .waitingForEvent(.reply(id: ada.id), savedText: "Yes"))
        await model.saveDraft(to: target)
        XCTAssertTrue(target.saves.isEmpty)

        target.canRestoreDraftEvents = true
        await model.restoreDraftEvent(on: target)

        XCTAssertEqual(target.reply, ada)
        XCTAssertTrue(model.isDraftLoaded)
        await model.saveDraft(to: target)
        XCTAssertTrue(target.saves.isEmpty, "the restored reply draft is what the store holds")
    }

    func testAReplyThatIsNotFoundKeepsTheText() async {
        let target = DraftTarget()
        target.load = .draft(text: "Yes", kind: .reply(id: "$gone"))
        let model = ComposerModel()

        await model.loadDraft(from: target)
        await model.saveDraft(to: target)

        XCTAssertNil(target.reply)
        XCTAssertEqual(model.text, "Yes")
        XCTAssertEqual(target.saves, [content("Yes")])
    }

    /// As the Mac `restoreEdit`: the draft text stays, and the edit ends
    /// with an empty field.
    func testASavedEditComesBackWithTheDraftText() async {
        let target = DraftTarget()
        target.load = .draft(text: "Fixed", kind: .edit(id: editRequest.id))
        target.edits[editRequest.id] = editRequest
        let model = ComposerModel()

        await model.loadDraft(from: target)

        XCTAssertEqual(model.text, "Fixed")
        XCTAssertEqual(model.edit, ComposerEditState(request: editRequest, previousText: ""))
        XCTAssertEqual(target.committedEdits, [editRequest.id])
        model.endEdit(target: target)
        XCTAssertEqual(model.text, "")
    }

    func testAnEditThatIsNotFoundKeepsTheText() async {
        let target = DraftTarget()
        target.load = .draft(text: "Fixed", kind: .edit(id: "$gone"))
        let model = ComposerModel()

        await model.loadDraft(from: target)

        XCTAssertNil(model.edit)
        XCTAssertEqual(model.text, "Fixed")
    }

    // MARK: - Save

    func testAnEmptyComposerClearsTheDraft() async {
        let target = DraftTarget()
        target.load = .draft(text: "Old", kind: .newMessage)
        let model = ComposerModel()
        await model.loadDraft(from: target)

        model.text = ""
        await model.saveDraft(to: target)

        XCTAssertEqual(target.saves, [content("")])
        XCTAssertTrue(target.saves[0].isEmpty)
    }

    /// An empty reply is still a draft, as on the Mac.
    func testAReplySavesAsAReply() async {
        let target = DraftTarget()
        let model = ComposerModel()
        await model.loadDraft(from: target)

        target.reply = ada
        await model.saveDraft(to: target)

        XCTAssertEqual(target.saves, [content("", .reply(id: ada.id))])
        XCTAssertFalse(target.saves[0].isEmpty)
    }

    func testAnEditSavesAsAnEditWithTheTextFromBefore() async {
        let target = DraftTarget()
        let model = ComposerModel()
        await model.loadDraft(from: target)
        model.text = "Before"
        target.pendingEdit = editRequest
        model.beginPendingEdit(from: target)

        model.text = "Original, fixed"
        await model.saveDraft(to: target)

        XCTAssertEqual(target.saves, [content("Original, fixed", .edit(id: editRequest.id), before: "Before")])
    }

    func testTheSavesRunInOrderAndReadTheStateWhenTheyRun() async {
        let target = DraftTarget()
        let model = ComposerModel()
        await model.loadDraft(from: target)

        model.text = "One"
        async let first: Void = model.saveDraft(to: target)
        model.text = "Two"
        async let second: Void = model.saveDraft(to: target)
        _ = await (first, second)

        XCTAssertEqual(target.saves.last, content("Two"))
    }

    func testASendClearsTheDraftAfterTheReplyEnds() async {
        let target = DraftTarget()
        let model = ComposerModel()
        await model.loadDraft(from: target)
        target.reply = ada
        model.text = "On my way"
        await model.saveDraft(to: target)

        await model.send(to: target)

        XCTAssertEqual(target.saves.last, content(""))
        XCTAssertFalse(target.saves.contains(content("", .reply(id: ada.id))))
    }

    // MARK: - When the draft saves

    func testTheDraftSavesAfterAPauseInTyping() async {
        let target = DraftTarget()
        let model = ComposerModel()
        await model.loadDraft(from: target)
        model.text = "Hel"

        let typing = Task { await model.saveDraftAfterPause(to: target, pause: .seconds(10)) }
        typing.cancel()
        await typing.value
        XCTAssertTrue(target.saves.isEmpty, "a change in the pause saves nothing")

        model.text = "Hello"
        await model.saveDraftAfterPause(to: target, pause: .milliseconds(10))
        XCTAssertEqual(target.saves, [content("Hello")])
    }

    func testTheBackgroundSavesTheDraft() {
        XCTAssertTrue(ComposerModel.savesDraft(entering: .background))
        XCTAssertFalse(ComposerModel.savesDraft(entering: .active))
        XCTAssertFalse(ComposerModel.savesDraft(entering: .inactive))
    }
}
