import Foundation
import Models
import Testing
import UniformTypeIdentifiers

/// MATRIX-285: the iOS composer's image format rule, the paste and drop
/// rule over item providers, and the names of pasted items.
struct ImageSendFormatTests {
    @Test(arguments: ["public.heic", "public.heif", "public.heics", "public.avci"])
    func heifFamilyGoesAsJpeg(identifier: String) throws {
        let type = try #require(UTType(identifier))
        #expect(ImageSendFormat.conversion(for: type) == .jpeg)
    }

    @Test func tiffGoesAsPng() {
        #expect(ImageSendFormat.conversion(for: .tiff) == .png)
    }

    @Test(arguments: [UTType.jpeg, .png, .gif, .webP, .quickTimeMovie, .mpeg4Movie, .pdf])
    func otherTypesGoAsTheyAre(type: UTType) {
        #expect(ImageSendFormat.conversion(for: type) == nil)
    }

    /// A converted HEIC is an inline image, not a file.
    @Test func convertedPhotoIsAnInlineImage() throws {
        let target = try #require(ImageSendFormat.conversion(for: .heic))
        #expect(MediaSendKind(contentType: target) == .image)
        #expect(MediaSendKind(contentType: .heic) == .file)
    }

    @Test func convertedFilenameKeepsTheStem() {
        #expect(ImageSendFormat.filename("IMG_0042.HEIC", convertedTo: .jpeg) == "IMG_0042.jpeg")
        #expect(ImageSendFormat.filename("scan.tiff", convertedTo: .png) == "scan.png")
        #expect(ImageSendFormat.filename("photo", convertedTo: .jpeg) == "photo.jpeg")
    }
}

struct ComposerItemKindTests {
    @Test func plainTextIsText() {
        #expect(ComposerItemKind(typeIdentifiers: ["public.utf8-plain-text"]) == .text)
    }

    @Test func webLinkIsText() {
        #expect(ComposerItemKind(typeIdentifiers: ["public.url"]) == .text)
    }

    /// Text wins over a picture of it, as on the Mac.
    @Test func textWithAPictureIsText() {
        #expect(ComposerItemKind(typeIdentifiers: ["public.png", "public.utf8-plain-text"]) == .text)
    }

    @Test func photoIsAnImage() {
        #expect(ComposerItemKind(typeIdentifiers: ["public.heic"]) == .image(.heic))
    }

    /// A photo with a JPEG version loads as JPEG, so it needs no conversion.
    @Test func jpegWinsOverHeic() {
        #expect(ComposerItemKind(typeIdentifiers: ["public.heic", "public.jpeg"]) == .image(.jpeg))
    }

    @Test func pdfFromFilesIsAFile() {
        #expect(ComposerItemKind(typeIdentifiers: ["com.adobe.pdf"]) == .file(.pdf))
    }

    @Test func movieIsAFile() {
        #expect(ComposerItemKind(typeIdentifiers: ["com.apple.quicktime-movie"]) == .file(.quickTimeMovie))
    }

    /// A file URL is no web link.
    @Test func fileURLAloneIsNoText() {
        #expect(ComposerItemKind(typeIdentifiers: ["public.file-url"]) == .unknown)
    }

    @Test func unknownTypesAreUnknown() {
        #expect(ComposerItemKind(typeIdentifiers: ["com.example.not-declared"]) == .unknown)
        #expect(ComposerItemKind(typeIdentifiers: []) == .unknown)
    }
}

struct ComposerItemPlanTests {
    @Test func textPastesAsText() {
        let plan = ComposerItemPlan(typeIdentifiers: [["public.utf8-plain-text"]])
        #expect(plan.decision == .text)
        #expect(plan.takes.isEmpty)
    }

    @Test func emptyPasteboardIsText() {
        #expect(ComposerItemPlan(typeIdentifiers: []).decision == .text)
    }

    @Test func screenshotAttachesAsImage() {
        let plan = ComposerItemPlan(typeIdentifiers: [["public.png"]])
        #expect(plan.decision == .attachImage)
        #expect(plan.takes.map(\.index) == [0])
        #expect(plan.takes.first?.contentType == .png)
        #expect(plan.takes.first?.isImage == true)
    }

    @Test func severalPhotosAttachEach() {
        let plan = ComposerItemPlan(typeIdentifiers: [["public.heic"], ["public.jpeg"]])
        #expect(plan.decision == .attachImage)
        #expect(plan.takes.map(\.contentType) == [.heic, .jpeg])
    }

    /// Files and images together attach in drop order.
    @Test func filesAndImagesAttachInOrder() {
        let plan = ComposerItemPlan(typeIdentifiers: [["public.png"], ["com.adobe.pdf"], ["public.utf8-plain-text"]])
        #expect(plan.decision == .attachFiles)
        #expect(plan.takes.map(\.index) == [0, 1])
        #expect(plan.takes.map(\.isImage) == [true, false])
    }

    /// An image beside text pastes as text, as on the Mac.
    @Test func imageBesideTextPastesAsText() {
        let plan = ComposerItemPlan(typeIdentifiers: [["public.png"], ["public.utf8-plain-text"]])
        #expect(plan.decision == .text)
        #expect(plan.takes.isEmpty)
    }
}

struct ComposerItemNameTests {
    private let utc = TimeZone(identifier: "UTC") ?? .current
    // 2026-11-04 15:45:20 UTC.
    private let date = Date(timeIntervalSince1970: 1_793_807_120)

    private func name(_ suggested: String?, _ type: UTType, isImage: Bool = false) -> String {
        ComposerItemName.filename(suggestedName: suggested, contentType: type, isImage: isImage, date: date, timeZone: utc)
    }

    @Test func suggestedNameGetsTheExtension() {
        #expect(name("Report", .pdf) == "Report.pdf")
    }

    @Test func suggestedNameWithItsExtensionStays() {
        #expect(name("Report.pdf", .pdf) == "Report.pdf")
    }

    /// A photo named for HEIC that loads as JPEG gets the JPEG extension.
    @Test func knownExtensionOfAnotherTypeIsReplaced() {
        #expect(name("IMG_0042.HEIC", .jpeg, isImage: true) == "IMG_0042.jpeg")
    }

    @Test func unknownExtensionIsPartOfTheName() {
        #expect(name("notes.v2", .pdf) == "notes.v2.pdf")
    }

    @Test func imageWithNoNameGetsThePastedImageName() {
        #expect(name(nil, .png, isImage: true) == "Pasted image 2026-11-04 at 15.45.20.png")
        #expect(name("  ", .png, isImage: true) == "Pasted image 2026-11-04 at 15.45.20.png")
    }

    @Test func fileWithNoNameIsAttachment() {
        #expect(name(nil, .pdf) == "Attachment.pdf")
    }

    @Test func slashesLeaveTheName() {
        #expect(name("a/b.pdf", .pdf) == "a-b.pdf")
    }
}
