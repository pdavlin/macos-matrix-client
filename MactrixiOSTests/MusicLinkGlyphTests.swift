import MessageFormatting
import SwiftUI
import Tokens
import UIKit
import XCTest

/// MATRIX-318: the note before a music link has the color of the appearance
/// that shows it. The body is parsed once, so a change between light and dark
/// must change the color of the note that is on the screen.
@MainActor
final class MusicLinkGlyphTests: XCTestCase {
    func testTheNoteFollowsAChangeBetweenLightAndDark() throws {
        let link = "https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT"
        let body = FormattedBodyText(
            html: "<a href=\"\(link)\">a song</a>",
            baseFontSize: 40,
            imageLoader: nil,
            marksMusicLinks: true,
            musicLinkTitles: nil
        )
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 300, height: 300)
        window.rootViewController = UIHostingController(rootView: body)
        window.overrideUserInterfaceStyle = .light
        window.isHidden = false
        addTeardownBlock { @MainActor in window.isHidden = true }

        XCTAssertTrue(waitUntil { self.window(window, shows: MusicLinkToken.glyphLightRGB) }, "no light note")
        window.overrideUserInterfaceStyle = .dark
        XCTAssertTrue(waitUntil { self.window(window, shows: MusicLinkToken.glyphDarkRGB) }, "the note kept its light color")
        XCTAssertFalse(self.window(window, shows: MusicLinkToken.glyphLightRGB), "a light note in dark mode")
    }

    /// Whether at least 20 pixels of the window have the color.
    private func window(_ window: UIWindow, shows rgb: UInt32) -> Bool {
        let width = Int(window.bounds.width)
        let height = Int(window.bounds.height)
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(bounds: window.bounds, format: format).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        guard let picture = image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return false }
        data.withUnsafeMutableBytes { buffer in
            CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            )?.draw(picture, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let color = [16, 8, 0].map { Int(rgb >> UInt32($0) & 0xFF) }
        let matches = stride(from: 0, to: data.count, by: 4).count { pixel in
            (0 ..< 3).allSatisfy { abs(Int(data[pixel + $0]) - color[$0]) <= 3 }
        }
        return matches >= 20
    }

    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.05))
        }
        return condition()
    }
}
