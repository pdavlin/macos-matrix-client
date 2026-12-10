import Foundation
import Models
import Observation
import OSLog
import UniformTypeIdentifiers
import Utils

/// The pending attachments of one composer and their measurements
/// (MATRIX-106), for the Mac and the iOS composer (MATRIX-285).
///
/// The platform parts (the Mac pasteboard and open panel, the iOS pickers
/// and item providers) only call `add(fileURLs:)` or
/// `add(imageData:contentType:)`. The rules live in `Models`, the
/// measurement in `MediaAttachmentMeasurer`, and the SDK send in
/// `LiveTimeline.sendMedia(_:on:)`.
@MainActor @Observable
public final class ComposerAttachmentList {
    /// The pending attachments, in send order. The composer draws the chips
    /// from this.
    public private(set) var attachments: [ComposerAttachment] = []

    /// The measurement task for each attachment that is not measured yet.
    @ObservationIgnored private var measureTasks: [ComposerAttachment.ID: Task<Void, Never>] = [:]

    public init() {}

    public var isEmpty: Bool {
        attachments.isEmpty
    }

    // MARK: - Add

    /// Adds files on disk. Folders and files that cannot be read are
    /// skipped and logged.
    ///
    /// - Parameter urls: file URLs from a picker, a paste, or a drop.
    public func add(fileURLs urls: [URL]) {
        for url in urls where url.isFileURL {
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey])
            guard values?.isDirectory != true else {
                Logger.viewCycle.info("attachment skipped, it is a folder: \(url.lastPathComponent)")
                continue
            }
            guard FileManager.default.isReadableFile(atPath: url.path(percentEncoded: false)) else {
                Logger.viewCycle.error("attachment skipped, the file cannot be read: \(url.lastPathComponent)")
                continue
            }
            append(.file(at: url, byteCount: values?.fileSize.map { UInt64($0) }))
        }
    }

    /// Adds pasted or dropped image bytes. A TIFF becomes PNG first, because
    /// clients cannot show TIFF.
    ///
    /// - Parameters:
    ///   - data: the encoded image.
    ///   - contentType: the type of `data`.
    public func add(imageData data: Data, contentType: UTType) {
        var bytes = data
        var type = contentType
        if PastedImage.convertsToPNG(contentType) {
            guard let png = MediaProbe.pngData(fromImageData: data) else {
                Logger.viewCycle.error("pasted image skipped, the conversion to PNG failed")
                return
            }
            bytes = png
            type = .png
        }
        let filename = PastedImage.filename(date: .now, contentType: type)
        append(.imageData(bytes, contentType: type, filename: filename))
    }

    // MARK: - Remove

    /// Removes one attachment and stops its measurement.
    ///
    /// - Parameter id: the attachment id.
    public func remove(_ id: ComposerAttachment.ID) {
        measureTasks.removeValue(forKey: id)?.cancel()
        attachments.removeAll { $0.id == id }
    }

    /// Removes the newest attachment (Esc in the Mac text field).
    ///
    /// - Returns: true if there was one to remove.
    public func removeLast() -> Bool {
        guard let last = attachments.last else { return false }
        remove(last.id)
        return true
    }

    /// Removes all attachments, after a send.
    public func clear() {
        measureTasks.values.forEach { $0.cancel() }
        measureTasks = [:]
        attachments = []
    }

    // MARK: - Send

    /// Waits for every measurement to finish.
    ///
    /// - Returns: the attachments, in send order, all measured.
    public func measuredAttachments() async -> [ComposerAttachment] {
        for task in Array(measureTasks.values) {
            await task.value
        }
        return attachments
    }

    // MARK: - Private

    private func append(_ attachment: ComposerAttachment) {
        attachments.append(attachment)
        // Detached: ImageIO and AVFoundation work stays off the main actor.
        let measuring = Task.detached(priority: .userInitiated) {
            await MediaAttachmentMeasurer.measure(attachment)
        }
        measureTasks[attachment.id] = Task { [weak self] in
            let measurement = await measuring.value
            guard let self, !Task.isCancelled else { return }
            if let index = attachments.firstIndex(where: { $0.id == attachment.id }) {
                attachments[index].measurement = measurement
            }
            measureTasks[attachment.id] = nil
        }
    }
}
