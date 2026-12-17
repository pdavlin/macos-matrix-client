import Models
import SwiftUI
import UI
import UIKit

/// The iPhone rail drawer (MATRIX-277): a glass panel at the leading edge
/// over the room list, with the rail choices (`RoomListRailList`), and a
/// dimmed area over the rest of the screen.
///
/// The drawer is a navigation surface, so the panel is glass. The room
/// list behind it stays opaque (CLAUDE.md hard rule 2).
///
/// A tap on the dimmed area closes the drawer. So does a swipe to the
/// leading side over the drawer or the dimmed area: only a move that is
/// more horizontal than vertical, so a vertical move scrolls the drawer's
/// list. A choice closes the drawer too.
struct RoomListDrawerOverlay: View {
    let rail: RoomListRail
    @Binding var drawer: ChatListRailDrawer
    let imageLoader: (any UI.ImageLoader)?
    /// Reports the panel's frame in the global space, for tests.
    var reportPanelFrame: ((CGRect) -> Void)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The space between the panel and the screen edges.
    static let margin: CGFloat = 8
    /// The leading corners are concentric with the corners of the display
    /// (MATRIX-299), and the trailing ones are the same. 32 pt is for a
    /// display with square corners.
    private static let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(32)), isUniform: true)
    private static let dimOpacity = 0.25

    var body: some View {
        GeometryReader { proxy in
            let width = CGFloat(ChatListRailDrawer.width(forScreenWidth: Double(proxy.size.width)))
            let progress = CGFloat(drawer.progress)
            ZStack(alignment: .leading) {
                Color.black
                    .opacity(Self.dimOpacity * progress)
                    .ignoresSafeArea()
                    .contentShape(Rectangle())
                    .onTapGesture { settle { drawer.close() } }
                    .accessibilityHidden(true)
                panel(width: width)
                    // Closed, the panel, its margin, and the leading safe
                    // area (the landscape notch side) are past the edge.
                    .offset(x: (progress - 1) * (width + Self.margin + proxy.safeAreaInsets.leading))
            }
            .simultaneousGesture(closingDrag(width: width))
        }
        .allowsHitTesting(drawer.isShown)
        .accessibilityHidden(!drawer.isShown)
        .accessibilityAction(.escape) { settle { drawer.close() } }
    }

    private func panel(width: CGFloat) -> some View {
        RoomListRailList(rail: rail, imageLoader: imageLoader) { choice in
            rail.selection.wrappedValue = choice
            settle { drawer.close() }
        }
        .frame(width: width - Self.margin)
        .frame(maxHeight: .infinity)
        // MATRIX-279: the rows stay in the safe area, clear of the status
        // bar and the home indicator. Only the glass goes past it, to the
        // margin from the screen edges, so the panel is full height.
        .padding(.vertical, Self.margin)
        .background {
            Color.clear
                .contentShape(Self.shape)
                .glassEffect(.regular, in: Self.shape)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }, action: { frame in
                    reportPanelFrame?(frame)
                })
                .padding(.vertical, Self.margin)
                .ignoresSafeArea(edges: .vertical)
        }
        .padding(.leading, Self.margin)
    }

    /// A move to the leading side closes the drawer with the finger.
    private func closingDrag(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 12)
            .onChanged { value in
                guard drawer.isOpen else { return }
                let isTracking = drawer.dragProgress != nil
                guard isTracking || ChatListRailDrawer.isClosingDrag(
                    horizontal: Double(value.translation.width),
                    vertical: Double(value.translation.height)
                ) else { return }
                drawer.drag(translation: Double(min(value.translation.width, 0)), width: Double(width))
            }
            .onEnded { value in
                guard drawer.dragProgress != nil else { return }
                settle {
                    drawer.endDrag(
                        translation: Double(min(value.translation.width, 0)),
                        velocity: Double(value.velocity.width),
                        width: Double(width)
                    )
                }
            }
    }

    private func settle(_ change: () -> Void) {
        withAnimation(RoomListDrawerMotion.settle(reduceMotion: reduceMotion), change)
    }
}

/// The drawer's settle animation: a snappy spring, or a short ease under
/// Reduce Motion.
enum RoomListDrawerMotion {
    static func settle(reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.3)
    }
}

/// The swipe from the leading screen edge that opens the drawer
/// (MATRIX-277): a `UIScreenEdgePanGestureRecognizer`, the recognizer the
/// system Back gesture uses, so only a touch that starts in the system's
/// narrow edge zone begins it.
///
/// It is on only at the root of the iPhone stack (`isEnabled`). With a room
/// open, it is off, and the same swipe is the system Back gesture. While it
/// is on, the list's scroll pans wait for it to fail, so a swipe from the
/// edge moves the drawer and not the list; a touch away from the edge fails
/// it at once.
struct RoomListDrawerEdgePan: UIGestureRecognizerRepresentable {
    /// The recognizer's name, for the view debugger.
    static let name = "roomListDrawerEdgePan"

    /// The rule for `isEnabled`: on only with a rail, at the root of the
    /// stack, with the search field closed and the drawer closed.
    ///
    /// SwiftUI makes the recognizer on the first touch, so a test without
    /// touches cannot get it from the window. The tests check this rule.
    static func isEnabled(hasRail: Bool, isAtRoot: Bool, isSearchPresented: Bool, isDrawerOpen: Bool) -> Bool {
        hasRail && isAtRoot && !isSearchPresented && !isDrawerOpen
    }

    let isEnabled: Bool
    @Binding var drawer: ChatListRailDrawer
    let reduceMotion: Bool

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isEnabled = false

        func gestureRecognizer(
            _: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            isEnabled && otherGestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer.view is UIScrollView
        }
    }

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIScreenEdgePanGestureRecognizer {
        let recognizer = UIScreenEdgePanGestureRecognizer()
        recognizer.edges = .left
        recognizer.name = Self.name
        recognizer.delegate = context.coordinator
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIScreenEdgePanGestureRecognizer, context: Context) {
        context.coordinator.isEnabled = isEnabled
        recognizer.isEnabled = isEnabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIScreenEdgePanGestureRecognizer, context _: Context) {
        let view = recognizer.view
        let width = ChatListRailDrawer.width(forScreenWidth: Double(view?.bounds.width ?? 0))
        let translation = Double(recognizer.translation(in: view).x)
        switch recognizer.state {
        case .began, .changed:
            drawer.drag(translation: translation, width: width)
        case .ended:
            let velocity = Double(recognizer.velocity(in: view).x)
            withAnimation(RoomListDrawerMotion.settle(reduceMotion: reduceMotion)) {
                drawer.endDrag(translation: translation, velocity: velocity, width: width)
            }
        case .cancelled, .failed:
            withAnimation(RoomListDrawerMotion.settle(reduceMotion: reduceMotion)) {
                drawer.cancelDrag()
            }
        default:
            break
        }
    }
}
