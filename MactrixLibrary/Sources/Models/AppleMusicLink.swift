import Foundation

/// A link to one song or one album on Apple Music (MATRIX-179), and its
/// Songlink universal URL.
///
/// The universal URL is Songlink's own short form for an Apple catalog ID:
/// `https://song.link/i/<track ID>` for a song and
/// `https://album.link/i/<album ID>` for an album. Songlink sends the long
/// form `https://song.link/<Apple Music URL>` to these same URLs (seen on
/// 2026-12-01). The app makes no request: the URL comes from the link
/// alone, as for `MusicLink` (MATRIX-178). The public Songlink API retired
/// on 2026-07-31 (`docs/research/music-link-rewrite.md`, A1).
///
/// The rules are in `classify(_:)`. A rule exists only where the URL itself
/// says song or album. A playlist, an artist, a music video, a station, a
/// library link, and every other URL get nil.
public struct AppleMusicLink: Equatable, Sendable {
    /// What the link points to.
    public let kind: MusicLink.Kind
    /// The Apple catalog ID: the track ID of a song, the album ID of an
    /// album. Digits only.
    public let catalogID: String

    /// The Songlink universal URL of the link.
    public let songLinkURL: URL

    init?(kind: MusicLink.Kind, catalogID: String) {
        guard !catalogID.isEmpty, catalogID.allSatisfy(\.isAppleCatalogDigit) else { return nil }
        let host = kind == .song ? "song.link" : "album.link"
        guard let url = URL(string: "https://\(host)/i/\(catalogID)") else { return nil }
        self.kind = kind
        self.catalogID = catalogID
        songLinkURL = url
    }

    // MARK: - Classifier

    /// The Apple Music link for `string`, or nil.
    public static func classify(_ string: String) -> AppleMusicLink? {
        URL(string: string).flatMap(classify)
    }

    /// The Apple Music link for `url`, or nil. The forms, with an optional
    /// two-letter storefront before the type:
    ///
    /// - `music.apple.com/us/album/<slug>/<album ID>?i=<track ID>`: a song.
    /// - `music.apple.com/us/album/[<slug>/]<album ID>`: an album.
    /// - `music.apple.com/us/song/[<slug>/]<track ID>`: a song.
    ///
    /// The host can also be `geo.music.apple.com`. Other query items
    /// (`ls`, `uo`, `at`, `l`) do not change the result.
    public static func classify(_ url: URL) -> AppleMusicLink? {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), host == "music.apple.com" || host == "geo.music.apple.com"
        else { return nil }
        var path = url.path.split(separator: "/").map(String.init)[...]
        if let first = path.first, first.count == 2, first.allSatisfy(\.isLetter) {
            path = path.dropFirst()
        }
        guard let type = path.first, path.count == 2 || path.count == 3, let id = path.last else { return nil }
        switch type {
        case "album":
            if let track = trackID(of: url) {
                // The album ID must also be valid: a bad album path is no link.
                guard AppleMusicLink(kind: .album, catalogID: id) != nil else { return nil }
                return AppleMusicLink(kind: .song, catalogID: track)
            }
            return AppleMusicLink(kind: .album, catalogID: id)
        case "song":
            return AppleMusicLink(kind: .song, catalogID: id)
        default:
            return nil
        }
    }

    /// The value of the `i` query item, the track of an album link.
    private static func trackID(of url: URL) -> String? {
        URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?
            .first { $0.name == "i" }?
            .value
    }
}

private extension Character {
    var isAppleCatalogDigit: Bool {
        isASCII && isNumber
    }
}
