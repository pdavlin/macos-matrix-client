import AppKit
import Models
import Testing
import UI
import UniformTypeIdentifiers

/// MATRIX-288: the composer reads each pasteboard shape as the right paste.
/// Each test writes a private named pasteboard, never the general one.
struct ComposerPasteboardContentTests {
    private static let legacyURLType = NSPasteboard.PasteboardType("Apple URL pasteboard type")
    private static let webArchiveType = NSPasteboard.PasteboardType("com.apple.webarchive")
    private static let imageURL = "https://example.com/photos/cat.png"

    /// Fills a new private pasteboard, reads it, and releases it.
    private func read(
        _ fill: (NSPasteboard) -> Void
    ) -> (content: ComposerPasteboardContent, imageData: Data?) {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("io.davlin.matrixclient.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        fill(pasteboard)
        let content = ComposerPasteboardContent(reading: pasteboard)
        return (content, content.imageData(from: pasteboard))
    }

    @Test func screenshotCopyWithPNGAndTIFFAttachesThePNG() {
        let result = read { pasteboard in
            pasteboard.declareTypes([.png, .tiff], owner: nil)
            pasteboard.setData(Data([0x89]), forType: .png)
            pasteboard.setData(Data([0x49]), forType: .tiff)
        }
        #expect(result.content.decision == .attachImage)
        #expect(result.content.imageType == .png)
        #expect(result.imageData == Data([0x89]))
    }

    @Test func screenshotCopyWithTIFFOnlyAttachesTheTIFF() {
        let result = read { pasteboard in
            pasteboard.setData(Data([0x49]), forType: .tiff)
        }
        #expect(result.content.decision == .attachImage)
        #expect(result.content.imageType == .tiff)
        #expect(result.imageData == Data([0x49]))
    }

    @Test func finderCopyAttachesTheFileEvenWithItsNameAndIcon() {
        let file = URL(fileURLWithPath: "/tmp/Report.pdf")
        let result = read { pasteboard in
            pasteboard.writeObjects([file as NSURL])
            pasteboard.addTypes([.string, .tiff], owner: nil)
            pasteboard.setString("Report.pdf", forType: .string)
            pasteboard.setData(Data([0x49]), forType: .tiff)
        }
        #expect(result.content.decision == .attachFiles)
        #expect(result.content.fileURLs == [file])
    }

    /// WebKit's Copy Image: TIFF, the image address as a URL and as plain
    /// text, RTFD, and a web archive.
    @Test func safariImageCopyAttachesTheImage() {
        let result = read { pasteboard in
            pasteboard.declareTypes(
                [Self.webArchiveType, .tiff, Self.legacyURLType, .string, .rtfd],
                owner: nil
            )
            pasteboard.setData(Data([0x01]), forType: Self.webArchiveType)
            pasteboard.setData(Data([0x49]), forType: .tiff)
            pasteboard.setPropertyList([Self.imageURL, ""], forType: Self.legacyURLType)
            pasteboard.setString(Self.imageURL, forType: .string)
            pasteboard.setData(Data([0x02]), forType: .rtfd)
        }
        #expect(result.content.decision == .attachImage)
        #expect(result.content.imageType == .tiff)
    }

    @Test func browserImageCopyWithModernURLTypeAttachesTheImage() {
        let result = read { pasteboard in
            pasteboard.declareTypes([.png, .URL, .string], owner: nil)
            pasteboard.setData(Data([0x89]), forType: .png)
            pasteboard.setString(Self.imageURL, forType: .URL)
            pasteboard.setString(Self.imageURL, forType: .string)
        }
        #expect(result.content.decision == .attachImage)
    }

    @Test func browserImageCopyWithHTMLAttachesTheImage() {
        let result = read { pasteboard in
            pasteboard.declareTypes([.png, .html], owner: nil)
            pasteboard.setData(Data([0x89]), forType: .png)
            pasteboard.setString("<img src=\"\(Self.imageURL)\">", forType: .html)
        }
        #expect(result.content.decision == .attachImage)
    }

    @Test func plainTextPastesAsText() {
        let result = read { pasteboard in
            pasteboard.setString("hello", forType: .string)
        }
        #expect(result.content.decision == .text)
    }

    @Test func textWithAPictureOfItPastesAsText() {
        let result = read { pasteboard in
            pasteboard.declareTypes([.string, .rtf, .tiff], owner: nil)
            pasteboard.setString("hello", forType: .string)
            pasteboard.setData(Data([0x7B]), forType: .rtf)
            pasteboard.setData(Data([0x49]), forType: .tiff)
        }
        #expect(result.content.decision == .text)
    }

    @Test func textThatIsNotTheImageAddressPastesAsText() {
        let result = read { pasteboard in
            pasteboard.declareTypes([.png, .URL, .string], owner: nil)
            pasteboard.setData(Data([0x89]), forType: .png)
            pasteboard.setString(Self.imageURL, forType: .URL)
            pasteboard.setString("a caption", forType: .string)
        }
        #expect(result.content.decision == .text)
    }

    @Test func copiedLinkPastesAsText() {
        let result = read { pasteboard in
            pasteboard.declareTypes([.URL, .string], owner: nil)
            pasteboard.setString(Self.imageURL, forType: .URL)
            pasteboard.setString(Self.imageURL, forType: .string)
        }
        #expect(result.content.decision == .text)
    }

    @Test func composerDraftTextPastesAsText() {
        let result = read { pasteboard in
            pasteboard.declareTypes([ComposerPasteboardContent.draftTextType, .string, .png], owner: nil)
            pasteboard.setString("hi", forType: ComposerPasteboardContent.draftTextType)
            pasteboard.setString("hi", forType: .string)
            pasteboard.setData(Data([0x89]), forType: .png)
        }
        #expect(result.content.decision == .text)
    }

    /// The text view adds these to its readable types, so NSTextView enables
    /// Paste for a screenshot copy.
    @Test func imageTypesMatchAScreenshotPasteboard() {
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("io.davlin.matrixclient.tests.\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        pasteboard.clearContents()
        pasteboard.setData(Data([0x49]), forType: .tiff)
        #expect(pasteboard.availableType(from: ComposerPasteboardContent.imageTypes) == .tiff)
    }
}
