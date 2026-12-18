import Models
import SwiftUI
import UIKit

/// The UIKit end of one banner place (MATRIX-298): a clear view at the
/// place, which takes no touch.
///
/// It tells whether something is over the place. UIKit gives a child view
/// controller the controller that it or an ancestor presented, so each
/// sheet, picker, alert, share sheet, and menu counts, and a new one needs no
/// code of its own.
struct InAppMessageHostView: UIViewControllerRepresentable {
    let scene: InAppMessageScene
    let place: InAppMessagePlace

    func makeUIViewController(context _: Context) -> InAppMessageHostController {
        let controller = InAppMessageHostController()
        controller.place(at: place, in: scene)
        return controller
    }

    func updateUIViewController(_ controller: InAppMessageHostController, context _: Context) {
        controller.place(at: place, in: scene)
    }

    static func dismantleUIViewController(_ controller: InAppMessageHostController, coordinator _: ()) {
        controller.leaveScene()
    }
}

final class InAppMessageHostController: UIViewController, InAppMessageHost {
    private weak var scene: InAppMessageScene?
    private var place: InAppMessagePlace?

    override func loadView() {
        view = UIView()
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
    }

    func place(at place: InAppMessagePlace, in scene: InAppMessageScene) {
        guard place != self.place || scene !== self.scene else { return }
        leaveScene()
        self.place = place
        self.scene = scene
        scene.add(self, at: place)
    }

    func leaveScene() {
        scene?.remove(self)
        scene = nil
    }

    var isOnScreen: Bool {
        guard let view = viewIfLoaded, let window = view.window else { return false }
        let frame = view.convert(view.bounds, to: window)
        guard window.bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return false }
        return sequence(first: view, next: \.superview).allSatisfy { !$0.isHidden }
    }

    var isCovered: Bool {
        var presented = presentedViewController
        // An open search field is a presented controller too, with the list
        // in view under it.
        while let search = presented as? UISearchController {
            presented = search.presentedViewController
        }
        return presented != nil
    }

    var duration: Duration {
        unsafe InAppMessageTiming.duration(voiceOver: UIAccessibility.isVoiceOverRunning)
    }

    func alert(_ message: InAppMessage) {
        UIImpactFeedbackGenerator(style: .light, view: view).impactOccurred()
        AccessibilityNotification.Announcement(message.spokenText).post()
    }
}
