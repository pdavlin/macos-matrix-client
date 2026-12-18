import Core
import ImageIO
@testable import MactrixiOS
import Models
import UIKit
import UniformTypeIdentifiers
import XCTest

/// MATRIX-251: the camera in the iOS composer's attach menu. The menu
/// item, the result of the camera, and the copies, which go into the
/// composer as a photo of the photo picker does.
@MainActor
final class ComposerCameraTests: XCTestCase {
    /// Removes `url` when the test ends.
    private func removeAfterTest(_ url: URL) {
        addTeardownBlock {
            try? FileManager.default.removeItem(at: url)
        }
    }

    private func image(orientation: UIImage.Orientation = .up) throws -> UIImage {
        let image = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 4)).image { context in
            UIColor.green.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 4))
        }
        let cgImage = try XCTUnwrap(image.cgImage)
        return UIImage(cgImage: cgImage, scale: 1, orientation: orientation)
    }

    /// A video file as the camera leaves it in the temporary folder.
    private func cameraVideo() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).MOV")
        try Data("not really a movie".utf8).write(to: url)
        removeAfterTest(url)
        return url
    }

    private let date = Date(timeIntervalSince1970: 1_793_807_120)

    // MARK: - Menu

    func testMenuHasTheCameraFirstWhenThereIsOne() {
        XCTAssertEqual(ComposerAttachSource.menuItems(cameraAvailable: true), [.camera, .photoLibrary, .files])
        XCTAssertEqual(ComposerAttachSource.camera.systemImage, "camera")
    }

    func testMenuHasNoCameraWithoutOne() {
        XCTAssertEqual(ComposerAttachSource.menuItems(cameraAvailable: false), [.photoLibrary, .files])
    }

    // MARK: - Result

    func testCancelOrEmptyResultAddsNothing() {
        XCTAssertNil(CameraCapture(info: [:]))
    }

    /// Cancel gives one nil result.
    func testCancelReportsNothingOnce() {
        var results: [CameraCapture?] = []
        let coordinator = ComposerCameraPicker.Coordinator { results.append($0) }

        coordinator.imagePickerControllerDidCancel(UIImagePickerController())

        XCTAssertEqual(results.count, 1)
        XCTAssertNil(results.first ?? nil)
    }

    /// A second report before the picker closes (a fast double tap on Use
    /// Photo) or a cancel after it adds nothing.
    func testOnlyTheFirstResultCounts() throws {
        var results: [CameraCapture?] = []
        let coordinator = ComposerCameraPicker.Coordinator { results.append($0) }
        let picker = UIImagePickerController()
        let info: [UIImagePickerController.InfoKey: Any] = try [.originalImage: image()]

        coordinator.imagePickerController(picker, didFinishPickingMediaWithInfo: info)
        coordinator.imagePickerController(picker, didFinishPickingMediaWithInfo: info)
        coordinator.imagePickerControllerDidCancel(picker)

        XCTAssertEqual(results.count, 1)
        guard case .photo = results.first ?? nil else {
            return XCTFail("expected a photo")
        }
    }

    func testPhotoResult() throws {
        let photo = try image()

        guard case let .photo(result) = CameraCapture(info: [.originalImage: photo, .mediaType: UTType.image.identifier]) else {
            return XCTFail("expected a photo")
        }
        XCTAssertIdentical(result, photo)
    }

    func testVideoResult() throws {
        let url = try cameraVideo()

        guard case let .video(result) = CameraCapture(info: [.mediaURL: url, .mediaType: UTType.movie.identifier]) else {
            return XCTFail("expected a video")
        }
        XCTAssertEqual(result, url)
    }

    // MARK: - Copies

    /// A camera photo becomes the same attachment as a JPEG that goes
    /// through the copy of the photo picker
    /// (`stage(copyOf:named:contentType:converts:)`): an image, as JPEG.
    func testPhotoCopyMatchesAStagedJPEG() throws {
        let copy = try ComposerAttachmentImport.stagedCopy(of: .photo(image()), date: date)
        removeAfterTest(copy)

        let picked = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).jpeg")
        try XCTUnwrap(image().jpegData(compressionQuality: 0.9)).write(to: picked)
        removeAfterTest(picked)
        let pickedCopy = try ComposerAttachmentImport.stage(copyOf: picked, named: "IMG_0001.jpeg", contentType: .jpeg, converts: true)
        removeAfterTest(pickedCopy)

        let camera = ComposerAttachment.file(at: copy, byteCount: nil)
        let library = ComposerAttachment.file(at: pickedCopy, byteCount: nil)
        XCTAssertEqual(camera.kind, .image)
        XCTAssertEqual(camera.kind, library.kind)
        XCTAssertEqual(camera.mimeType, library.mimeType)
        XCTAssertTrue(camera.filename.hasPrefix("Photo "), camera.filename)
        XCTAssertEqual(copy.pathExtension, "jpeg")
    }

    /// The JPEG keeps the orientation of the camera, as the HEIC to JPEG
    /// rule does.
    func testPhotoCopyKeepsTheOrientation() throws {
        let copy = try ComposerAttachmentImport.stagedCopy(of: .photo(image(orientation: .right)), date: date)
        removeAfterTest(copy)

        let source = try XCTUnwrap(CGImageSourceCreateWithURL(copy as CFURL, nil))
        let properties = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        XCTAssertEqual(properties[kCGImagePropertyOrientation] as? Int, Int(CGImagePropertyOrientation.right.rawValue))
    }

    /// A video goes as it is, and the camera's file is removed.
    func testVideoCopyGoesAsItIs() throws {
        let url = try cameraVideo()
        let bytes = try Data(contentsOf: url)

        let copy = try ComposerAttachmentImport.stagedCopy(of: .video(url), date: date)
        removeAfterTest(copy)

        XCTAssertEqual(try Data(contentsOf: copy), bytes)
        XCTAssertEqual(ComposerAttachment.file(at: copy, byteCount: nil).kind, .video)
        XCTAssertTrue(copy.lastPathComponent.hasPrefix("Video "), copy.lastPathComponent)
        XCTAssertEqual(copy.pathExtension, "mov")
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
    }

    /// The capture goes through the composer's one import path, so the
    /// chip, the caption, and the send are those of the photo picker.
    func testCaptureBecomesAComposerAttachment() async throws {
        let model = ComposerModel()
        let photo = try image()

        await model.importAttachments { await ComposerAttachmentImport.stage(.photo(photo)) }

        XCTAssertEqual(model.attachments.attachments.count, 1)
        XCTAssertEqual(model.attachments.attachments.first?.kind, .image)
        XCTAssertTrue(model.canSend)
        for attachment in model.attachments.attachments {
            if case let .file(url) = attachment.source {
                removeAfterTest(url)
            }
        }
    }
}
