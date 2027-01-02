import MessageFormatting
import SwiftUI
import Tokens
import UIKit
import XCTest

/// MATRIX-343: an HTML body draws at the timeline text size, as a plain body
/// does, at each text size of the iOS Settings app.
///
/// ZMarkupParser scales each font with `UIFontMetrics.default`. At the text
/// size "Medium", one step below the default, a 13 pt body drew at 12 pt.
///
/// Neither the current traits nor the application's text size moves
/// `UIFontMetrics.default` in a test. So `withFontMetrics` replaces the method
/// that the parser calls with the public one that takes the text size.
@MainActor
final class HTMLBodyFontSizeTests: XCTestCase {
    private static let textSizes: [UIContentSizeCategory] = [
        .extraSmall, .medium, .large, .extraExtraExtraLarge, .accessibilityExtraExtraExtraLarge,
    ]
    private static let baseSizes: [CGFloat] = [8, 13, 15, 24]

    private static let line = "I don't think it's late"
    private static let paragraph = String(repeating: "I don't think it's late, so let's go. ", count: 8)
        .trimmingCharacters(in: .whitespaces)

    /// The HTML of `text` with no markup, with an entity, and with simple tags.
    private static func bodies(of text: String) -> [String] {
        [
            text,
            text.replacingOccurrences(of: "'", with: "&#39;"),
            "<p>\(text)</p>",
            text.replacingOccurrences(of: "late", with: "<a href=\"https://example.com\">late</a>"),
        ]
    }

    /// The replaced method does what the Settings app does, or the tests below
    /// prove nothing.
    func testTheTextSizeScalesAFont() {
        let font = UIFont.systemFont(ofSize: 13)
        withTextSize(.medium) { XCTAssertEqual(UIFontMetrics.default.scaledFont(for: font).pointSize, 12) }
        withTextSize(.large) { XCTAssertEqual(UIFontMetrics.default.scaledFont(for: font).pointSize, 13) }
    }

    func testEachRunHasTheBaseSizeAndItsLineHeight() {
        forEachSize { textSize, base in
            let expected = UIFont.systemFont(ofSize: base)
            for html in Self.bodies(of: Self.line) + ["<strong>it&#39;s</strong> <em>late</em>"] {
                for font in fonts(of: html, base: base) {
                    XCTAssertEqual(font.pointSize, base, "\(html) at \(textSize.rawValue)")
                    XCTAssertEqual(font.lineHeight, expected.lineHeight, accuracy: 0.01, "\(html) at \(textSize.rawValue)")
                }
            }
        }
    }

    /// One line and a wrapped text. This is the height that the timeline
    /// measures for the row.
    func testAnHTMLBodyIsAsTallAsThePlainBody() {
        forEachSize { textSize, base in
            for text in [Self.line, Self.paragraph] {
                let plain = height(of: body(text, html: nil, base: base))
                for html in Self.bodies(of: text) {
                    XCTAssertEqual(
                        height(of: body(text, html: html, base: base)), plain, accuracy: 1,
                        "\(html) at \(base) pt and \(textSize.rawValue)"
                    )
                }
            }
        }
    }

    /// The text view draws all its lines in the height that was measured.
    func testTheDrawnHeightIsTheMeasuredHeight() throws {
        try forEachSize { textSize, base in
            let html = Self.bodies(of: Self.paragraph)[1]
            let host = UIHostingController(rootView: body(Self.paragraph, html: html, base: base))
            host.safeAreaRegions = []
            let measured = height(of: body(Self.paragraph, html: html, base: base))
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: measured))
            window.rootViewController = host
            window.isHidden = false
            defer { window.isHidden = true }
            window.layoutIfNeeded()
            let textView = try XCTUnwrap(Self.textView(in: host.view))
            let drawn = textView.sizeThatFits(CGSize(width: textView.bounds.width, height: .greatestFiniteMagnitude)).height
            XCTAssertEqual(textView.bounds.height, measured, accuracy: 0.5, "\(base) pt at \(textSize.rawValue)")
            XCTAssertEqual(ceil(drawn), measured, accuracy: 0.5, "\(base) pt at \(textSize.rawValue)")
        }
    }

    /// Headings and code keep the size that they have at the default text
    /// size, where the parser rounds a font to whole points.
    func testHeadingsAndCodeKeepTheirSizeAtTheDefaultTextSize() {
        let scales: [(String, CGFloat)] = [
            ("h1", TypographyToken.heading1Scale), ("h2", TypographyToken.heading2Scale),
            ("h3", TypographyToken.heading3Scale), ("h4", TypographyToken.heading4Scale),
            ("h5", TypographyToken.bodyScale), ("h6", TypographyToken.bodyScale), ("code", TypographyToken.bodyScale),
        ]
        let large = UITraitCollection(preferredContentSizeCategory: .large)
        for base in TypographyToken.minBaseFontSize ... TypographyToken.maxBaseFontSize {
            for (tag, scale) in scales {
                let size = CGFloat(base) * scale
                let expected = UIFontMetrics.default.scaledFont(for: .systemFont(ofSize: size), compatibleWith: large).pointSize
                for textSize in Self.textSizes {
                    withTextSize(textSize) {
                        let found = fonts(of: "<\(tag)>it&#39;s</\(tag)>", base: CGFloat(base)).map(\.pointSize)
                        XCTAssertEqual(Set(found), [expected], "\(tag) at \(base) pt and \(textSize.rawValue)")
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func forEachSize(_ check: (UIContentSizeCategory, CGFloat) throws -> Void) rethrows {
        for textSize in Self.textSizes {
            for base in Self.baseSizes {
                try withTextSize(textSize) { try check(textSize, base) }
            }
        }
    }

    /// Also makes the key of the parser's cache new, because the cache holds
    /// renders of other text sizes. The comment adds no text.
    private func withTextSize(_ textSize: UIContentSizeCategory, _ body: () throws -> Void) rethrows {
        cacheKey = "<!--\(textSize.rawValue)-->"
        try withFontMetrics(at: textSize, body)
    }

    private var cacheKey = ""

    private func fonts(of html: String, base: CGFloat) -> [UIFont] {
        let string = parseFormattedBody(html + cacheKey, baseFontSize: base)
        var fonts: [UIFont] = []
        string.enumerateAttribute(.font, in: NSRange(location: 0, length: string.length)) { value, range, _ in
            guard let font = value as? UIFont else {
                XCTAssertEqual(string.attributedSubstring(from: range).string, "\n", "text with no font in \(html)")
                return
            }
            fonts.append(font)
        }
        XCTAssertFalse(fonts.isEmpty)
        return fonts
    }

    private func body(_ text: String, html: String?, base: CGFloat) -> some View {
        MessageTextBody(
            rawBody: text,
            htmlBody: html.map { $0 + cacheKey },
            jumboEmoji: nil,
            imageLoader: nil,
            marksMusicLinks: false
        )
        .font(.system(size: base))
        .environment(\.timelineTypography, TimelineTypography(base: base))
        .frame(width: 390, alignment: .leading)
    }

    private func height(of view: some View) -> CGFloat {
        UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: 390, height: CGFloat.greatestFiniteMagnitude)).height
    }

    private static func textView(in view: UIView) -> UITextView? {
        if let textView = view as? UITextView { return textView }
        return view.subviews.lazy.compactMap { Self.textView(in: $0) }.first
    }
}

@MainActor
extension XCTestCase {
    /// Runs `body` with `UIFontMetrics` at a text size of the Settings app.
    func withFontMetrics(at textSize: UIContentSizeCategory, _ body: () throws -> Void) rethrows {
        let traits = UITraitCollection(preferredContentSizeCategory: textSize)
        let selector = #selector(UIFontMetrics.scaledFont(for:) as (UIFontMetrics) -> (UIFont) -> UIFont)
        guard let method = class_getInstanceMethod(UIFontMetrics.self, selector) else {
            XCTFail("no scaledFont(for:)")
            return
        }
        let scale: @convention(block) (UIFontMetrics, UIFont) -> UIFont = { metrics, font in
            metrics.scaledFont(for: font, compatibleWith: traits)
        }
        let replacement = imp_implementationWithBlock(scale)
        let original = method_setImplementation(method, replacement)
        defer {
            method_setImplementation(method, original)
            imp_removeBlock(replacement)
        }
        try body()
    }
}
