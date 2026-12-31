import CoreGraphics
import Foundation
import ImageIO
@testable import Models
import Testing

/// MATRIX-341: the image of a fetched preview goes to disk downsampled.
struct LinkPreviewPictureTests {
    /// An encoded picture of `width` by `height` pixels.
    static func picture(width: Int, height: Int, alpha: Bool) -> LinkPreviewPicture? {
        guard let data = encoded(width: width, height: height, alpha: alpha) else { return nil }
        return LinkPreviewPicture.downsampled(data, maxPixelSize: LinkPreviewPicture.maxImagePixelSize)
    }

    static func encoded(width: Int, height: Int, alpha: Bool) -> Data? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil,
                  width: width,
                  height: height,
                  bitsPerComponent: 8,
                  bytesPerRow: 0,
                  space: space,
                  bitmapInfo: alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { return nil }
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: alpha ? 0.5 : 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let image = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    @Test func aLargeImageIsDownsampledTo1200PixelsWithItsShape() throws {
        let picture = try #require(Self.picture(width: 4000, height: 2000, alpha: false))
        #expect(picture.pixelWidth == 1200)
        #expect(picture.pixelHeight == 600)
        #expect(picture.fileExtension == "jpg")
    }

    @Test func aSmallImageKeepsItsSize() throws {
        let picture = try #require(Self.picture(width: 300, height: 150, alpha: false))
        #expect(picture.pixelWidth == 300)
        #expect(picture.pixelHeight == 150)
    }

    @Test func anImageWithAlphaIsAPNG() throws {
        let picture = try #require(Self.picture(width: 64, height: 64, alpha: true))
        #expect(picture.fileExtension == "png")
    }

    @Test func dataThatIsNoImageGivesNothing() {
        #expect(LinkPreviewPicture.downsampled(Data("not an image".utf8), maxPixelSize: 1200) == nil)
    }

    @Test func aMetadataWithAnImageDropsItsIconAndTrimsItsTitle() throws {
        let image = try #require(Self.picture(width: 10, height: 10, alpha: false))
        let metadata = FetchedLinkMetadata(title: "  Title \n", image: image, icon: image)
        #expect(metadata.title == "Title")
        #expect(metadata.icon == nil)
        #expect(metadata.hasPreview)
        #expect(!FetchedLinkMetadata(title: nil, image: nil, icon: image).hasPreview)
    }
}
