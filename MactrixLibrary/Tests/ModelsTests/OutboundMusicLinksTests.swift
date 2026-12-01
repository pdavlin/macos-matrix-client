import Foundation
@testable import Models
import Testing

/// MATRIX-179: the Apple Music link classifier, and the Songlink
/// replacement in a message before the send.
struct AppleMusicLinkTests {
    /// Rick Astley, "Never Gonna Give You Up": the album and the track of
    /// the research note (B1). Songlink resolved both on 2026-12-01.
    static let album = "1559885420"
    static let track = "1559885421"

    @Test(arguments: [
        "https://music.apple.com/us/album/never-gonna-give-you-up/\(album)?i=\(track)",
        "https://music.apple.com/us/album/never-gonna-give-you-up/\(album)?i=\(track)&ls=1&uo=4",
        "https://music.apple.com/gb/album/\(album)?i=\(track)",
        "https://music.apple.com/album/never-gonna-give-you-up/\(album)?i=\(track)",
        "https://music.apple.com/us/song/never-gonna-give-you-up/\(track)",
        "https://music.apple.com/us/song/\(track)",
        "https://geo.music.apple.com/us/song/\(track)?l=en",
        "https://MUSIC.APPLE.COM/us/song/\(track)",
        "http://music.apple.com/us/song/\(track)",
    ])
    func songLinks(_ string: String) throws {
        let link = try #require(AppleMusicLink.classify(string))
        #expect(link.kind == .song)
        #expect(link.catalogID == Self.track)
        #expect(link.songLinkURL.absoluteString == "https://song.link/i/\(Self.track)")
    }

    @Test(arguments: [
        "https://music.apple.com/us/album/whenever-you-need-somebody/\(album)",
        "https://music.apple.com/us/album/whenever-you-need-somebody/\(album)?ls=1",
        "https://music.apple.com/us/album/\(album)",
        "https://geo.music.apple.com/de/album/whenever-you-need-somebody/\(album)",
    ])
    func albumLinks(_ string: String) throws {
        let link = try #require(AppleMusicLink.classify(string))
        #expect(link.kind == .album)
        #expect(link.catalogID == Self.album)
        #expect(link.songLinkURL.absoluteString == "https://album.link/i/\(Self.album)")
    }

    @Test(arguments: [
        // Playlists, artists, and the other types get no prompt.
        "https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb",
        "https://music.apple.com/us/artist/rick-astley/669771",
        "https://music.apple.com/us/music-video/never-gonna-give-you-up/1559900155",
        "https://music.apple.com/us/station/rick-astley-station/ra.669771",
        "https://music.apple.com/library/playlist/p.abc",
        "https://music.apple.com/us/browse",
        "https://music.apple.com/",
        // Bad IDs.
        "https://music.apple.com/us/album/slug/abc",
        "https://music.apple.com/us/album/slug/\(album)?i=abc",
        "https://music.apple.com/us/album/slug/abc?i=\(track)",
        "https://music.apple.com/us/song/slug/\(track)/extra",
        // Other hosts and schemes.
        "https://itunes.apple.com/us/album/slug/id\(album)",
        "https://apple.com/us/album/slug/\(album)",
        "https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT",
        "music://music.apple.com/us/song/\(track)",
        "not a link",
    ])
    func otherLinksAreNil(_ string: String) {
        #expect(AppleMusicLink.classify(string) == nil)
    }

    /// The phase 1 classifier leaves Apple Music alone, and this one leaves
    /// the other services alone, so no link gets both treatments.
    @Test func classifiersAreDisjoint() {
        let apple = "https://music.apple.com/us/song/\(Self.track)"
        #expect(MusicLink.classify(apple) == nil)
        #expect(AppleMusicLink.classify(apple) != nil)
    }
}

struct OutboundMusicLinksTests {
    static let song = "https://music.apple.com/us/album/never-gonna-give-you-up/1559885420?i=1559885421"
    static let songURL = "https://song.link/i/1559885421"
    static let album = "https://music.apple.com/us/album/whenever-you-need-somebody/1559885420"
    static let albumURL = "https://album.link/i/1559885420"
    static let playlist = "https://music.apple.com/us/playlist/todays-hits/pl.f4d106fed2bd41149aaacabb233eb5eb"

    private func converted(_ text: String) throws -> String {
        try #require(OutboundMusicLinks(draftText: text)).convertedText
    }

    // MARK: Detection

    @Test(arguments: [
        "",
        "see you at 10",
        "https://example.org/music.apple.com",
        "music.apple.com/us/song/1559885421",
        playlist,
        "try \(playlist) tonight",
        "https://music.apple.com/us/artist/rick-astley/669771",
        "[Alice](https://matrix.to/#/@alice:example.org) lunch?",
    ])
    func noOfferWithoutASongOrAlbumLink(_ text: String) {
        #expect(OutboundMusicLinks(draftText: text) == nil)
    }

    @Test func offerListsTheLinksInTextOrder() throws {
        let offer = try #require(OutboundMusicLinks(draftText: "\(Self.album) and \(Self.song)"))
        #expect(offer.replacements.map(\.original) == [Self.album, Self.song])
        #expect(offer.replacements.map(\.link.kind) == [.album, .song])
        #expect(offer.id == offer.draftText)
    }

    // MARK: Replacement

    @Test func linkAtTheStart() throws {
        #expect(try converted("\(Self.song) is the one") == "\(Self.songURL) is the one")
    }

    @Test func linkInTheMiddle() throws {
        #expect(try converted("listen to\n\(Self.song)\nright now") == "listen to\n\(Self.songURL)\nright now")
    }

    @Test func linkAtTheEnd() throws {
        #expect(try converted("listen to this \(Self.album)") == "listen to this \(Self.albumURL)")
    }

    @Test func linkIsTheWholeMessage() throws {
        #expect(try converted(Self.song) == Self.songURL)
    }

    @Test func sentencePunctuationAfterTheLinkStays() throws {
        #expect(try converted("this one: \(Self.song). Thoughts?") == "this one: \(Self.songURL). Thoughts?")
        #expect(try converted("(\(Self.song))") == "(\(Self.songURL))")
        #expect(try converted("**\(Self.song)**") == "**\(Self.songURL)**")
    }

    @Test func markdownLinkKeepsItsText() throws {
        #expect(try converted("hear [my song](\(Self.song)) now") == "hear [my song](\(Self.songURL)) now")
    }

    @Test func markdownLinkWithTheURLAsTextChangesBoth() throws {
        #expect(try converted("[\(Self.song)](\(Self.song))") == "[\(Self.songURL)](\(Self.songURL))")
    }

    @Test func autolinkInAngleBrackets() throws {
        #expect(try converted("<\(Self.album)>") == "<\(Self.albumURL)>")
    }

    @Test func mentionPillStays() throws {
        let pill = "[Alice](https://matrix.to/#/@alice:example.org)"
        #expect(try converted("\(pill) \(Self.song)") == "\(pill) \(Self.songURL)")
    }

    /// The rule for more than one link: each song or album link is replaced;
    /// a playlist in the same message stays.
    @Test func everySongAndAlbumLinkIsReplacedAndAPlaylistStays() throws {
        let text = "\(Self.song) then \(Self.album), also \(Self.playlist) and \(Self.song) again"
        let offer = try #require(OutboundMusicLinks(draftText: text))
        #expect(offer.replacements.count == 3)
        #expect(offer.convertedText == "\(Self.songURL) then \(Self.albumURL), also \(Self.playlist) and \(Self.songURL) again")
    }

    @Test func nonASCIITextAroundTheLinkStays() throws {
        #expect(try converted("🎵 écoute \(Self.song) 🎶") == "🎵 écoute \(Self.songURL) 🎶")
    }

    // MARK: Choices

    @Test func outgoingTextForEachChoice() throws {
        let offer = try #require(OutboundMusicLinks(draftText: "hear \(Self.song)"))
        #expect(offer.outgoingText(for: .songLink) == "hear \(Self.songURL)")
        #expect(offer.outgoingText(for: .asWritten) == "hear \(Self.song)")
        #expect(offer.outgoingText(for: .cancel) == nil)
    }

    /// The URL pattern is a literal; this fails if it does not compile.
    @Test func urlPatternCompiles() {
        #expect(OutboundMusicLinks.links(in: "a https://example.org b").count == 1)
    }
}
