import AppKit
import Models
import SnapshotTesting
import SwiftUI
import Testing
@testable import UI

/// MATRIX-179: the prompt before the send of a message with an Apple Music
/// link. Local gate only, as the other snapshots (contract R-8).
@MainActor
@Suite(.referenceScaleScreen)
struct MusicLinkSendPromptSnapshotTests {
    private static let song = "https://music.apple.com/us/album/never-gonna-give-you-up/1559885420?i=1559885421&ls=1"
    private static let album = "https://music.apple.com/us/album/whenever-you-need-somebody/1559885420"

    private func host(_ view: some View) -> NSViewController {
        let controller = NSHostingController(rootView: view.background(Color(NSColor.windowBackgroundColor)))
        controller.view.frame.size = controller.view.fittingSize
        controller.view.appearance = NSAppearance(named: .aqua)
        return controller
    }

    /// One song link: the link as written, its Songlink URL, and the three
    /// buttons.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func oneSong() throws {
        let links = try #require(OutboundMusicLinks(draftText: "you have to hear this \(Self.song)"))
        assertSnapshot(of: host(MusicLinkSendPrompt(links: links) { _ in }), as: .scaledImage)
    }

    /// A song and an album: one row for each link.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func songAndAlbum() throws {
        let links = try #require(OutboundMusicLinks(draftText: "\(Self.song) and the whole album \(Self.album)"))
        assertSnapshot(of: host(MusicLinkSendPrompt(links: links) { _ in }), as: .scaledImage)
    }
}
