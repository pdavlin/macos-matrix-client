import CoreGraphics

/// Sizes of the link preview card under a message (MATRIX-338). The card is
/// timeline content, so it is opaque: no glass.
public enum LinkPreviewToken {
    /// The widest a card gets, so a wide row does not stretch its image.
    public static let maxWidth: CGFloat = 400

    /// The tallest the image box gets. An image with no size in the event
    /// takes this height, cropped.
    public static let imageMaxHeight: CGFloat = 200

    /// The shortest the image box gets, so a very wide image still shows.
    public static let imageMinHeight: CGFloat = 60

    /// Width of the accent bar on the leading edge, as on Slack.
    public static let accentBarWidth: CGFloat = 4

    /// Corner radius of the card and of its image.
    public static let cornerRadius: CGFloat = 8

    /// Padding inside the card, around the text and the image.
    public static let padding: CGFloat = 8

    /// Space between the image, the site line, the title and the description.
    public static let spacing: CGFloat = 4

    /// Space between two cards of one message.
    public static let cardSpacing: CGFloat = 6

    /// Line limits of the title and the description.
    public static let titleLineLimit = 2
    public static let descriptionLineLimit = 3

    /// The side of the icon on a fetched card's site line (MATRIX-341), for
    /// a page with no image. Fixed, so the icon's arrival changes no height.
    public static let iconSize: CGFloat = 16

    /// Corner radius of the icon.
    public static let iconCornerRadius: CGFloat = 3

    /// Space between the icon and the site name.
    public static let iconSpacing: CGFloat = 6

    /// Opacity of the accent bar's color.
    public static let accentBarOpacity: Double = 0.6

    /// Opacity of the primary color over the timeline's opaque background,
    /// which makes the Mac card's fill (MATRIX-339). The fill stays opaque.
    public static let macFillTintOpacity: Double = 0.06
}
