import CoreGraphics
import Foundation
import ImageIO
import Models
import UniformTypeIdentifiers

/// The pixels of a window, taken on the main actor, to encode away from it.
public struct WindowCapture: @unchecked Sendable {
    // A CGImage does not change after it is made.
    let image: CGImage

    public var pixelWidth: Int {
        image.width
    }
}

/// A PNG of one of the app's own windows, for a feedback report
/// (MATRIX-331). The capture is on the main actor and is fast. The sRGB
/// conversion and the PNG encode (`png(from:)`) can run on any thread.
@MainActor
public enum WindowScreenshot {
    /// A PNG of `capture` in sRGB, the colour space of a PNG with no
    /// profile, made smaller until it fits in the server's 8 MiB
    /// (`FeedbackPayload.fittedScreenshot`). Call it away from the main
    /// actor.
    public nonisolated static func png(from capture: WindowCapture) -> Data? {
        FeedbackPayload.fittedScreenshot { scale in
            encoded(capture.image, scale: scale)
        }
    }

    /// Draws `image` at `scale` into an sRGB bitmap, and encodes it as a PNG.
    nonisolated static func encoded(_ image: CGImage, scale: Double) -> Data? {
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let drawn = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            return nil
        }
        CGImageDestinationAddImage(destination, drawn, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}

#if os(macOS)
    import AppKit

    /// AppKit draws the window's views into a bitmap at one pixel for each
    /// point (`cacheDisplay(in:to:)`): enough for a ticket, and a quarter of
    /// the work on a Retina display. It reads no pixels from the screen, so
    /// it needs no screen-recording permission, and it shows the app's own
    /// window only. A view that draws with a separate layer (a visual
    /// effect, a glass material) can come out flat.
    public extension WindowScreenshot {
        /// The window with its title bar and toolbar: the frame view, the
        /// content view's superview.
        static func capture(of window: NSWindow) -> WindowCapture? {
            guard let view = window.contentView?.superview ?? window.contentView else { return nil }
            return capture(of: view)
        }

        /// `view` at one pixel for each point.
        static func capture(of view: NSView) -> WindowCapture? {
            let bounds = view.bounds
            let width = Int(bounds.width.rounded(.up))
            let height = Int(bounds.height.rounded(.up))
            guard width >= 1, height >= 1,
                  let bitmap = NSBitmapImageRep(
                      bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                      bytesPerRow: 0, bitsPerPixel: 0
                  )
            else { return nil }
            bitmap.size = bounds.size
            view.cacheDisplay(in: bounds, to: bitmap)
            // The capture keeps the bitmap's colour space; the encode
            // (`png(from:)`) draws it into sRGB.
            return bitmap.cgImage.map(WindowCapture.init)
        }

        /// The capture and the PNG of `view`, with the encode away from the
        /// main actor.
        static func png(of view: NSView) async -> Data? {
            guard let capture = capture(of: view) else { return nil }
            return await Task.detached(priority: .userInitiated) { png(from: capture) }.value
        }
    }

#else
    import UIKit

    /// `drawHierarchy` of the window, with the sheets that it shows, at the
    /// screen's pixels, in the standard range (no extended colour).
    public extension WindowScreenshot {
        static func capture(of window: UIWindow) -> WindowCapture? {
            let bounds = window.bounds
            guard bounds.width >= 1, bounds.height >= 1 else { return nil }
            let format = UIGraphicsImageRendererFormat(for: window.traitCollection)
            format.scale = max(1, window.traitCollection.displayScale)
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(bounds: bounds, format: format).image { _ in
                _ = window.drawHierarchy(in: bounds, afterScreenUpdates: false)
            }
            return image.cgImage.map(WindowCapture.init)
        }
    }
#endif
