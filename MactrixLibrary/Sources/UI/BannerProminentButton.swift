import SwiftUI

public extension View {
    /// The main button of a tinted banner (MATRIX-318): the system's
    /// prominent style.
    ///
    /// On the Mac it has the accent color and the system's white text. On iOS
    /// the button's text takes the `foregroundStyle` of the banner, and white
    /// on the accent color has a contrast of only 2.2:1 to 4.6:1. So the fill
    /// is the color of the banner's text, and the text is the color behind
    /// the banner. The contrast is then as high as the one of the banner's
    /// text, also in dark mode and with Increase Contrast.
    ///
    /// - Parameter textColor: the color of the banner's text.
    @ViewBuilder
    func bannerProminentButton(textColor: Color) -> some View {
        #if os(iOS)
            buttonStyle(.borderedProminent)
                .tint(textColor)
                .foregroundStyle(Color(.systemBackground))
        #else
            buttonStyle(.borderedProminent)
        #endif
    }
}
