import Foundation

/// The links of a message that get a fetched link preview card (MATRIX-341):
/// the device reads the page's metadata, because the sender bundled no
/// preview for the link.
///
/// Rules, in this order:
/// - The links are the `href` targets of the HTML body, in document order,
///   or the URLs in the plain body when the message has no HTML body. A body
///   with Slack attachments (MATRIX-340) gives only the links of the body
///   before them: an attachment is a card already.
/// - Only an `http` or `https` link with a host. An `mxc` URI and any other
///   scheme are no link here.
/// - Skipped: a matrix.to link (the one web form of a Matrix link that the
///   SDK's `parseMatrixEntityFrom(uri:)` reads), a web client's Matrix
///   permalink (a fragment that starts with `/room/` or `/user/`), a music
///   link (`MusicLink`, `AppleMusicLink`: it has its own treatment), a link
///   that a bundled card is for, and a host that `isBlockedHost` refuses.
/// - Distinct by `key(for:)`, then the first `maxLinks`, less one for each
///   bundled card: a message shows at most `maxLinks` cards in all.
///
/// Pure: no request, no SDK. The row's height fingerprint holds the answer
/// (`TimelineRowHeightFingerprint.fetchableLinks`), so the measure and the
/// drawn row ask the store for the same links.
public enum LinkPreviewLinks {
    /// The most cards a message shows, bundled and fetched together.
    public static let maxLinks = LinkPreviewParser.maxCards

    /// The links of a message body that get a fetched card, in order.
    ///
    /// - Parameters:
    ///   - body: The body of the row's height fingerprint. Only a `text`,
    ///     `notice` or `emote` body has links here.
    ///   - bundled: The bundled cards of the message.
    public static func links(in body: MessageBodyGeometry, bundled: [LinkPreviewCard]) -> [URL] {
        guard ["text", "notice", "emote"].contains(body.variant) else { return [] }
        let limit = maxLinks - bundled.count
        guard limit > 0 else { return [] }
        let html = body.slackAttachments?.mainHTML ?? body.formattedText
        // Cheap for most rows: a body with no "http" has no link.
        guard (html ?? body.text).range(of: "http", options: .caseInsensitive) != nil else { return [] }
        let candidates = html.map(HTMLLinks.links(in:)) ?? HTMLLinks.plainLinks(in: body.text)
        let bundledKeys = Set(bundled.flatMap(\.linkKeys))
        var keys = Set<String>()
        var links: [URL] = []
        for candidate in candidates {
            guard let url = fetchableURL(candidate), let key = key(for: url), let sameLink = sameLinkKey(for: url),
                  !bundledKeys.contains(sameLink), keys.insert(key).inserted
            else { continue }
            links.append(url)
            if links.count == limit { break }
        }
        return links
    }

    /// The link as a URL if it can get a fetched card, by every rule but
    /// the bundled cards and the count.
    public static func fetchableURL(_ string: String) -> URL? {
        guard let components = URLComponents(string: string.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = components.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = components.host, !host.isEmpty, !isBlockedHost(host),
              let url = components.url
        else { return nil }
        if isMatrixPermalink(host: host, fragment: components.fragment) {
            return nil
        }
        if MusicLink.classify(url) != nil || AppleMusicLink.classify(url) != nil {
            return nil
        }
        return url
    }

    // MARK: - Keys

    /// The cache key of a link (MATRIX-341): a lowercase scheme and host, the
    /// port if the link has one, the path (an empty path is "/") and the
    /// query as the link has them, and no user and no fragment. The query
    /// stays: a video page is a query (`watch?v=`). Nil for a link with no
    /// scheme or host.
    public static func key(for url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              let host = components.percentEncodedHost?.lowercased(), !host.isEmpty
        else { return nil }
        let port = components.port.map { ":\($0)" } ?? ""
        let path = components.percentEncodedPath.isEmpty ? "/" : components.percentEncodedPath
        let query = components.percentEncodedQuery.map { "?\($0)" } ?? ""
        return "\(scheme)://\(host)\(port)\(path)\(query)"
    }

    /// The key that finds the same page under a small change of the link:
    /// no scheme, no "www.", no trailing slash, the query kept. A bundled
    /// card's matched link can have no scheme (MSC4095), so the two sides
    /// compare by this key.
    static func sameLinkKey(for url: URL) -> String? {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              var host = components.percentEncodedHost?.lowercased(), !host.isEmpty
        else { return nil }
        if host.hasPrefix("www.") {
            host.removeFirst(4)
        }
        var path = components.percentEncodedPath
        while path.hasSuffix("/") {
            path.removeLast()
        }
        let port = components.port.map { ":\($0)" } ?? ""
        let query = components.percentEncodedQuery.map { "?\($0)" } ?? ""
        return "\(host)\(port)\(path)\(query)"
    }

    /// `sameLinkKey` of a link as a sender wrote it: with "https://" first
    /// when it has no scheme.
    static func sameLinkKey(forWritten link: String) -> String? {
        let text = link.trimmingCharacters(in: .whitespacesAndNewlines)
        let absolute = text.contains("://") ? text : "https://\(text)"
        return URL(string: absolute).flatMap(sameLinkKey(for:))
    }

    // MARK: - Hosts

    /// True for a host that the device must not ask: an IP address in a
    /// private, shared (100.64.0.0/10), loopback, link-local or unspecified
    /// range, `localhost` and its subdomains, a `.local` name, a name with
    /// no dot, and a host that is not a valid name or address. The test is
    /// on the host as written: a public name that resolves to a private
    /// address is not caught here.
    public static func isBlockedHost(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        while host.hasSuffix(".") {
            host.removeLast()
        }
        guard !host.isEmpty else { return true }
        if host.contains(":") {
            return isBlockedIPv6(host)
        }
        if let address = ipv4Address(host) {
            return isBlockedIPv4(address)
        }
        if host == "localhost" || host.hasSuffix(".localhost") || host.hasSuffix(".local") {
            return true
        }
        return !host.contains(".")
    }

    /// The address of an IPv4 literal in any form that the system resolver
    /// takes (`inet_aton`: "127.1", "0x7f.0.0.1"), or nil for a name.
    static func ipv4Address(_ host: String) -> UInt32? {
        guard host.allSatisfy({ $0.isASCII && ($0.isHexDigit || $0 == "." || $0 == "x") }) else { return nil }
        var address = in_addr()
        guard inet_aton(host, &address) != 0 else { return nil }
        return UInt32(bigEndian: address.s_addr)
    }

    static func isBlockedIPv4(_ address: UInt32) -> Bool {
        let ranges: [(base: UInt32, prefix: UInt32)] = [
            (0x0000_0000, 8), // 0.0.0.0/8, this network
            (0x0A00_0000, 8), // 10.0.0.0/8, private
            (0x6440_0000, 10), // 100.64.0.0/10, shared (carrier NAT, Tailscale)
            (0x7F00_0000, 8), // 127.0.0.0/8, loopback
            (0xA9FE_0000, 16), // 169.254.0.0/16, link-local
            (0xAC10_0000, 12), // 172.16.0.0/12, private
            (0xC0A8_0000, 16), // 192.168.0.0/16, private
        ]
        return ranges.contains { range in
            let mask = UInt32.max << (32 - range.prefix)
            return address & mask == range.base
        }
    }

    /// True for an IPv6 literal in the loopback, unspecified, link-local,
    /// site-local or unique local range, for an IPv4-mapped or IPv4-compatible
    /// address that `isBlockedIPv4` blocks, and for a host with a colon that
    /// is no IPv6 address.
    static func isBlockedIPv6(_ host: String) -> Bool {
        // A zone ("fe80::1%en0") is link-local.
        guard !host.contains("%") else { return true }
        var address = in6_addr()
        guard inet_pton(AF_INET6, host, &address) == 1 else { return true }
        let bytes = withUnsafeBytes(of: &address) { Array($0) }
        if bytes[0] == 0xFE, bytes[1] & 0xC0 == 0x80 || bytes[1] & 0xC0 == 0xC0 {
            return true // fe80::/10 link-local, fec0::/10 site-local
        }
        if bytes[0] & 0xFE == 0xFC {
            return true // fc00::/7 unique local
        }
        if bytes[0 ..< 10].allSatisfy({ $0 == 0 }) {
            let mapped = bytes[10] == 0xFF && bytes[11] == 0xFF
            let compatible = bytes[10] == 0 && bytes[11] == 0
            if mapped || compatible {
                // ::, ::1, ::a.b.c.d and ::ffff:a.b.c.d.
                let ipv4 = bytes[12 ..< 16].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
                return compatible && ipv4 <= 1 || isBlockedIPv4(ipv4)
            }
        }
        return false
    }

    /// A Matrix permalink of the web: matrix.to, or a web client's link to a
    /// room or a user (Element: `https://app.element.io/#/room/!id:server`).
    static func isMatrixPermalink(host: String, fragment: String?) -> Bool {
        if host.lowercased() == "matrix.to" {
            return true
        }
        guard let fragment else { return false }
        return fragment.hasPrefix("/room/") || fragment.hasPrefix("/user/")
    }
}

extension LinkPreviewCard {
    /// The `sameLinkKey`s of the links this bundled card is for: its target
    /// and its matched link.
    var linkKeys: [String] {
        [LinkPreviewLinks.sameLinkKey(for: url), matchedLink.flatMap(LinkPreviewLinks.sameLinkKey(forWritten:))].compactMap(\.self)
    }
}

/// The `href` targets of the `<a>` tags of an HTML body.
enum HTMLLinks {
    /// The targets in document order, with their entities decoded, as the
    /// sender wrote them.
    static func hrefs(in html: String) -> [String] {
        guard let hrefPattern, html.range(of: "href", options: .caseInsensitive) != nil else { return [] }
        let text = html as NSString
        return hrefPattern.matches(in: html, range: NSRange(location: 0, length: text.length)).compactMap { match in
            let range = match.range(at: 1).location != NSNotFound ? match.range(at: 1) : match.range(at: 2)
            guard range.location != NSNotFound else { return nil }
            return decodingEntities(text.substring(with: range))
        }
    }

    /// The links of an HTML body in document order: the target of each
    /// `<a>` tag, and each bare `http` or `https` URL in the text outside
    /// the `<a>` tags, with its entities decoded. Nothing inside a `<code>`,
    /// a `<pre>` or a spoiler (`data-mx-spoiler`) counts: a code sample can
    /// hold a private API link, and a spoiler's card shows what it hides.
    static func links(in html: String) -> [String] {
        guard let tagPattern else { return [] }
        let text = html as NSString
        var links: [String] = []
        var insideLink = false
        /// The element that hides its content, and how deep its own name
        /// nests inside it.
        var hidden: (name: String, depth: Int)?
        var textStart = 0
        func scanText(upTo end: Int) {
            guard !insideLink, hidden == nil, end > textStart else { return }
            links += bareLinks(in: decodingEntities(text.substring(with: NSRange(location: textStart, length: end - textStart))))
        }
        for match in tagPattern.matches(in: html, range: NSRange(location: 0, length: text.length)) {
            scanText(upTo: match.range.location)
            textStart = match.range.location + match.range.length
            let tag = text.substring(with: match.range)
            guard let element = Tag(tag) else { continue }
            if var current = hidden {
                if element.name == current.name, !element.isSelfClosing {
                    current.depth += element.isClosing ? -1 : 1
                }
                hidden = current.depth > 0 ? current : nil
            } else if element.hidesContent {
                hidden = (element.name, 1)
            } else if element.name == "a", element.isClosing {
                insideLink = false
            } else if element.name == "a", !element.isSelfClosing {
                insideLink = true
                links += hrefs(in: tag)
            }
        }
        scanText(upTo: text.length)
        return links
    }

    /// The `http` and `https` URLs of a plain body, as `bareLinks(in:)`
    /// finds them, outside Markdown code: a fenced block (an open fence
    /// runs to the end) and an inline code span.
    static func plainLinks(in text: String) -> [String] {
        guard let codePattern else { return bareLinks(in: text) }
        let range = NSRange(text.startIndex..., in: text)
        return bareLinks(in: codePattern.stringByReplacingMatches(in: text, range: range, withTemplate: " "))
    }

    /// A fenced code block, or an inline code span on one line. The pattern
    /// is a literal, so it always compiles; a test checks it.
    static let codePattern = try? NSRegularExpression(pattern: "```[\\s\\S]*?(?:```|\\z)|`[^`\\n]+`")

    /// An HTML tag's name and form.
    private struct Tag {
        let name: String
        let isClosing: Bool
        let isSelfClosing: Bool
        /// `<code>`, `<pre>` or a spoiler: its content is not read.
        let hidesContent: Bool

        init?(_ tag: String) {
            guard let nameRange = tag.range(of: #"^</?\s*[A-Za-z][A-Za-z0-9]*"#, options: .regularExpression) else { return nil }
            let head = tag[nameRange]
            isClosing = head.hasPrefix("</")
            name = head.drop { $0 == "<" || $0 == "/" || $0.isWhitespace }.lowercased()
            isSelfClosing = tag.hasSuffix("/>")
            hidesContent = !isClosing && !isSelfClosing
                && (name == "code" || name == "pre" || tag.range(of: "data-mx-spoiler", options: .caseInsensitive) != nil)
        }
    }

    /// The `http` and `https` URLs in plain `text`, as the sender wrote
    /// them. `NSDataDetector` finds them, so a URL keeps its balanced
    /// parentheses and loses the full stop after it. A link with no scheme
    /// is left out.
    static func bareLinks(in text: String) -> [String] {
        guard let linkDetector, text.range(of: "http", options: .caseInsensitive) != nil else { return [] }
        return linkDetector.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            let written = String(text[range])
            let lowercased = written.lowercased()
            return lowercased.hasPrefix("http://") || lowercased.hasPrefix("https://") ? written : nil
        }
    }

    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    /// A tag: `<` up to the next `>`.
    private static let tagPattern = try? NSRegularExpression(pattern: "<[^>]*>")

    /// `href="…"` or `href='…'` inside an `<a>` tag. The pattern is a
    /// literal, so it always compiles; a test checks it.
    static let hrefPattern = try? NSRegularExpression(
        pattern: #"<a\s[^>]*?href\s*=\s*(?:"([^"]*)"|'([^']*)')"#,
        options: [.caseInsensitive]
    )

    /// The entities an attribute value or a text run can hold in a URL.
    static func decodingEntities(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}

/// The switch of the fetched link previews (MATRIX-341, Settings "Load link
/// previews", on the Mac and on iOS).
///
/// Stored with `@AppStorage` under `storageKey`. The key is a persisted user
/// setting: do not rename it. A key that was never written reads as the
/// default, on. Off, the device reads no page and draws no fetched card;
/// the bundled cards stay.
public enum LinkPreviewPreferences {
    /// `UserDefaults` key of the switch.
    public static let storageKey = "loadsLinkPreviews"
    /// The value when the user never changed it.
    public static let defaultValue = true

    /// The stored value, or the default.
    public static func isOn(in defaults: UserDefaults) -> Bool {
        defaults.object(forKey: storageKey) as? Bool ?? defaultValue
    }
}
