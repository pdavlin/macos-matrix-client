import SwiftUI
import Tokens

/// The glass surfaces of the iOS composer (MATRIX-301): the attach button in
/// a circle, and beside it the field, with every row of the composer in it.
///
/// The iOS twin of the Mac `UI.ComposerChrome`, with its glass rules
/// (contract §11, 2026-11-18 and 2026-12-16):
/// - The composer is the one glass overlay over the timeline.
/// - The attach button and the field are siblings in one
///   `GlassEffectContainer`. No glass is on other glass, so the send button
///   in the field has a plain fill.
/// - With Reduce Transparency both surfaces are opaque.
///
/// The Mac view does not fit a phone: it has a third button, its buttons are
/// 36 pt high, its attach button is not a menu, and it puts the send button
/// beside the field, where a phone has no width for it.
///
/// `usesGlass` changes only the values of the modifiers, never the views. A
/// second view tree for the opaque form would make the text view again, and
/// the keyboard would close while the user types.
struct ComposerGlassChrome<Attach: View, Field: View>: View {
    /// False with Reduce Transparency.
    let usesGlass: Bool
    @ViewBuilder let attach: Attach
    @ViewBuilder let field: Field

    var body: some View {
        GlassEffectContainer(spacing: ComposerGlassMetrics.spacing) {
            HStack(alignment: .bottom, spacing: ComposerGlassMetrics.spacing) {
                attach
                    .modifier(ComposerSurface(shape: Circle(), usesGlass: usesGlass, isInteractive: true))
                field
                    .modifier(
                        ComposerSurface(
                            shape: RoundedRectangle(cornerRadius: ComposerGlassMetrics.cornerRadius, style: .continuous),
                            usesGlass: usesGlass,
                            isInteractive: false
                        )
                    )
            }
        }
        .padding(.horizontal, ComposerGlassMetrics.sideMargin)
        .padding(.vertical, ComposerGlassMetrics.verticalMargin)
    }
}

/// Fades the messages into the timeline's background under the composer
/// (MATRIX-301). Without it a line of a message is sharp behind the text of
/// the field, and again under the field.
///
/// A fixed gradient behind the glass, not a blur: it costs nothing while the
/// timeline scrolls. It starts at the composer's top edge, so the newest row,
/// which rests above that edge, has no fade.
///
/// It takes no touch, so a drag beside or under the field scrolls the
/// timeline. The timeline keeps a touch here from the rows that nobody sees
/// (`TimelineCollectionView.hitTest`).
struct ComposerFade: View {
    var body: some View {
        VStack(spacing: 0) {
            LinearGradient(
                stops: [
                    .init(color: Color(.systemBackground).opacity(0), location: 0),
                    .init(color: Color(.systemBackground).opacity(0.85), location: 0.45),
                    .init(color: Color(.systemBackground), location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: ComposerGlassMetrics.fadeLength)
            Color(.systemBackground)
        }
        .ignoresSafeArea(edges: .bottom)
        .allowsHitTesting(false)
    }
}

/// Sizes of the iOS composer (MATRIX-301).
enum ComposerGlassMetrics {
    /// The gap between the attach button and the field. The glass container
    /// has the same value, so the two shapes stay apart at rest.
    static let spacing: CGFloat = 8
    static let sideMargin: CGFloat = 12
    static let verticalMargin: CGFloat = 8
    /// From the composer's top edge to the bottom of a field with one line.
    /// Under it nothing of the messages shows.
    static let fadeLength: CGFloat = 52
    /// The part of the fade that is less than half opaque. A row under it can
    /// still be seen, and takes touches.
    static let fadeVisibleLength: CGFloat = 14
    /// The smallest height and width of a control, and the height of a field
    /// with one line at the default text size.
    static let controlSize: CGFloat = 44
    /// Half of `controlSize`, so a field with one line is a capsule.
    static let cornerRadius: CGFloat = 22
    /// The space from the field's edge to its text and its rows.
    static let contentInset: CGFloat = 16
    /// The space above and below the text.
    static let textInset: CGFloat = 12
    /// The colored circle of the send button.
    static let sendCircleSize: CGFloat = 32
}

/// One surface of the composer: glass, or an opaque fill with a thin edge.
private struct ComposerSurface<Outline: InsettableShape>: ViewModifier {
    let shape: Outline
    let usesGlass: Bool
    let isInteractive: Bool

    func body(content: Content) -> some View {
        content
            .background(usesGlass ? Color.clear : Color(.secondarySystemBackground), in: shape)
            .overlay {
                shape
                    .strokeBorder(usesGlass ? Color.clear : Color(.separator), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .glassEffect(usesGlass ? .regular.interactive(isInteractive) : .identity, in: shape)
    }
}

/// The send button in the composer's field (MATRIX-301): an arrow, or a
/// check mark in edit mode, on a circle. The circle takes the accent color
/// when there is something to send.
///
/// The button stays in the layout while it is off, so the first character
/// does not change the width of the text.
struct ComposerSendButton: View {
    let isEditing: Bool
    let canSend: Bool
    let send: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Button(action: send) {
            Image(systemName: isEditing ? "checkmark" : "arrow.up")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(canSend ? AnyShapeStyle(.white) : AnyShapeStyle(.secondary))
                .frame(width: ComposerGlassMetrics.sendCircleSize, height: ComposerGlassMetrics.sendCircleSize)
                .background(canSend ? Color.accentColor : Color(.tertiarySystemFill), in: .circle)
                .frame(width: ComposerGlassMetrics.controlSize, height: ComposerGlassMetrics.controlSize)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!canSend)
        .animation(MotionToken.animation(MotionToken.standard(), reduceMotion: reduceMotion), value: canSend)
        .accessibilityLabel(isEditing ? "Save Edit" : "Send")
        .accessibilityIdentifier("composerSend")
    }
}
