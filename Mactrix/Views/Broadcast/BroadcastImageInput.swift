import AppKit
import Models
import OSLog
import SwiftUI
import UniformTypeIdentifiers
import Utils

// MATRIX-177: how the broadcast sheet gets its one image: the file picker,
// a paste, or a drop, with the chat composer's rules (MATRIX-106): the
// paste rule `ComposerPasteDecision`, the pasted-image names and the TIFF
// to PNG conversion of `PastedImage`, and the kinds of `MediaSendKind`.

/// What the broadcast sheet does with a file picker result, a paste, or a
/// drop.
@MainActor
enum BroadcastImageInput {
    /// Nothing to take. A paste goes on to the text field as text.
    case nothing
    /// The image to put in the draft. The notice, if any, says what was
    /// left out.
    case image(ComposerAttachment, notice: String?)
    /// Nothing taken, for the reason the notice gives.
    case rejected(notice: String)

    static let notAnImageNotice = "A broadcast sends a JPEG, PNG, GIF, or WebP image. Other files cannot be sent."
    static let oneImageNotice = "A broadcast sends one image. The first image was used."

    // MARK: - Files

    /// The image among file URLs: the first one that is an inline image.
    ///
    /// - Parameter urls: file URLs from the file picker, a paste, or a drop.
    static func take(fileURLs urls: [URL]) -> BroadcastImageInput {
        let files = urls.filter(\.isFileURL)
        guard !files.isEmpty else { return .nothing }
        for url in files {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            guard values?.isDirectory != true,
                  FileManager.default.isReadableFile(atPath: url.path(percentEncoded: false))
            else { continue }
            let attachment = ComposerAttachment.file(at: url, byteCount: values?.fileSize.map { UInt64($0) })
            guard attachment.kind == .image else { continue }
            return .image(attachment, notice: files.count > 1 ? oneImageNotice : nil)
        }
        return .rejected(notice: notAnImageNotice)
    }

    // MARK: - Image data

    /// Pasted or dropped image bytes. A TIFF becomes PNG first, as in the
    /// composer.
    static func take(imageData data: Data, contentType: UTType) -> BroadcastImageInput {
        var bytes = data
        var type = contentType
        if PastedImage.convertsToPNG(contentType) {
            guard let png = MediaProbe.pngData(fromImageData: data) else {
                Logger.viewCycle.error("broadcast: pasted image skipped, the conversion to PNG failed")
                return .rejected(notice: notAnImageNotice)
            }
            bytes = png
            type = .png
        }
        let attachment = ComposerAttachment.imageData(
            bytes, contentType: type, filename: PastedImage.filename(date: .now, contentType: type)
        )
        guard attachment.kind == .image else { return .rejected(notice: notAnImageNotice) }
        return .image(attachment, notice: nil)
    }

    // MARK: - Paste

    /// The image on a pasteboard, by the composer's paste rule. Text, and
    /// composer draft text, give `.nothing`, so the text field pastes them.
    static func take(pasteboard: NSPasteboard) -> BroadcastImageInput {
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
        switch decision {
        case .text:
            return .nothing
        case .attachFiles:
            return take(fileURLs: fileURLs)
        case .attachImage:
            guard let imageType,
                  let data = pasteboard.data(forType: NSPasteboard.PasteboardType(imageType.identifier))
            else { return .nothing }
            return take(imageData: data, contentType: imageType)
        }
    }

    // MARK: - Drop

    /// Whether a drop can hold an image: a file URL or an image type.
    static func mayHoldImage(_ providers: [NSItemProvider]) -> Bool {
        providers.contains { provider in
            provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                || PastedImage.preferredType(from: provider.registeredTypeIdentifiers.compactMap { UTType($0) }) != nil
        }
    }

    /// The image of a drop: the dropped files, else the image data of the
    /// first item that has some.
    static func take(providers: [NSItemProvider]) async -> BroadcastImageInput {
        var fileURLs: [URL] = []
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
            if let url = await loadFileURL(from: provider) {
                fileURLs.append(url)
            }
        }
        if !fileURLs.isEmpty {
            return take(fileURLs: fileURLs)
        }
        for provider in providers {
            let available = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
            guard let type = PastedImage.preferredType(from: available),
                  let data = await loadData(from: provider, type: type)
            else { continue }
            return take(imageData: data, contentType: type)
        }
        return .rejected(notice: notAnImageNotice)
    }

    private static func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: URL.self) { url, error in
                if let error {
                    Logger.viewCycle.error("broadcast: a dropped file URL did not load: \(error)")
                }
                continuation.resume(returning: url)
            }
        }
    }

    private static func loadData(from provider: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, error in
                if let error {
                    Logger.viewCycle.error("broadcast: dropped image data did not load: \(error)")
                }
                continuation.resume(returning: data)
            }
        }
    }

    // MARK: - File picker

    /// Opens the file picker for one image, as a sheet on the broadcast
    /// sheet's window.
    ///
    /// - Parameters:
    ///   - window: the broadcast sheet's window, or nil for a free panel.
    ///   - completion: gets the picked file's result. Not called on Cancel.
    static func presentOpenPanel(for window: NSWindow?, completion: @escaping @MainActor (BroadcastImageInput) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = MediaSendKind.inlineImageTypes
        panel.prompt = String(localized: "Add", comment: "The open panel button that adds the picked image to a broadcast")
        let handler: (NSApplication.ModalResponse) -> Void = { [weak panel] response in
            guard response == .OK, let urls = panel?.urls else { return }
            completion(take(fileURLs: urls))
        }
        if let window {
            panel.beginSheetModal(for: window, completionHandler: handler)
        } else {
            panel.begin(completionHandler: handler)
        }
    }
}

// MARK: - Paste monitor

/// Takes Command-V in the broadcast sheet's window when the pasteboard holds
/// an image or image files, as the composer's text view does (MATRIX-106).
/// The sheet's text field is a plain field, so it cannot take an image
/// itself. Any other paste goes on to the text field.
@MainActor
final class BroadcastPasteMonitor {
    private var monitor: Any?

    /// - Parameters:
    ///   - window: returns the window the monitor watches: the sheet's
    ///     window when the key event comes.
    ///   - isEnabled: whether a paste can add an image now.
    ///   - take: gets the pasteboard result. Returns true if it took the
    ///     image.
    func start(
        window: @escaping @MainActor () -> NSWindow?,
        isEnabled: @escaping @MainActor () -> Bool,
        take: @escaping @MainActor (BroadcastImageInput) -> Bool
    ) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags == .command, event.charactersIgnoringModifiers?.lowercased() == "v" else { return event }
            let eventWindowNumber = event.windowNumber
            let isTaken = MainActor.assumeIsolated { () -> Bool in
                guard let sheetWindow = window(), sheetWindow.windowNumber == eventWindowNumber, isEnabled() else {
                    return false
                }
                let input = BroadcastImageInput.take(pasteboard: .general)
                if case .nothing = input {
                    return false
                }
                return take(input)
            }
            return isTaken ? nil : event
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
        monitor = nil
    }
}

/// Reports the window of the view it is in, for the paste monitor and the
/// file picker.
struct BroadcastWindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context _: Context) -> NSView {
        let view = WindowReportingView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: NSView, context _: Context) {
        (nsView as? WindowReportingView)?.onWindow = onWindow
    }

    private final class WindowReportingView: NSView {
        var onWindow: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }
}
