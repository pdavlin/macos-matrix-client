import SwiftUI

#if canImport(AppKit)
    public struct AttributedTextView: NSViewRepresentable {
        public let attributedString: NSAttributedString

        public init(attributedString: NSAttributedString) {
            self.attributedString = attributedString.trimmed.withBodyTextColor
        }

        public func makeNSView(context _: Context) -> LinkCursorTextField {
            let textField = LinkCursorTextField(labelWithAttributedString: attributedString)

            textField.isEditable = false
            textField.isSelectable = true
            textField.allowsEditingTextAttributes = true

            textField.lineBreakStrategy = .standard
            textField.lineBreakMode = .byWordWrapping
            textField.usesSingleLineMode = false

            return textField
        }

        public func updateNSView(_ textField: LinkCursorTextField, context _: Context) {
            if textField.attributedStringValue != attributedString {
                textField.attributedStringValue = attributedString
            }
        }

        public func sizeThatFits(_ proposal: ProposedViewSize, nsView textField: LinkCursorTextField, context _: Context) -> CGSize? {
            guard let width = proposal.width, width > 0, width != .infinity else { return nil }
            return Self.fittingSize(of: textField, width: width)
        }

        /// The size of the field's text in `width`, at which the field lays
        /// out every line it measured.
        ///
        /// When one paragraph style covers all of the string, as a block
        /// quote's style does, the label cell leaves the style's head indent
        /// out of the width it measures. At that width the indented lines
        /// wrap again, and the field draws more lines than its height holds
        /// (MATRIX-192). So a string with an indent gets the indent added to
        /// the width. It keeps that width only if the cell lays out the
        /// measured height there. Else it gets all of `width`, the width the
        /// height was measured at.
        static func fittingSize(of textField: NSTextField, width: CGFloat) -> CGSize? {
            guard let cell = textField.cell else { return nil }
            func measure(_ width: CGFloat) -> CGSize {
                textField.preferredMaxLayoutWidth = width
                let size = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: CGFloat.greatestFiniteMagnitude))
                return CGSize(width: ceil(size.width), height: ceil(size.height))
            }

            let size = measure(width)
            let indent = textField.attributedStringValue.largestHeadIndent
            guard indent > 0 else { return size }

            let indented = min(width, ceil(size.width + indent))
            if indented < width, measure(indented).height <= size.height {
                return CGSize(width: indented, height: size.height)
            }
            textField.preferredMaxLayoutWidth = width
            return CGSize(width: width, height: size.height)
        }
    }

#elseif canImport(UIKit)
    /// The iOS twin of the AppKit view above, with the same public API. A
    /// non-editable `UITextView` keeps the text selectable and its links tappable,
    /// which a `UILabel` cannot do.
    ///
    /// A tap on a link goes to the environment's `openURL` (MATRIX-257), as a
    /// link of a SwiftUI `Text` does. The app's action opens a Matrix link in
    /// the app; the default action opens the link outside, as the text view
    /// did before.
    public struct AttributedTextView: UIViewRepresentable {
        public let attributedString: NSAttributedString

        public init(attributedString: NSAttributedString) {
            self.attributedString = attributedString.trimmed.withBodyTextColor
        }

        public func makeCoordinator() -> LinkTapDelegate {
            LinkTapDelegate()
        }

        public func makeUIView(context: Context) -> UITextView {
            let textView = UITextView()
            context.coordinator.openURL = context.environment.openURL
            textView.delegate = context.coordinator
            textView.attributedText = attributedString

            textView.isEditable = false
            textView.isSelectable = true
            textView.isScrollEnabled = false

            textView.backgroundColor = .clear
            textView.textContainerInset = .zero
            textView.textContainer.lineFragmentPadding = 0
            textView.textContainer.lineBreakMode = .byWordWrapping

            return textView
        }

        public func updateUIView(_ textView: UITextView, context: Context) {
            context.coordinator.openURL = context.environment.openURL
            if textView.attributedText != attributedString {
                textView.attributedText = attributedString
            }
        }

        public func sizeThatFits(_ proposal: ProposedViewSize, uiView textView: UITextView, context _: Context) -> CGSize? {
            guard let width = proposal.width, width > 0, width != .infinity else { return nil }

            let size = textView.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
            return CGSize(width: ceil(size.width), height: ceil(size.height))
        }
    }

    /// Sends a tap on a link of `AttributedTextView` to the SwiftUI
    /// `openURL` action of the view's environment (MATRIX-257). Any other
    /// text item keeps the text view's own action.
    @MainActor
    public final class LinkTapDelegate: NSObject, UITextViewDelegate {
        var openURL: OpenURLAction?

        public func textView(_: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case let .link(url) = textItem.content, let openURL else { return defaultAction }
            return UIAction { _ in openURL(url) }
        }
    }
#endif

extension NSAttributedString {
    /// The string without leading and trailing whitespace.
    ///
    /// The range is in UTF-16 units, which is what `NSRange` counts. A count
    /// of `Character`s is shorter by one for each emoji outside the BMP, and
    /// cut that many units off the end (MATRIX-162).
    var trimmed: NSAttributedString {
        let text = string as NSString
        let nonWhitespaces = CharacterSet.whitespacesAndNewlines.inverted
        let first = text.rangeOfCharacter(from: nonWhitespaces)
        let last = text.rangeOfCharacter(from: nonWhitespaces, options: .backwards)
        guard first.location != NSNotFound, last.location != NSNotFound else {
            return self
        }
        let end = last.location + last.length
        return attributedSubstring(from: NSRange(location: first.location, length: end - first.location))
    }

    /// The color of body text that has no color of its own. It resolves
    /// when the text draws, so it follows light and dark mode.
    #if canImport(AppKit)
        static var bodyTextColor: NSColor { .labelColor }
    #else
        static var bodyTextColor: UIColor { .label }
    #endif

    /// The color of secondary text, such as a Slack attachment's footer and
    /// field titles (MATRIX-340). It resolves when the text draws.
    #if canImport(AppKit)
        static var secondaryTextColor: NSColor { .secondaryLabelColor }
    #else
        static var secondaryTextColor: UIColor { .secondaryLabel }
    #endif

    /// The string with `bodyTextColor` on each run that has no
    /// `.foregroundColor` (MATRIX-204).
    ///
    /// A label draws such a run in its own text color. A click on the text
    /// starts the field editor, which draws the same run in black, so the
    /// text could not be read in dark mode. Runs with a color of their own
    /// (links, mentions, block quotes) keep it.
    var withBodyTextColor: NSAttributedString {
        withTextColor(Self.bodyTextColor)
    }

    /// The string with `color` on each run that has no `.foregroundColor`.
    /// Runs with a color of their own keep it.
    #if canImport(AppKit)
        func withTextColor(_ color: NSColor) -> NSAttributedString {
            withForegroundColor(color)
        }
    #else
        func withTextColor(_ color: UIColor) -> NSAttributedString {
            withForegroundColor(color)
        }
    #endif

    private func withForegroundColor(_ color: Any) -> NSAttributedString {
        var missing: [NSRange] = []
        enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: length)) { value, range, _ in
            if value == nil { missing.append(range) }
        }
        guard !missing.isEmpty else { return self }
        let output = NSMutableAttributedString(attributedString: self)
        for range in missing {
            output.addAttribute(.foregroundColor, value: color, range: range)
        }
        return output
    }

    /// The largest head indent of the string's paragraphs, first lines
    /// included. Zero for a string with no indent.
    var largestHeadIndent: CGFloat {
        var largest: CGFloat = 0
        enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: length)) { value, _, _ in
            guard let style = value as? NSParagraphStyle else { return }
            largest = max(largest, style.headIndent, style.firstLineHeadIndent)
        }
        return largest
    }
}
