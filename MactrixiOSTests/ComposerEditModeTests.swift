@testable import MactrixiOS
import Models
import XCTest

/// MATRIX-252: the iOS composer's edit mode. The rules are the Mac's
/// (`ComposerEdit`, `ChatInputView` edit mode): the field takes the original
/// text, the reply waits, a cancel puts both back, and Send saves through
/// the target.
@MainActor
final class ComposerEditModeTests: XCTestCase {
    private struct Refused: Error {}

    /// A target that hands out one pending edit and records the saves.
    private final class EditTarget: ComposerTarget {
        var reply: ComposerReply?
        var pendingEdit: ComposerEditRequest?
        var suspendedReply: ComposerReply?
        var saved: [(id: String, content: ComposerEditContent)] = []
        var sent: [String] = []
        var refusesSave = false

        func cancelReply() {
            reply = nil
        }

        func send(body: String) async throws {
            sent.append(body)
        }

        func noteTyping() async {}

        var pendingEditId: String? { pendingEdit?.id }

        func takePendingEdit() -> ComposerEditRequest? {
            defer { pendingEdit = nil }
            return pendingEdit
        }

        func suspendReply() {
            suspendedReply = reply
            reply = nil
        }

        func resumeReply(restores: Bool) {
            if restores {
                reply = suspendedReply
            }
            suspendedReply = nil
        }

        func saveEdit(_ request: ComposerEditRequest, content: ComposerEditContent) async throws {
            if refusesSave { throw Refused() }
            saved.append((request.id, content))
        }
    }

    private let replyTarget = ComposerReply(id: "$reply", senderName: "Ada", preview: "Lunch?")
    private let message = ComposerEditRequest(id: "$own", kind: .message, originalDraftText: "See you at 5")
    private let caption = ComposerEditRequest(id: "$photo", kind: .caption, originalDraftText: "The view")

    private func editing(_ request: ComposerEditRequest, draft: String = "", reply: ComposerReply? = nil) -> (ComposerModel, EditTarget) {
        let target = EditTarget()
        target.reply = reply
        target.pendingEdit = request
        let model = ComposerModel()
        model.text = draft
        XCTAssertTrue(model.beginPendingEdit(from: target))
        return (model, target)
    }

    func testNoPendingEditStartsNothing() {
        let model = ComposerModel()
        model.text = "draft"

        XCTAssertFalse(model.beginPendingEdit(from: EditTarget()))
        XCTAssertNil(model.edit)
        XCTAssertEqual(model.text, "draft")
    }

    func testEditTakesTheOriginalTextAndPutsTheReplyAside() {
        let (model, target) = editing(message, draft: "half a thought", reply: replyTarget)

        XCTAssertEqual(model.text, "See you at 5")
        XCTAssertEqual(model.edit?.previousText, "half a thought")
        XCTAssertEqual(model.edit?.previewText, "See you at 5")
        XCTAssertNil(target.reply)
        XCTAssertNil(target.pendingEdit)
    }

    func testCancelPutsBackTheDraftAndTheReply() {
        let (model, target) = editing(message, draft: "half a thought", reply: replyTarget)
        model.text = "See you at 6"

        model.endEdit(target: target)

        XCTAssertNil(model.edit)
        XCTAssertEqual(model.text, "half a thought")
        XCTAssertEqual(target.reply, replyTarget)
    }

    func testSendSavesTheEditAndEndsEditMode() async {
        let (model, target) = editing(message, draft: "half a thought", reply: replyTarget)
        model.text = "See you at 6"

        await model.send(to: target)

        XCTAssertEqual(target.saved.map(\.id), ["$own"])
        XCTAssertEqual(target.saved.first?.content, .message(MentionMarkdown.outgoingMessage(fromDraftText: "See you at 6")))
        XCTAssertTrue(target.sent.isEmpty)
        XCTAssertNil(model.edit)
        XCTAssertEqual(model.text, "half a thought")
        XCTAssertEqual(target.reply, replyTarget)
        XCTAssertFalse(model.isSending)
    }

    func testUnchangedTextEndsWithoutSaving() async {
        let (model, target) = editing(message)

        await model.send(to: target)

        XCTAssertTrue(target.saved.isEmpty)
        XCTAssertNil(model.edit)
    }

    func testBlankMessageCannotBeSaved() async {
        let (model, target) = editing(message)
        model.text = "  \n"

        XCTAssertFalse(model.canSend)
        await model.send(to: target)

        XCTAssertTrue(target.saved.isEmpty)
        XCTAssertEqual(model.edit?.request, message)
    }

    func testBlankCaptionRemovesTheCaption() async {
        let (model, target) = editing(caption)
        model.text = ""

        XCTAssertTrue(model.canSend)
        await model.send(to: target)

        XCTAssertEqual(target.saved.first?.content, .caption(text: nil, mentionedUserIds: []))
        XCTAssertNil(model.edit)
    }

    func testRefusedSaveStaysInEditMode() async {
        let (model, target) = editing(message)
        target.refusesSave = true
        model.text = "See you at 6"

        await model.send(to: target)

        XCTAssertEqual(model.edit?.request, message)
        XCTAssertEqual(model.text, "See you at 6")
        XCTAssertFalse(model.isSending)
    }

    func testReplyInEditModeEndsTheEditAndKeepsTheNewReply() {
        let earlier = ComposerReply(id: "$earlier", senderName: "Bo", preview: "Hi")
        let (model, target) = editing(message, draft: "half a thought", reply: earlier)
        target.reply = replyTarget

        model.leaveEditForReply(target: target)

        XCTAssertNil(model.edit)
        XCTAssertEqual(model.text, "half a thought")
        XCTAssertEqual(target.reply, replyTarget)
        XCTAssertNil(target.suspendedReply)
    }

    func testReplyClearedByTheEditDoesNotEndTheEdit() {
        let (model, target) = editing(message, reply: replyTarget)

        model.leaveEditForReply(target: target)

        XCTAssertEqual(model.edit?.request, message)
    }

    func testSecondEditKeepsTheDraftAndReplyFromBeforeTheFirst() {
        let (model, target) = editing(message, draft: "half a thought", reply: replyTarget)
        target.pendingEdit = caption

        XCTAssertTrue(model.beginPendingEdit(from: target))
        XCTAssertEqual(model.text, "The view")
        XCTAssertEqual(model.edit?.previousText, "half a thought")

        model.endEdit(target: target)
        XCTAssertEqual(model.text, "half a thought")
        XCTAssertEqual(target.reply, replyTarget)
    }

    func testSaveRuleOfTheSendButton() {
        XCTAssertTrue(ComposerRules.canSaveEdit(kind: .message, text: "hi", isSending: false))
        XCTAssertFalse(ComposerRules.canSaveEdit(kind: .message, text: " ", isSending: false))
        XCTAssertTrue(ComposerRules.canSaveEdit(kind: .caption, text: "", isSending: false))
        XCTAssertFalse(ComposerRules.canSaveEdit(kind: .caption, text: "hi", isSending: true))
    }
}
