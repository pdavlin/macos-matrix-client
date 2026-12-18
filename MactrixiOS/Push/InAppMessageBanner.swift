import Core
import Models
import SwiftUI
import Tokens
import UI

/// The in-app banner of a message that arrives while the app is open
/// (MATRIX-298): the chat's avatar and name, the sender in a group, and up
/// to two lines of the text.
///
/// It floats over the timeline on a material, not on glass, as the Mac's
/// `InboxNoticeToast` does: the composer is the only glass over the
/// timeline (contract §11, MATRIX-198).
///
/// A tap opens the chat. A swipe up takes the banner away.
struct InAppMessageBanner: View {
    let message: InAppMessage
    let imageLoader: (any UI.ImageLoader)?
    let open: () -> Void
    let dismiss: () -> Void
    /// Called with true while a finger is on the banner.
    let setDragging: (Bool) -> Void

    @GestureState private var translation: CGFloat?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .subheadline) private var avatarSize: CGFloat = 36

    private static let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

    var body: some View {
        Button(action: open) {
            HStack(spacing: 10) {
                // At the accessibility text sizes the text needs the width.
                if !dynamicTypeSize.isAccessibilitySize {
                    ChatListAvatar(model: message.chat, size: avatarSize, imageLoader: imageLoader)
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(message.chat.title)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    text
                        .font(.subheadline)
                        .lineLimit(2)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .contentShape(Self.shape)
        }
        .buttonStyle(.plain)
        .background(.regularMaterial, in: Self.shape)
        .overlay(Self.shape.strokeBorder(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .offset(y: InAppMessageSwipe.offset(translation: translation ?? 0))
        // The drag wins over the button, so a swipe is not also a tap.
        .highPriorityGesture(swipe)
        .onChange(of: translation != nil) { _, isDragging in setDragging(isDragging) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(message.spokenText)
        .accessibilityHint("Opens the chat")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
        .accessibilityAction(.escape, dismiss)
        .accessibilityAction(named: "Dismiss", dismiss)
        .accessibilityIdentifier("inAppMessageBanner")
    }

    private var text: Text {
        guard let sender = message.sender else { return Text(message.text) }
        return Text("\(Text("\(sender):").fontWeight(.medium)) \(message.text)")
    }

    private var swipe: some Gesture {
        DragGesture(minimumDistance: 8)
            .updating($translation) { value, state, _ in state = value.translation.height }
            .onEnded { value in
                if InAppMessageSwipe.dismisses(
                    translation: value.translation.height,
                    predictedEnd: value.predictedEndTranslation.height
                ) {
                    dismiss()
                }
            }
    }
}

/// How long the in-app banner stays (MATRIX-298).
enum InAppMessageTiming {
    /// The banner leaves after 4 seconds. With VoiceOver it stays longer,
    /// so that the user can reach it after the announcement.
    static func duration(voiceOver: Bool) -> Duration {
        voiceOver ? .seconds(15) : .seconds(4)
    }
}

/// The place of the banner at the top of one screen. It draws the scene's
/// banner while the scene puts it here (`InAppMessageScene`), and nothing
/// else of the screen moves.
private struct InAppMessageSlot: View {
    let scene: InAppMessageScene
    let place: InAppMessagePlace
    let willOpen: () -> Void

    @State private var isDragging = false
    @AccessibilityFocusState private var isFocused: Bool

    @Environment(AppState.self) private var appState: AppState?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The banner comes down a short way and fades fast: while a material is
    /// not opaque, the timeline's text shows through it. It stays under the
    /// navigation bar's title on the way.
    private var transition: AnyTransition {
        guard !reduceMotion else { return unsafe .opacity }
        return unsafe .offset(y: -MotionToken.revealOffset * 2)
            .combined(with: .opacity.animation(MotionToken.reducedMotionFade))
    }

    var body: some View {
        let message = scene.message(at: place)
        ZStack(alignment: .top) {
            InAppMessageHostView(scene: scene, place: place)
                .frame(height: 1)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if let message {
                InAppMessageBanner(
                    message: message,
                    imageLoader: appState?.matrixClient.map { RoomListImageLoader(matrixClient: $0) },
                    open: {
                        willOpen()
                        scene.open(message)
                    },
                    dismiss: { scene.dismiss(message.id) },
                    setDragging: { isDragging = $0 }
                )
                .accessibilityFocused($isFocused)
                .id(message.id)
                .transition(transition)
            }
        }
        .frame(maxWidth: 480)
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .animation(MotionToken.settleAnimation(reduceMotion: reduceMotion), value: message?.id)
        .onChange(of: message?.id) { isDragging = false }
        .onChange(of: message != nil && (isDragging || isFocused)) { _, isHeld in
            if scene.place == place { scene.isHeld = isHeld }
        }
    }
}

/// Reports the screen to its scene and gives the banner a place under the
/// screen's navigation bar (MATRIX-298).
///
/// The banner is on each screen and not on the app's root: a sheet and a
/// full-screen cover are over the root, and inside the screen the safe area
/// ends under the navigation bar.
private struct InAppMessagesModifier: ViewModifier {
    let place: InAppMessagePlace
    let willOpen: () -> Void

    @Environment(\.inAppMessageScene) private var scene

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if let scene {
                    InAppMessageSlot(scene: scene, place: place, willOpen: willOpen)
                }
            }
            .onAppear { scene?.appeared(place) }
            .onDisappear { scene?.disappeared(place) }
            .onChange(of: place) { old, new in
                scene?.disappeared(old)
                scene?.appeared(new)
            }
    }
}

extension EnvironmentValues {
    /// The scene's in-app banner (MATRIX-298). Nil outside the signed-in
    /// shell.
    @Entry var inAppMessageScene: InAppMessageScene?
}

extension View {
    /// Shows the in-app banner over this screen for a message that is not
    /// on it (`InAppMessageScene.shows`). Attach it inside the navigation
    /// container.
    func inAppMessages(on screen: ForegroundScreen) -> some View {
        inAppMessages(at: .screen(screen))
    }

    /// Shows the in-app banner over the media viewer, with the rule of the
    /// chat under it.
    ///
    /// - Parameter close: closes the viewer, before a tap opens the chat.
    func inAppMessagesOverMediaViewer(close: @escaping () -> Void) -> some View {
        inAppMessages(at: .mediaViewer, willOpen: close)
    }

    /// Shows the in-app banner at `place`.
    func inAppMessages(at place: InAppMessagePlace, willOpen: @escaping () -> Void = {}) -> some View {
        modifier(InAppMessagesModifier(place: place, willOpen: willOpen))
    }
}
