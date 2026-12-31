import Foundation

/// A strict reader of the HTML body of a mautrix-slack message as the app
/// gets it (MATRIX-340). It reads a body into a tree of elements, so the
/// attachment split can match the tags exactly.
///
/// The app gets the body after the SDK's sanitizer (matrix-sdk-ui
/// `timeline/event_item/content/message.rs`, ruma-html `sanitize_html` in
/// `HtmlSanitizerMode::Compat`), which parses the bridge's HTML with
/// html5ever and serializes it again. That output is well-formed.
///
/// It is no HTML parser. It reads only well-formed HTML: each element that
/// is not void has its end tag, and end tags close in order. The one
/// exception is the bridge's own, in a body that the sanitizer did not
/// serialize: a `<tr>` that the bridge leaves open before `</table>` (an odd
/// short field at the end). A comment, a `<` that starts no tag, nesting
/// deeper than `maximumDepth`, or any other fault makes the read fail, and
/// the body then renders as before.
enum SlackHTML {
    /// One node of the tree. The ranges are in the read string.
    enum Node: Equatable {
        case text(Range<String.Index>)
        /// A void tag (`<br>`, `<img>`, `<hr>`, `<wbr>`) or a self-closed tag.
        case void(name: String, range: Range<String.Index>)
        case element(Element)

        var range: Range<String.Index> {
            switch self {
            case let .text(range): range
            case let .void(name: _, range: range): range
            case let .element(element): element.outer
            }
        }

        var isText: Bool {
            if case .text = self { return true }
            return false
        }

        /// The element, if this node is an element named `name`.
        func element(named name: String) -> Element? {
            guard case let .element(element) = self, element.name == name else { return nil }
            return element
        }

        /// True for a void tag named `name`.
        func isVoid(named name: String) -> Bool {
            guard case let .void(name: own, range: _) = self else { return false }
            return own == name
        }
    }

    struct Element: Equatable {
        /// The tag name, in lower case.
        let name: String
        /// From the `<` of the start tag to the `>` of the end tag.
        let outer: Range<String.Index>
        /// Between the start tag and the end tag.
        let inner: Range<String.Index>
        let children: [Node]

        /// True if this element or an element under it is named one of
        /// `names`.
        func contains(anyOf names: Set<String>) -> Bool {
            children.contains { child in
                guard case let .element(element) = child else { return false }
                return names.contains(element.name) || element.contains(anyOf: names)
            }
        }
    }

    fileprivate static let voidNames: Set<String> = ["br", "img", "hr", "wbr"]

    /// The deepest nesting that the read accepts. The tree is read and
    /// released by recursion, so a limit keeps the stack small. The
    /// sanitizer removes elements deeper than 100.
    static let maximumDepth = 64

    /// The top-level nodes of `html`, or nil if it is not well-formed.
    static func parse(_ html: String) -> [Node]? {
        var reader = Reader(html: html)
        return reader.read()
    }

    private struct OpenElement {
        let name: String
        let start: String.Index
        let innerStart: String.Index
        var children: [Node] = []
    }

    private struct Reader {
        let html: String
        let bytes: String.UTF8View
        var stack: [OpenElement] = []
        var top: [Node] = []

        init(html: String) {
            self.html = html
            bytes = html.utf8
        }

        mutating func read() -> [Node]? {
            var index = bytes.startIndex
            var textStart = index
            while index < bytes.endIndex {
                guard bytes[index] == UInt8(ascii: "<") else {
                    index = bytes.index(after: index)
                    continue
                }
                if textStart < index { append(.text(textStart ..< index)) }
                guard let end = readTag(at: index) else { return nil }
                index = end
                textStart = index
            }
            if textStart < index { append(.text(textStart ..< index)) }
            return stack.isEmpty ? top : nil
        }

        private mutating func append(_ node: Node) {
            if stack.isEmpty {
                top.append(node)
            } else {
                stack[stack.count - 1].children.append(node)
            }
        }

        /// Reads the tag at `start`, the index of its `<`, and returns the
        /// index after its `>`, or nil for a fault.
        private mutating func readTag(at start: String.Index) -> String.Index? {
            var index = bytes.index(after: start)
            guard index < bytes.endIndex else { return nil }
            let isEnd = bytes[index] == UInt8(ascii: "/")
            if isEnd { index = bytes.index(after: index) }
            let nameStart = index
            while index < bytes.endIndex, Self.isNameByte(bytes[index]) {
                index = bytes.index(after: index)
            }
            guard nameStart < index, Self.isLetter(bytes[nameStart]) else { return nil }
            let name = String(html[nameStart ..< index]).lowercased()
            guard let close = closingBracket(from: index, isEnd: isEnd) else { return nil }
            let after = bytes.index(after: close.index)
            if isEnd {
                return end(name, start: start, after: after) ? after : nil
            }
            if close.selfClosed || SlackHTML.voidNames.contains(name) {
                append(.void(name: name, range: start ..< after))
            } else {
                stack.append(OpenElement(name: name, start: start, innerStart: after))
                guard stack.count <= SlackHTML.maximumDepth else { return nil }
            }
            return after
        }

        /// The `>` that ends a tag, past its attributes and their quoted
        /// values, and whether a `/` comes just before it.
        private func closingBracket(from start: String.Index, isEnd: Bool) -> (index: String.Index, selfClosed: Bool)? {
            var index = start
            var quote: UInt8?
            var lastNonSpace: UInt8?
            while index < bytes.endIndex {
                let byte = bytes[index]
                if let open = quote {
                    if byte == open { quote = nil }
                } else if byte == UInt8(ascii: ">") {
                    return (index, !isEnd && lastNonSpace == UInt8(ascii: "/"))
                } else if byte == UInt8(ascii: "<") {
                    return nil
                } else if byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                    // An end tag has no attributes.
                    guard !isEnd else { return nil }
                    quote = byte
                }
                if !Self.isSpace(byte) { lastNonSpace = byte }
                index = bytes.index(after: index)
            }
            return nil
        }

        /// Closes the open element `name` at the end tag from `start` to
        /// `after`. False for an end tag that closes no open element in order.
        private mutating func end(_ name: String, start: String.Index, after: String.Index) -> Bool {
            // The bridge leaves the last row of an odd field count open.
            if name == "table", stack.last?.name == "tr", stack.count >= 2, stack[stack.count - 2].name == "table" {
                finish(end: start, after: start)
            }
            guard stack.last?.name == name else { return false }
            finish(end: start, after: after)
            return true
        }

        /// Pops the open element: its inner range ends at `end`, its outer
        /// range at `after`.
        private mutating func finish(end: String.Index, after: String.Index) {
            guard let open = stack.popLast() else { return }
            append(.element(Element(
                name: open.name,
                outer: open.start ..< after,
                inner: open.innerStart ..< end,
                children: open.children
            )))
        }

        private static func isLetter(_ byte: UInt8) -> Bool {
            (UInt8(ascii: "a") ... UInt8(ascii: "z")).contains(byte | 0x20)
        }

        private static func isNameByte(_ byte: UInt8) -> Bool {
            isLetter(byte) || (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-")
        }

        private static func isSpace(_ byte: UInt8) -> Bool {
            byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\t") || byte == UInt8(ascii: "\r")
        }
    }

    /// `text` with the entities that Go's `html.EscapeString` writes, and the
    /// other common ones, read back: `&lt;`, `&gt;`, `&amp;`, `&quot;`,
    /// `&apos;`, and decimal or hexadecimal `&#…;`. Any other `&` stays.
    static func unescape(_ text: Substring) -> String {
        guard text.contains("&") else { return String(text) }
        var output = ""
        var rest = text[...]
        while let amp = rest.firstIndex(of: "&") {
            output += rest[..<amp]
            let tail = rest[amp...]
            let semicolon = tail.prefix(12).firstIndex(of: ";")
            if let semicolon, let character = character(of: tail[tail.index(after: amp) ..< semicolon]) {
                output.append(character)
                rest = tail[tail.index(after: semicolon)...]
            } else {
                output.append("&")
                rest = tail.dropFirst()
            }
        }
        output += rest
        return output
    }

    private static func character(of entity: Substring) -> Character? {
        switch entity {
        case "lt": return "<"
        case "gt": return ">"
        case "amp": return "&"
        case "quot": return "\""
        case "apos": return "'"
        default:
            guard entity.first == "#" else { return nil }
            let digits = entity.dropFirst()
            let value: UInt32? = if digits.first == "x" || digits.first == "X" {
                UInt32(digits.dropFirst(), radix: 16)
            } else {
                UInt32(digits, radix: 10)
            }
            return value.flatMap(Unicode.Scalar.init).map(Character.init)
        }
    }
}
