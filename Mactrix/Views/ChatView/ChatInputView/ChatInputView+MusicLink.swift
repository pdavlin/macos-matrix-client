import Models
import SwiftUI
import UI

// MARK: - Songlink prompt (MATRIX-179)

extension ChatInputView {
    /// The Songlink prompt's choice. The prompt is a sheet, so the text
    /// cannot change while it is open; a changed text sends nothing.
    func chooseMusicLinkSend(_ choice: MusicLinkSendChoice, for offer: OutboundMusicLinks) async {
        musicLinkOffer = nil
        // The keyboard focus goes back to the field after the sheet.
        focusSerial += 1
        guard chatInput == offer.draftText, let text = offer.outgoingText(for: choice) else { return }
        await sendText(text)
    }
}

extension View {
    /// Shows the Songlink prompt as a sheet while `offer` is set.
    func musicLinkPrompt(
        offer: Binding<OutboundMusicLinks?>,
        choose: @escaping (MusicLinkSendChoice, OutboundMusicLinks) -> Void
    ) -> some View {
        sheet(item: offer) { links in
            UI.MusicLinkSendPrompt(links: links) { choose($0, links) }
        }
    }
}
