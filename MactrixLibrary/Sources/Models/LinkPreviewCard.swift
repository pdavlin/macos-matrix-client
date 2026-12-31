import CoreGraphics
import Foundation

/// One link preview card under a message (MATRIX-338): a preview that the
/// sender bundled in the event content (MSC4095). mautrix-slack sends the
/// Slack unfurl of a link this way, often in an edit, because Slack adds the
/// unfurl after the message.
///
/// A pure value of the event JSON. The row's height fingerprint holds the
/// cards, so the offscreen measurement and the drawn row read the same ones.
public struct LinkPreviewCard: Equatable, Hashable, Sendable {
    /// What a tap opens: `og:url`, else the matched URL. Always http or https.
    public let url: URL
    public let siteName: String?
    public let title: String?
    public let summary: String?
    public let image: LinkPreviewImage?

    public init(url: URL, siteName: String?, title: String?, summary: String?, image: LinkPreviewImage?) {
        self.url = url
        self.siteName = siteName
        self.title = title
        self.summary = summary
        self.image = image
    }

    /// The site line: `og:site_name`, else the host without "www.".
    public var siteLabel: String? {
        if let siteName { return siteName }
        guard let host = url.host(percentEncoded: false), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// The VoiceOver label: "Link preview: <site>, <title>". A card with no
    /// title names its description.
    public var accessibilityLabel: String {
        let parts = [siteLabel, title ?? summary].compactMap(\.self)
        return "Link preview: " + parts.joined(separator: ", ")
    }
}

/// The image of a link preview card: an MXC URI that the bridge uploaded, or
/// the encrypted file of an encrypted room. Never a URL of the open web.
public struct LinkPreviewImage: Equatable, Hashable, Sendable {
    public enum Source: Equatable, Hashable, Sendable {
        /// An unencrypted upload, for `MediaSource.fromUrl(url:)`.
        case plain(mxc: String)
        /// An encrypted upload. `mediaSourceJSON` is `{"file": <EncryptedFile>}`,
        /// the shape `MediaSource.fromJson(json:)` reads.
        case encrypted(mxc: String, mediaSourceJSON: String)
    }

    public let source: Source
    /// The pixel size the event gives, or nil.
    public let width: Int?
    public let height: Int?

    public init(source: Source, width: Int?, height: Int?) {
        self.source = source
        self.width = width
        self.height = height
    }

    /// The identity of the image for the caches: its MXC URI.
    public var key: String {
        switch source {
        case let .plain(mxc), let .encrypted(mxc, _):
            mxc
        }
    }

    /// The image box height at `width`: the image's own shape when the event
    /// gives its size, else `maxHeight`. Never taller than `maxHeight` and
    /// never shorter than `minHeight`, so a very wide image still shows; the
    /// image fills the box and is cropped. A function of the event only, so
    /// the loaded pixels never move the row.
    public func boxHeight(forWidth width: CGFloat, minHeight: CGFloat, maxHeight: CGFloat) -> CGFloat {
        guard width > 0 else { return 0 }
        guard let imageWidth = self.width, let imageHeight = height else { return maxHeight }
        let height = floor(width * CGFloat(imageHeight) / CGFloat(imageWidth))
        return min(maxHeight, max(minHeight, height))
    }
}

/// Reads the bundled link previews of a message event (MATRIX-338).
///
/// The SDK's message content has no field for them, so the parser reads the
/// event JSON that the SDK keeps for each timeline item
/// (`EventTimelineItemDebugInfo`). It reads data only: no request, no Matrix
/// rule beyond the choice of the newest content.
///
/// Rules:
/// - The content is the latest edit's `m.new_content` when the item has an
///   edit that holds one, else the original event's `content`.
/// - The previews are in `com.beeper.linkpreviews` (the unstable key that
///   mautrix-go sends) or `m.url_previews` (the MSC4095 stable key of
///   mautrix-go's `ToStable`). The stable key wins when both are present.
/// - An entry with no title, no description and no image is skipped.
/// - The tap target is `og:url` if it is an absolute http or https URL with
///   a host, else the matched URL if it is one. MSC4095 allows a matched URL
///   with no scheme ("example.com/page"): it is no target, and no reason to
///   drop the entry. An entry with no target is dropped.
/// - At most `maxCards` cards.
/// - Image width and height are an integer or a numeric string, above zero,
///   and both or neither.
public enum LinkPreviewParser {
    public static let maxCards = 3

    static let unstableKey = "com.beeper.linkpreviews"
    static let stableKey = "m.url_previews"

    /// The cards of an event, from the JSON strings of the SDK item.
    public static func cards(originalJSON: String?, latestEditJSON: String?) -> [LinkPreviewCard] {
        guard let content = newestContent(originalJSON: originalJSON, latestEditJSON: latestEditJSON) else { return [] }
        return cards(content: content)
    }

    /// The cards of a message content object.
    static func cards(content: [String: Any]) -> [LinkPreviewCard] {
        let entries = (content[stableKey] as? [Any]) ?? (content[unstableKey] as? [Any]) ?? []
        var cards: [LinkPreviewCard] = []
        for case let entry as [String: Any] in entries {
            guard let card = card(entry) else { continue }
            cards.append(card)
            if cards.count == maxCards { break }
        }
        return cards
    }

    /// The edit's new content, else the original content. An edit that the
    /// SDK could not decrypt has no `m.new_content`, so the original holds.
    static func newestContent(originalJSON: String?, latestEditJSON: String?) -> [String: Any]? {
        let editContent = object(latestEditJSON)?["content"] as? [String: Any]
        if let newContent = editContent?["m.new_content"] as? [String: Any] {
            return newContent
        }
        return object(originalJSON)?["content"] as? [String: Any]
    }

    private static func object(_ json: String?) -> [String: Any]? {
        guard let json, let data = json.data(using: .utf8) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func card(_ entry: [String: Any]) -> LinkPreviewCard? {
        let canonical = text(entry["og:url"])
        let matched = text(entry["matrix:matched_url"]) ?? text(entry["matched_url"])
        guard let url = canonical.flatMap(webURL) ?? matched.flatMap(webURL) else { return nil }
        let title = text(entry["og:title"])
        let summary = text(entry["og:description"])
        let image = image(entry)
        guard title != nil || summary != nil || image != nil else { return nil }
        return LinkPreviewCard(url: url, siteName: text(entry["og:site_name"]), title: title, summary: summary, image: image)
    }

    private static func image(_ entry: [String: Any]) -> LinkPreviewImage? {
        let width = pixels(entry["og:image:width"])
        let height = pixels(entry["og:image:height"])
        let size = width != nil && height != nil ? (width, height) : (nil, nil)
        let file = (entry["matrix:image:encryption"] as? [String: Any]) ?? (entry["beeper:image:encryption"] as? [String: Any])
        if let file, let source = encryptedSource(file) {
            return LinkPreviewImage(source: source, width: size.0, height: size.1)
        }
        if let mxc = text(entry["og:image"]) ?? text(entry["og:image:url"]), mxc.hasPrefix("mxc://") {
            return LinkPreviewImage(source: .plain(mxc: mxc), width: size.0, height: size.1)
        }
        return nil
    }

    /// The encrypted file as the SDK's media source JSON, `{"file": <file>}`,
    /// with the file as the sender wrote it. Nil for a file with no MXC URI.
    private static func encryptedSource(_ file: [String: Any]) -> LinkPreviewImage.Source? {
        guard let mxc = text(file["url"]), mxc.hasPrefix("mxc://"),
              let data = try? JSONSerialization.data(withJSONObject: ["file": file], options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8)
        else { return nil }
        return .encrypted(mxc: mxc, mediaSourceJSON: json)
    }

    /// A string with something other than white space in it, trimmed.
    private static func text(_ value: Any?) -> String? {
        guard let string = value as? String else { return nil }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func webURL(_ string: String) -> URL? {
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host(percentEncoded: false), !host.isEmpty
        else { return nil }
        return url
    }

    /// An integer or a numeric string above zero. A JSON bool is not a number.
    private static func pixels(_ value: Any?) -> Int? {
        let number: Int? = switch value {
        case let string as String:
            Int(string.trimmingCharacters(in: .whitespaces))
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID():
            number.doubleValue == number.doubleValue.rounded() ? number.intValue : nil
        default:
            nil
        }
        guard let number, number > 0 else { return nil }
        return number
    }
}
