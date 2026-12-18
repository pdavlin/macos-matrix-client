@testable import MactrixiOS
import Models
import XCTest

/// MATRIX-253: what the user does while a saved reply or edit waits for its
/// message wins over the saved state, and a failed draft read clears
/// nothing.
@MainActor
final class ComposerDraftRaceTests: XCTestCase {
    private let ada = ComposerReply(id: "$question", senderName: "Ada", preview: "Lunch?")
    private let bo = ComposerReply(id: "$other", senderName: "Bo", preview: "Hi")
    private let savedEdit = ComposerEditRequest(id: "$mine", kind: .message, originalDraftText: "Original")
    private let userEdit = ComposerEditRequest(id: "$later", kind: .message, originalDraftText: "Later")

    private func content(_ text: String, _ kind: ComposerDraftKind = .newMessage) -> ComposerDraftContent {
        ComposerDraftContent(text: text, kind: kind)
    }

    /// A target with a saved edit of "$mine" that it can find.
    private func editDraftTarget() -> DraftTarget {
        let target = DraftTarget()
        target.load = .draft(text: "Fixed", kind: .edit(id: savedEdit.id))
        target.edits[savedEdit.id] = savedEdit
        return target
    }

    // MARK: - Changes while the timeline loads

    /// The user replaced the text before the SDK timeline came: the edit
    /// stays out, so the next Send is a new message and not an edit of M.
    func testTextTypedBeforeTheTimelineDropsTheSavedEdit() async {
        let target = editDraftTarget()
        target.canRestoreDraftEvents = false
        let model = ComposerModel()
        await model.loadDraft(from: target)

        model.text = "on my way"
        target.canRestoreDraftEvents = true
        await model.restoreDraftEvent(on: target)

        XCTAssertNil(model.edit)
        XCTAssertTrue(target.committedEdits.isEmpty)
        XCTAssertEqual(model.text, "on my way")
        XCTAssertTrue(model.isDraftLoaded)
        await model.saveDraft(to: target)
        XCTAssertEqual(target.saves, [content("on my way")])
    }

    // MARK: - Changes during the lookup

    func testTextTypedDuringTheLookupDropsTheSavedEdit() async {
        let target = editDraftTarget()
        let model = ComposerModel()
        target.duringFind = { model.text = "on my way" }

        await model.loadDraft(from: target)

        XCTAssertNil(model.edit)
        XCTAssertTrue(target.committedEdits.isEmpty)
        XCTAssertEqual(model.text, "on my way")
    }

    /// The edit the user started keeps its own target: the saved one is
    /// not committed over it.
    func testAnEditStartedDuringTheLookupWins() async {
        let target = editDraftTarget()
        let model = ComposerModel()
        target.duringFind = {
            target.pendingEdit = self.userEdit
            model.beginPendingEdit(from: target)
        }

        await model.loadDraft(from: target)

        XCTAssertEqual(model.edit?.request, userEdit)
        XCTAssertTrue(target.committedEdits.isEmpty)
    }

    func testAReplyChosenDuringTheLookupWinsOverASavedEdit() async {
        let target = editDraftTarget()
        let model = ComposerModel()
        target.duringFind = { target.reply = self.ada }

        await model.loadDraft(from: target)

        XCTAssertNil(model.edit)
        XCTAssertTrue(target.committedEdits.isEmpty)
        XCTAssertEqual(target.reply, ada)
        XCTAssertEqual(model.text, "Fixed")
    }

    func testAReplyChosenDuringTheLookupWinsOverASavedReply() async {
        let target = DraftTarget()
        target.load = .draft(text: "Yes", kind: .reply(id: bo.id))
        target.replies[bo.id] = bo
        let model = ComposerModel()
        target.duringFind = { target.reply = self.ada }

        await model.loadDraft(from: target)

        XCTAssertEqual(target.reply, ada)
        XCTAssertEqual(model.text, "Yes")
    }

    func testAnEditStartedDuringTheLookupWinsOverASavedReply() async {
        let target = DraftTarget()
        target.load = .draft(text: "Yes", kind: .reply(id: bo.id))
        target.replies[bo.id] = bo
        let model = ComposerModel()
        target.duringFind = {
            target.pendingEdit = self.userEdit
            model.beginPendingEdit(from: target)
        }

        await model.loadDraft(from: target)

        XCTAssertNil(target.reply)
        XCTAssertEqual(model.edit?.request, userEdit)
    }

    // MARK: - A failed read

    /// The store is not known: an empty composer and a send write no clear,
    /// and the first draft with content is saved.
    func testAFailedReadClearsNothing() async {
        let target = DraftTarget()
        target.load = .failed
        let model = ComposerModel()
        await model.loadDraft(from: target)
        XCTAssertTrue(model.isDraftLoaded)

        await model.saveDraft(to: target)
        model.text = "Quick note"
        await model.send(to: target)
        XCTAssertTrue(target.saves.isEmpty)

        model.text = "Draft"
        await model.saveDraft(to: target)
        model.text = ""
        await model.saveDraft(to: target)
        XCTAssertEqual(target.saves, [content("Draft"), content("")])
    }
}
