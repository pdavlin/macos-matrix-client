import Foundation

/// The choices of the Songlink prompt before a send (MATRIX-179).
public enum MusicLinkSendChoice: Equatable, Sendable {
    /// Send with each Apple Music song or album link replaced by its
    /// Songlink URL.
    case songLink
    /// Send the text as the user wrote it.
    case asWritten
    /// Send nothing. The text stays in the composer.
    case cancel
}

/// The Apple Music song and album links in a message that the user is about
/// to send, and the text with their Songlink URLs (MATRIX-179).
///
/// A draft with no such link has no value (`init?(draftText:)` is nil), and
/// the composer sends at once as before. The rules:
///
/// - A link is an `http` or `https` URL in the text: bare, in `<…>`, or the
///   target or the text of a Markdown link. Trailing `.,;:!?*_~` is not part
///   of it.
/// - Each link that `AppleMusicLink.classify` accepts is replaced. A
///   playlist, an artist, or any other link stays as written, also in the
///   same message.
/// - Only the URL changes. The text around it, and the text of a Markdown
///   link (`[my song](…)`), stay.
/// - The Songlink URL comes from the link alone, so there is no request and
///   no wait: every accepted link has its replacement at once.
public struct OutboundMusicLinks: Equatable, Sendable, Identifiable {
    /// One Apple Music link in the text.
    public struct Replacement: Equatable, Sendable {
        /// The link as written.
        public let original: String
        /// The link's song or album and Songlink URL.
        public let link: AppleMusicLink
        /// Where the link is in `draftText`.
        let range: Range<String.Index>
    }

    /// The text the user is about to send.
    public let draftText: String
    /// The Apple Music song and album links of `draftText`, in text order.
    /// Never empty.
    public let replacements: [Replacement]

    public var id: String {
        draftText
    }

    /// The Apple Music song and album links of `draftText`, or nil when it
    /// has none.
    public init?(draftText: String) {
        // Most messages have no Apple Music link: skip the scan for them.
        guard draftText.range(of: "music.apple.com", options: .caseInsensitive) != nil else { return nil }
        let replacements = Self.links(in: draftText).compactMap { range -> Replacement? in
            let original = String(draftText[range])
            return AppleMusicLink.classify(original).map { Replacement(original: original, link: $0, range: range) }
        }
        guard !replacements.isEmpty else { return nil }
        self.draftText = draftText
        self.replacements = replacements
    }

    /// `draftText` with each link replaced by its Songlink URL.
    public var convertedText: String {
        var text = draftText
        // From the end, so each earlier range stays valid.
        for replacement in replacements.reversed() {
            text.replaceSubrange(replacement.range, with: replacement.link.songLinkURL.absoluteString)
        }
        return text
    }

    /// The text to send for `choice`, or nil for `.cancel`.
    public func outgoingText(for choice: MusicLinkSendChoice) -> String? {
        switch choice {
        case .songLink: convertedText
        case .asWritten: draftText
        case .cancel: nil
        }
    }

    // MARK: - Link scan

    /// The ranges of the URLs in `text`.
    static func links(in text: String) -> [Range<String.Index>] {
        guard let urlPattern else { return [] }
        let matches = urlPattern.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let link = text[range].reversed().drop { trailingPunctuation.contains($0) }
            return link.isEmpty ? nil : range.lowerBound ..< text.index(range.lowerBound, offsetBy: link.count)
        }
    }

    /// An `http` or `https` URL up to white space or a character that ends a
    /// Markdown link or an autolink. The pattern is a literal, so it always
    /// compiles; a test checks it.
    private static let urlPattern = try? NSRegularExpression(
        pattern: #"https?://[^\s<>()\[\]"'`]+"#,
        options: [.caseInsensitive]
    )

    /// Characters that end a sentence or close emphasis, not a URL.
    private static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", "*", "_", "~"]
}
