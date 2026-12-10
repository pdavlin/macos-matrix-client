import CoreTransferable
import Foundation
import Models
import OSLog
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import Utils

/// Copies what the iOS composer attaches into files the app owns
/// (MATRIX-285): photos and videos from the photo picker, files from the
/// file picker, and the items of a paste or a drop.
///
/// The SDK reads an attachment from its path when the send starts
/// (`UploadSource.file`), and the system deletes a picked or dropped file
/// when its load ends. So every item is copied into the temporary folder
/// first, and the composer gets file URLs for `ComposerAttachmentList`.
///
/// A photo, a pasted image, or a dropped image in HEIC goes as JPEG
/// (`ImageSendFormat`). A file from the file picker goes as it is, as on
/// the Mac. Videos go as they are.
enum ComposerAttachmentImport {
    /// The folder for the copies. The system clears the temporary folder.
    private static let stagingRoot = FileManager.default.temporaryDirectory.appending(path: "ComposerAttachments")

    // MARK: - Photo picker

    /// Loads the picked photos and videos, in pick order. An item that
    /// fails to load is skipped and logged.
    static func stage(_ items: [PhotosPickerItem]) async -> [URL] {
        var urls: [URL] = []
        for item in items {
            do {
                if let picked = try await item.loadTransferable(type: PickedMediaFile.self) {
                    urls.append(picked.url)
                }
            } catch {
                Logger.composerIOS.error("photo picker item skipped: \(error)")
            }
        }
        return urls
    }

    // MARK: - File picker

    /// Copies the files of the file picker. A file that cannot be copied is
    /// skipped and logged.
    ///
    /// - Parameter urls: security-scoped URLs from `fileImporter`.
    static func stage(pickedFiles urls: [URL]) -> [URL] {
        urls.compactMap { url in
            let isScoped = url.startAccessingSecurityScopedResource()
            defer {
                if isScoped {
                    url.stopAccessingSecurityScopedResource()
                }
            }
            do {
                return try stage(copyOf: url, named: url.lastPathComponent, contentType: nil, converts: false)
            } catch {
                Logger.composerIOS.error("picked file skipped: \(error)")
                return nil
            }
        }
    }

    // MARK: - Paste and drop

    /// Loads the items that `plan` attaches, in paste order. An item that
    /// fails to load is skipped and logged.
    ///
    /// - Parameters:
    ///   - providers: the item providers of the paste or the drop.
    ///   - plan: the paste rule for those items.
    @MainActor
    static func stage(_ providers: [NSItemProvider], plan: ComposerItemPlan) async -> [URL] {
        var urls: [URL] = []
        for take in plan.takes where providers.indices.contains(take.index) {
            let provider = providers[take.index]
            let filename = ComposerItemName.filename(
                suggestedName: provider.suggestedName,
                contentType: take.contentType,
                isImage: take.isImage,
                date: .now
            )
            do {
                try await urls.append(load(provider, as: take.contentType, named: filename, converts: take.isImage))
            } catch {
                Logger.composerIOS.error("pasted or dropped item skipped: \(error)")
            }
        }
        return urls
    }

    @MainActor
    private static func load(
        _ provider: NSItemProvider,
        as contentType: UTType,
        named filename: String,
        converts: Bool
    ) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            // The file exists until the handler returns, so the copy runs in it.
            _ = provider.loadFileRepresentation(forTypeIdentifier: contentType.identifier) { url, error in
                guard let url else {
                    continuation.resume(throwing: error ?? CocoaError(.fileReadUnknown))
                    return
                }
                continuation.resume(with: Result(catching: {
                    try stage(copyOf: url, named: filename, contentType: contentType, converts: converts)
                }))
            }
        }
    }

    // MARK: - Copy

    /// Copies one file into a new folder of its own, so two items with one
    /// name do not clash, and converts an image when `ImageSendFormat` says
    /// so.
    ///
    /// - Parameters:
    ///   - url: the file to copy.
    ///   - filename: the name the recipient sees.
    ///   - contentType: the file type, or nil to take it from `filename`.
    ///   - converts: whether an image may be converted (photos, pastes, and
    ///     drops; not the file picker).
    /// - Returns: the URL of the copy.
    nonisolated static func stage(copyOf url: URL, named filename: String, contentType: UTType?, converts: Bool) throws -> URL {
        let folder = stagingRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let type = contentType ?? UTType(filenameExtension: (filename as NSString).pathExtension)

        if converts, let type, let target = ImageSendFormat.conversion(for: type) {
            if let data = converted(url, to: target) {
                let destination = folder.appending(path: ImageSendFormat.filename(filename, convertedTo: target))
                try data.write(to: destination)
                return destination
            }
            Logger.composerIOS.error("image conversion to \(target.identifier, privacy: .public) failed, the file goes as it is")
        }
        let destination = folder.appending(path: filename)
        try FileManager.default.copyItem(at: url, to: destination)
        return destination
    }

    private nonisolated static func converted(_ url: URL, to type: UTType) -> Data? {
        if type == .jpeg {
            return MediaProbe.jpegData(fromImageAt: url, quality: ImageSendFormat.jpegQuality)
        }
        if type == .png, let data = try? Data(contentsOf: url) {
            return MediaProbe.pngData(fromImageData: data)
        }
        return nil
    }
}

/// A photo or a video from the photo picker, copied into the app's
/// temporary folder (MATRIX-285).
///
/// The picker loads the original encoding (`preferredItemEncoding:
/// .current`), so a video is not converted. A HEIC photo becomes JPEG in
/// the copy.
struct PickedMediaFile: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            try PickedMediaFile(received.file)
        }
        FileRepresentation(importedContentType: .image) { received in
            try PickedMediaFile(received.file)
        }
    }

    private init(_ file: URL) throws {
        // The type comes from the extension, else from the file system, and
        // a name with no extension gets one: the kind of the attachment
        // comes from it (`ComposerAttachment.file(at:byteCount:)`).
        let type = UTType(filenameExtension: file.pathExtension).flatMap { $0.isDeclared ? $0 : nil }
            ?? (try? file.resourceValues(forKeys: [.contentTypeKey]))?.contentType
        let filename = type.map {
            ComposerItemName.filename(
                suggestedName: file.lastPathComponent,
                contentType: $0,
                isImage: $0.conforms(to: .image),
                date: .now
            )
        } ?? file.lastPathComponent
        url = try ComposerAttachmentImport.stage(copyOf: file, named: filename, contentType: type, converts: true)
    }
}
