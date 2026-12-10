import Core
import ImageIO
@testable import MactrixiOS
import Models
import UIKit
import UniformTypeIdentifiers
import XCTest

/// MATRIX-285: media send from the iOS composer. The attachments, the
/// caption, the send button, the content hook of a merged chat, the reply
/// rule that text and media share, the paste rule, and the copies the
/// composer makes.
@MainActor
final class ComposerMediaTests: XCTestCase {
    private struct Refused: Error {}

    /// A target that records media sends and content changes.
    private final class MediaTarget: ComposerTarget {
        var reply: ComposerReply?
        var refuses = false
        var mediaSends: [(filenames: [String], draftText: String)] = []
        var typingNotices = 0

        func cancelReply() {
            reply = nil
        }

        func send(body _: String) async throws {}

        func noteTyping() async {
            typingNotices += 1
        }

        func sendMedia(_ attachments: [ComposerAttachment], draftText: String) async throws {
            if refuses { throw Refused() }
            mediaSends.append((attachments.map(\.filename), draftText))
        }
    }

    /// A target with the protocol's defaults: the DEBUG fixture.
    private final class PlainTarget: ComposerTarget {
        var reply: ComposerReply? { nil }
        func cancelReply() {}
        func send(body _: String) async throws {}
        func noteTyping() async {}
    }

    /// Removes `url` when the test ends.
    private func removeAfterTest(_ url: URL) {
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Writes a small file and returns its URL.
    private func writeFile(_ name: String, data: Data = Data("hello".utf8)) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)-\(name)")
        try data.write(to: url)
        removeAfterTest(url)
        return url
    }

    // MARK: - Send

    func testAttachmentAloneEnablesSend() throws {
        let model = ComposerModel()
        XCTAssertFalse(model.canSend)

        try model.attachments.add(fileURLs: [writeFile("notes.txt")])

        XCTAssertTrue(model.canSend)
        XCTAssertTrue(ComposerRules.canSend(text: "", hasAttachments: true, isSending: false))
        XCTAssertFalse(ComposerRules.canSend(text: "", hasAttachments: true, isSending: true))
    }

    func testMediaSendTakesTheTextAsCaptionThenClears() async throws {
        let target = MediaTarget()
        target.reply = ComposerReply(id: "$event", senderName: "Ada", preview: "Lunch?")
        let model = ComposerModel()
        let url = try writeFile("notes.txt")
        model.attachments.add(fileURLs: [url])
        model.text = "the notes"

        await model.send(to: target)

        XCTAssertEqual(target.mediaSends.count, 1)
        XCTAssertEqual(target.mediaSends.first?.filenames, [url.lastPathComponent])
        XCTAssertEqual(target.mediaSends.first?.draftText, "the notes")
        XCTAssertTrue(model.attachments.isEmpty)
        XCTAssertEqual(model.text, "")
        XCTAssertNil(target.reply)
        XCTAssertFalse(model.isSending)
    }

    /// A send that never started keeps the chips, the text, and the reply.
    func testRefusedMediaSendKeepsEverything() async throws {
        let target = MediaTarget()
        target.refuses = true
        target.reply = ComposerReply(id: "$event", senderName: "Ada", preview: "Lunch?")
        let model = ComposerModel()
        try model.attachments.add(fileURLs: [writeFile("a.txt"), writeFile("b.txt")])
        model.text = "two files"

        await model.send(to: target)

        XCTAssertEqual(model.attachments.attachments.count, 2)
        XCTAssertEqual(model.text, "two files")
        XCTAssertNotNil(target.reply)
    }

    func testFixtureTargetRefusesMedia() async throws {
        let model = ComposerModel()
        try model.attachments.add(fileURLs: [writeFile("a.txt")])

        await model.send(to: PlainTarget())

        XCTAssertEqual(model.attachments.attachments.count, 1)
    }

    /// A target whose message action asked for an edit.
    private final class EditingTarget: ComposerTarget {
        var reply: ComposerReply? { nil }
        func cancelReply() {}
        func send(body _: String) async throws {}
        func noteTyping() async {}
        var pendingEditId: String? { "$edit" }
        func takePendingEdit() -> ComposerEditRequest? {
            ComposerEditRequest(id: "$edit", kind: .message, originalDraftText: "old text")
        }
    }

    /// Edit mode hides the attach button and the chips, and keeps the
    /// attachments for later, as on the Mac.
    func testEditModeKeepsAttachmentsOutOfSight() throws {
        let model = ComposerModel()
        try model.attachments.add(fileURLs: [writeFile("a.txt")])
        XCTAssertTrue(model.canAttach)

        XCTAssertTrue(model.beginPendingEdit(from: EditingTarget()))

        XCTAssertFalse(model.canAttach)
        XCTAssertEqual(model.attachments.attachments.count, 1)
    }

    // MARK: - Content hook

    /// Attachments alone send no typing notice: only text is typing.
    func testAttachmentsAloneAreNoTyping() async {
        let target = MediaTarget()

        await target.contentDidChange(isTextEmpty: true, hasAttachments: true)
        XCTAssertEqual(target.typingNotices, 0)
        await target.contentDidChange(isTextEmpty: false, hasAttachments: true)
        XCTAssertEqual(target.typingNotices, 1)
    }

    // MARK: - Merged chat routing

    private final class Member {}

    /// Text and media share the rule: the reply goes only through the member
    /// that holds it, and media goes to the target the "To:" chip shows.
    func testMergedReplyGoesOnlyThroughItsMember() {
        let chipTarget = Member()
        let other = Member()

        XCTAssertEqual(MergedComposerTarget.reply("$reply", heldBy: chipTarget, sendingThrough: chipTarget), "$reply")
        XCTAssertNil(MergedComposerTarget.reply("$reply", heldBy: other, sendingThrough: chipTarget))
        XCTAssertNil(MergedComposerTarget.reply("$reply", heldBy: nil as Member?, sendingThrough: chipTarget))
        XCTAssertNil(MergedComposerTarget.reply(nil as String?, heldBy: chipTarget, sendingThrough: chipTarget))
    }

    // MARK: - Paste

    func testPastedImageAttaches() {
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        pasteboard.image = image

        let plan = ComposerFocusableTextView.pastePlan(of: pasteboard)

        XCTAssertEqual(plan.decision, .attachImage)
        XCTAssertEqual(plan.takes.count, 1)
    }

    func testPastedTextStaysText() {
        let pasteboard = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: pasteboard.name) }
        pasteboard.string = "hello"

        XCTAssertEqual(ComposerFocusableTextView.pastePlan(of: pasteboard).decision, .text)
    }

    // MARK: - Copies

    func testPickedFileIsCopiedAsItIs() throws {
        let source = try writeFile("scan.tiff", data: tiffData())

        let copy = try ComposerAttachmentImport.stage(copyOf: source, named: "scan.tiff", contentType: nil, converts: false)
        removeAfterTest(copy)

        XCTAssertEqual(copy.lastPathComponent, "scan.tiff")
        XCTAssertNotEqual(copy, source)
        XCTAssertEqual(try Data(contentsOf: copy), try Data(contentsOf: source))
    }

    /// A pasted, dropped, or picked photo converts when `ImageSendFormat`
    /// says so. TIFF stands in for HEIC, which the simulator may not encode.
    func testPhotoCopyConverts() throws {
        let source = try writeFile("scan.tiff", data: tiffData())

        let copy = try ComposerAttachmentImport.stage(copyOf: source, named: "scan.tiff", contentType: .tiff, converts: true)
        removeAfterTest(copy)

        XCTAssertEqual(copy.lastPathComponent, "scan.png")
        XCTAssertEqual(ComposerAttachment.file(at: copy, byteCount: nil).kind, .image)
    }

    private func tiffData() throws -> Data {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 8)).image { context in
            UIColor.blue.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        let cgImage = try XCTUnwrap(image.cgImage)
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.tiff.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cgImage, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
}
