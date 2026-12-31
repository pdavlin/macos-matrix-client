import CoreGraphics

/// Sizes of the Slack attachment card under a message body (MATRIX-340).
/// The box, the accent bar, the fill and the width limit are the link
/// preview card's (`LinkPreviewToken`); these are the parts that card does
/// not have.
public enum SlackAttachmentToken {
    /// Space between the body and the first card.
    public static let bodySpacing: CGFloat = 6

    /// Space between the pretext and the card under it.
    public static let pretextSpacing: CGFloat = 4

    /// Space above the fields, under the text.
    public static let fieldsTopSpacing: CGFloat = 4

    /// Space between the two columns of the fields.
    public static let fieldColumnSpacing: CGFloat = 12

    /// Space between two rows of fields.
    public static let fieldRowSpacing: CGFloat = 8

    /// Space between a field's title and its value.
    public static let fieldTitleSpacing: CGFloat = 2

    /// From this timeline text size up, each field takes a row of its own,
    /// so the fields are one column. The range is 8 to 24 pt.
    public static let singleColumnBaseFontSize: CGFloat = 20
}
