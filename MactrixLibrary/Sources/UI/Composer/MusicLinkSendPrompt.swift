import Models
import SwiftUI

/// The prompt before the send of a message with an Apple Music song or
/// album link (MATRIX-179): send with the Songlink URL, send as written, or
/// cancel.
///
/// Each link shows as written above its Songlink URL. Return picks the
/// Songlink URL, Esc cancels. The composer shows it as a sheet and sends
/// nothing until a choice comes back.
public struct MusicLinkSendPrompt: View {
    /// The texts of the prompt, shared with the iOS dialog.
    public enum Strings {
        public static let title = "Send a Songlink URL?"
        public static let message = "Friends who use Spotify or another service can open a Songlink URL in their own app."
        public static let songLink = "Send with Songlink"
        public static let asWritten = "Send as Written"
        public static let cancel = "Cancel"
    }

    let links: OutboundMusicLinks
    let choose: (MusicLinkSendChoice) -> Void

    /// - Parameters:
    ///   - links: the Apple Music links of the message.
    ///   - choose: gets the choice. The composer then closes the prompt.
    public init(links: OutboundMusicLinks, choose: @escaping (MusicLinkSendChoice) -> Void) {
        self.links = links
        self.choose = choose
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "music.note")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Text(Strings.title)
                    .font(.headline)
            }
            Text(Strings.message)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(Array(links.replacements.enumerated()), id: \.offset) { _, replacement in
                    row(replacement)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            HStack {
                Spacer(minLength: 0)
                Button(Strings.cancel) { choose(.cancel) }
                    .keyboardShortcut(.cancelAction)
                Button(Strings.asWritten) { choose(.asWritten) }
                Button(Strings.songLink) { choose(.songLink) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }

    /// One link: its kind, the link as written, and the Songlink URL.
    private func row(_ replacement: OutboundMusicLinks.Replacement) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(replacement.link.kind == .song ? "Song" : "Album")
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            Text(replacement.original)
                .lineLimit(1)
                .truncationMode(.middle)
                .foregroundStyle(.secondary)
                .strikethrough()
            Label {
                Text(replacement.link.songLinkURL.absoluteString)
                    .lineLimit(1)
            } icon: {
                Image(systemName: "arrow.turn.down.right")
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    if let links = OutboundMusicLinks(
        draftText: "hear https://music.apple.com/us/album/never-gonna-give-you-up/1559885420?i=1559885421"
    ) {
        MusicLinkSendPrompt(links: links) { _ in }
    }
}
