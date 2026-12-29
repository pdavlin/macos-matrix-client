import Foundation
import Models

#if os(macOS)
    import AppKit

    /// A PNG of one of the app's own windows, for a feedback report
    /// (MATRIX-331).
    ///
    /// AppKit draws the window's views into a bitmap
    /// (`bitmapImageRepForCachingDisplay(in:)` and `cacheDisplay(in:to:)`).
    /// It reads no pixels from the screen, so it needs no screen-recording
    /// permission, and it shows the app's own window only. A view that draws
    /// with a separate layer (a visual effect, a glass material) can come out
    /// flat.
    @MainActor
    public enum WindowScreenshot {
        /// The window with its title bar and toolbar: the frame view, the
        /// content view's superview.
        public static func png(of window: NSWindow) -> Data? {
            guard let view = window.contentView?.superview ?? window.contentView else { return nil }
            return png(of: view)
        }

        /// A PNG of `view` at its pixels, made smaller until it fits in the
        /// server's 8 MiB (`FeedbackPayload.fittedScreenshot`).
        public static func png(of view: NSView) -> Data? {
            let bounds = view.bounds
            guard bounds.width >= 1, bounds.height >= 1,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: bounds)
            else { return nil }
            view.cacheDisplay(in: bounds, to: bitmap)
            // In sRGB, the colour space of a PNG with no profile.
            let picture = bitmap.converting(to: .sRGB, renderingIntent: .default) ?? bitmap
            return FeedbackPayload.fittedScreenshot { scale in
                scale == 1 ? picture.representation(using: .png, properties: [:]) : scaled(picture, by: scale)
            }
        }

        private static func scaled(_ bitmap: NSBitmapImageRep, by scale: Double) -> Data? {
            let width = max(1, Int((Double(bitmap.pixelsWide) * scale).rounded()))
            let height = max(1, Int((Double(bitmap.pixelsHigh) * scale).rounded()))
            guard let smaller = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
            ), let context = NSGraphicsContext(bitmapImageRep: smaller) else { return nil }
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            context.imageInterpolation = .high
            bitmap.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
            NSGraphicsContext.restoreGraphicsState()
            return smaller.representation(using: .png, properties: [:])
        }
    }

#else
    import UIKit

    /// A PNG of the app's own window, for a feedback report (MATRIX-331):
    /// `drawHierarchy` of the window, with the sheets that it shows.
    @MainActor
    public enum WindowScreenshot {
        /// A PNG of `window` at the screen's pixels, made smaller until it
        /// fits in the server's 8 MiB (`FeedbackPayload.fittedScreenshot`).
        public static func png(of window: UIWindow) -> Data? {
            let bounds = window.bounds
            guard bounds.width >= 1, bounds.height >= 1 else { return nil }
            let displayScale = max(1, window.traitCollection.displayScale)
            return FeedbackPayload.fittedScreenshot { scale in
                let format = UIGraphicsImageRendererFormat(for: window.traitCollection)
                format.scale = displayScale * scale
                let renderer = UIGraphicsImageRenderer(bounds: bounds, format: format)
                return renderer.pngData { _ in
                    _ = window.drawHierarchy(in: bounds, afterScreenUpdates: false)
                }
            }
        }
    }
#endif
