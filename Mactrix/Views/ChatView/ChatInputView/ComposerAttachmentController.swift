import AppKit
import Core
import Models
import UniformTypeIdentifiers

/// The Mac side of the pending attachments of one composer (MATRIX-106):
/// the pasteboard and the open panel.
///
/// This type is glue only. The list and the measurements live in the shared
/// `Core.ComposerAttachmentList` (MATRIX-285: the iOS composer uses it too),
/// the rules in `Models` (`MediaSendKind`, `ComposerPasteDecision`,
/// `PastedImage`, `MediaSendPlan`), and the SDK send in
/// `Core.LiveTimeline.sendMedia(_:on:)`.
///
/// Attachments come in three ways: the paperclip button
/// (`presentOpenPanel()`), paste, and drop (`takeContent(of:)`, which the
/// text view calls).
@MainActor
final class ComposerAttachmentController {
    /// The shared list. It is observable, so the views that read
    /// `attachments` redraw when it changes.
    let list = ComposerAttachmentList()

    /// The pending attachments, in send order. `ChatInputView` draws the
    /// chips from this.
    var attachments: [ComposerAttachment] {
        list.attachments
    }

    var isEmpty: Bool {
        list.isEmpty
    }

    // MARK: - Add

    /// Adds files on disk (`ComposerAttachmentList.add(fileURLs:)`).
    func add(fileURLs urls: [URL]) {
        list.add(fileURLs: urls)
    }

    /// Adds pasted or dropped image bytes
    /// (`ComposerAttachmentList.add(imageData:contentType:)`).
    func add(imageData data: Data, contentType: UTType) {
        list.add(imageData: data, contentType: contentType)
    }

    /// Adds the files or the image on a pasteboard, if the paste rule says
    /// to (`ComposerPasteDecision`).
    ///
    /// - Parameter pasteboard: the general pasteboard for a paste, or the
    ///   dragging pasteboard for a drop.
    /// - Returns: true if it took the content. False means the text view
    ///   handles it as text.
    func takeContent(of pasteboard: NSPasteboard) -> Bool {
        let content = Self.pasteboardContent(pasteboard)
        switch content.decision {
        case .text:
            return false
        case .attachFiles:
            add(fileURLs: content.fileURLs)
            return true
        case .attachImage:
            guard
                let imageType = content.imageType,
                let data = pasteboard.data(forType: NSPasteboard.PasteboardType(imageType.identifier))
            else { return false }
            add(imageData: data, contentType: imageType)
            return true
        }
    }

    /// Whether a drag holds files or an image the composer takes.
    ///
    /// - Parameter pasteboard: the dragging pasteboard.
    func acceptsDrop(of pasteboard: NSPasteboard) -> Bool {
        Self.pasteboardContent(pasteboard).decision != .text
    }

    /// Opens the file picker (multiple selection) and adds the picked files.
    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.prompt = String(localized: "Attach", comment: "The open panel button that adds the picked files to the composer")
        let handler: (NSApplication.ModalResponse) -> Void = { [weak self, weak panel] response in
            guard response == .OK, let urls = panel?.urls else { return }
            self?.add(fileURLs: urls)
        }
        if let window = NSApp.keyWindow {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            panel.begin(completionHandler: handler)
        }
    }

    // MARK: - Remove and send

    func remove(_ id: ComposerAttachment.ID) {
        list.remove(id)
    }

    /// Removes the newest attachment (Esc in the text field).
    func removeLast() -> Bool {
        list.removeLast()
    }

    func clear() {
        list.clear()
    }

    func measuredAttachments() async -> [ComposerAttachment] {
        await list.measuredAttachments()
    }

    // MARK: - Private

    /// What a pasteboard holds, and the paste rule for it.
    private struct PasteboardContent {
        let decision: ComposerPasteDecision
        let fileURLs: [URL]
        let imageType: UTType?
    }

    private static func pasteboardContent(_ pasteboard: NSPasteboard) -> PasteboardContent {
        let types = pasteboard.types ?? []
        let fileURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] ?? []
        let imageType = PastedImage.preferredType(from: types.compactMap { UTType($0.rawValue) })
        let hasText = types.contains(.string) || types.contains(.rtf) || types.contains(.rtfd) || types.contains(.html)
        let decision = ComposerPasteDecision.decide(
            hasDraftText: types.contains(DynamicTextView.draftTextPasteboardType),
            fileURLCount: fileURLs.count,
            hasImageData: imageType != nil,
            hasText: hasText
        )
        return PasteboardContent(decision: decision, fileURLs: fileURLs, imageType: imageType)
    }
}
