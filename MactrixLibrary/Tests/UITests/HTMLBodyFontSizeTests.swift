import AppKit
import MessageFormatting
import SwiftUI
import Testing
import Tokens

/// MATRIX-343: on the Mac, an HTML body with no markup, an entity, or simple
/// tags has the font size and the height of the plain body. The iOS twin is
/// `MactrixiOSTests/HTMLBodyFontSizeTests`, where the parser scaled the font.
@MainActor
struct HTMLBodyFontSizeTests {
    private static let line = "I don't think it's late"
    /// Fixed lines and no wrapped text: a text field insets its text, so a
    /// long line can wrap at another word than in a SwiftUI `Text`.
    private static let lines = [line, line, line].joined(separator: "\n")

    private func bodies(of text: String) -> [String] {
        let html = text.replacingOccurrences(of: "\n", with: "<br>")
        // A <br> in a <p> gets the paragraph spacing, so only one line has a <p>.
        return [html, html.replacingOccurrences(of: "'", with: "&#39;")] + (text == Self.line ? ["<p>\(html)</p>"] : [])
    }

    private func height(_ text: String, html: String?, base: CGFloat) -> CGFloat {
        let view = MessageTextBody(rawBody: text, htmlBody: html, jumboEmoji: nil, imageLoader: nil, marksMusicLinks: false)
            .font(.system(size: base))
            .environment(\.timelineTypography, TimelineTypography(base: base))
            .frame(width: 390, alignment: .leading)
        return NSHostingController(rootView: view).view.fittingSize.height
    }

    @Test(arguments: [8, 13, 15, 24] as [CGFloat])
    func anHTMLBodyHasTheSizeAndTheHeightOfThePlainBody(base: CGFloat) {
        for text in [Self.line, Self.lines] {
            let plain = height(text, html: nil, base: base)
            for html in bodies(of: text) {
                let string = parseFormattedBody(html, baseFontSize: base)
                string.enumerateAttribute(.font, in: NSRange(location: 0, length: string.length)) { value, range, _ in
                    // The line end that the parser adds after a <p> has no
                    // font, and the view trims it.
                    guard value != nil || string.attributedSubstring(from: range).string != "\n" else { return }
                    #expect((value as? NSFont)?.pointSize == base)
                }
                #expect(abs(height(text, html: html, base: base) - plain) <= 1, "\(html) at \(base) pt")
            }
        }
    }
}
