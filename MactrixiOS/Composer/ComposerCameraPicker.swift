import Foundation
import Models
import OSLog
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// An item of the composer's attach menu (MATRIX-285, MATRIX-251), in
/// menu order.
enum ComposerAttachSource: CaseIterable, Hashable {
    /// The system camera (MATRIX-251).
    case camera
    case photoLibrary
    case files

    var title: LocalizedStringKey {
        switch self {
        case .camera: "Take Photo or Video"
        case .photoLibrary: "Photo Library"
        case .files: "Files"
        }
    }

    var systemImage: String {
        switch self {
        case .camera: "camera"
        case .photoLibrary: "photo.on.rectangle"
        case .files: "folder"
        }
    }

    /// The items the menu shows.
    ///
    /// - Parameter cameraAvailable: whether the device has a camera
    ///   (`UIImagePickerController.isSourceTypeAvailable(.camera)`). The
    ///   simulator and an iPad with no camera have none, and the menu then
    ///   has no camera item.
    static func menuItems(cameraAvailable: Bool) -> [Self] {
        allCases.filter { $0 != .camera || cameraAvailable }
    }
}

/// A photo or a video from the system camera (MATRIX-251).
enum CameraCapture: Sendable {
    /// A photo. The camera gives an image, not a file.
    case photo(UIImage)
    /// A video file in the app's temporary folder.
    case video(URL)

    /// Reads the result of the camera.
    ///
    /// - Parameter info: the info of
    ///   `imagePickerController(_:didFinishPickingMediaWithInfo:)`.
    /// - Returns: the video when there is a media URL, else the photo, or
    ///   nil when the info has neither.
    init?(info: [UIImagePickerController.InfoKey: Any]) {
        if let url = info[.mediaURL] as? URL {
            self = .video(url)
        } else if let image = info[.originalImage] as? UIImage {
            self = .photo(image)
        } else {
            return nil
        }
    }
}

/// The system camera for photos and videos, presented full screen by
/// `ComposerBar` (MATRIX-251).
///
/// When the person denied the camera, the picker shows the system's own
/// state, and Cancel closes it.
struct ComposerCameraPicker: UIViewControllerRepresentable {
    /// Called once, with the capture, or with nil after Cancel. The caller
    /// closes the picker: with a delegate, it does not close itself.
    let onFinish: (CameraCapture?) -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        // The menu shows no camera item when there is no camera. Setting
        // an unavailable source or media type raises an exception.
        if UIImagePickerController.isSourceTypeAvailable(.camera) {
            picker.sourceType = .camera
            let available = UIImagePickerController.availableMediaTypes(for: .camera) ?? []
            let mediaTypes = [UTType.image.identifier, UTType.movie.identifier].filter(available.contains)
            if !mediaTypes.isEmpty {
                picker.mediaTypes = mediaTypes
            }
            // The default, medium, records a small video.
            picker.videoQuality = .typeHigh
        }
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_: UIImagePickerController, context: Context) {
        context.coordinator.onFinish = onFinish
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    @MainActor
    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        var onFinish: (CameraCapture?) -> Void

        /// True after the first result. The picker can report again before
        /// it closes, for example after a fast double tap on Use Photo, and
        /// that report must not add a second chip.
        private var hasFinished = false

        init(onFinish: @escaping (CameraCapture?) -> Void) {
            self.onFinish = onFinish
        }

        func imagePickerController(
            _: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            finish(CameraCapture(info: info))
        }

        func imagePickerControllerDidCancel(_: UIImagePickerController) {
            finish(nil)
        }

        /// Calls `onFinish` for the first result only.
        private func finish(_ capture: CameraCapture?) {
            guard !hasFinished else { return }
            hasFinished = true
            onFinish(capture)
        }
    }
}

extension ComposerAttachmentImport {
    // MARK: - Camera

    /// Copies a capture of the camera into a file the app owns, as a photo
    /// of the photo picker (MATRIX-251). An item that fails is skipped and
    /// logged.
    ///
    /// - Parameters:
    ///   - capture: the photo or the video.
    ///   - date: the capture time, for the filename.
    /// - Returns: the URL of the copy, or no URL.
    static func stage(_ capture: CameraCapture, date: Date = .now) async -> [URL] {
        do {
            return try [stagedCopy(of: capture, date: date)]
        } catch {
            Logger.composerIOS.error("camera capture skipped: \(error)")
            return []
        }
    }

    /// The copy of `stage(_:date:)`.
    ///
    /// A photo goes as JPEG with the photo picker's quality: the camera
    /// gives an image, not a HEIC file, so the JPEG is the result of the
    /// HEIC rule (`ImageSendFormat`). It keeps the orientation and no other
    /// metadata. A video goes as it is, and the camera's file is removed
    /// after the copy.
    nonisolated static func stagedCopy(of capture: CameraCapture, date: Date) throws -> URL {
        switch capture {
        case let .photo(image):
            guard let data = image.jpegData(compressionQuality: ImageSendFormat.jpegQuality) else {
                throw CocoaError(.fileWriteUnknown)
            }
            let source = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jpeg")
            try data.write(to: source)
            defer { try? FileManager.default.removeItem(at: source) }
            let filename = PastedImage.filename(date: date, contentType: .jpeg, prefix: "Photo")
            return try stage(copyOf: source, named: filename, contentType: .jpeg, converts: true)
        case let .video(url):
            let type = UTType(filenameExtension: url.pathExtension) ?? .quickTimeMovie
            let filename = PastedImage.filename(date: date, contentType: type, prefix: "Video")
            let copy = try stage(copyOf: url, named: filename, contentType: type, converts: true)
            try? FileManager.default.removeItem(at: url)
            return copy
        }
    }
}
