import Core
import Models
import Observation
import SwiftUI
import UI
import UIKit

extension Notification.Name {
    /// A shake of the device (MATRIX-331). The object is the window that
    /// got it.
    static let windowDidShake = Notification.Name("io.davlin.matrixclient.windowDidShake")
}

extension UIWindow {
    /// MATRIX-331: a shake sends feedback from any screen. The motion event
    /// goes up the responder chain to the window, which posts
    /// `windowDidShake`, and then on to the app as before. When the system
    /// shows its undo alert for the shake (shake to undo is on, and the
    /// text in focus has something to undo or redo), the alert wins and no
    /// form opens.
    override open func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake, !shakeUndoes {
            NotificationCenter.default.post(name: .windowDidShake, object: self)
        }
        super.motionEnded(motion, with: event)
    }

    /// The shake shows the system's undo alert: the app and the system
    /// setting (Accessibility > Touch > Shake to Undo) allow it.
    private var shakeUndoes: Bool {
        guard UIApplication.shared.applicationSupportsShakeToEdit, UIAccessibility.isShakeToUndoEnabled,
              let undoManager = Self.firstResponder(in: self)?.undoManager
        else { return false }
        return undoManager.canUndo || undoManager.canRedo
    }

    private static func firstResponder(in view: UIView) -> UIResponder? {
        if view.isFirstResponder { return view }
        for subview in view.subviews {
            if let found = firstResponder(in: subview) { return found }
        }
        return nil
    }
}

/// Opens the feedback form from the Settings row (MATRIX-331). Nil in the
/// environment: no row.
struct SendFeedbackAction {
    let open: @MainActor () -> Void

    @MainActor
    func callAsFunction() {
        open()
    }
}

extension EnvironmentValues {
    @Entry var sendFeedback: SendFeedbackAction?
}

/// Shows the feedback form over the screen in front of a window, also over
/// a sheet (Settings, the media viewer), and takes the screenshot of the
/// window before the form shows (MATRIX-331).
@MainActor
enum FeedbackPresenter {
    /// The form's controller, so that a second shake shows no second form.
    /// It blocks a swipe down while the model says so (`blocksDismiss`):
    /// `interactiveDismissDisabled` in the form does not reach a controller
    /// that UIKit presents.
    final class Host: UIHostingController<FeedbackForm> {
        private let model: FeedbackFormModel

        init(model: FeedbackFormModel, close: @escaping @MainActor () -> Void) {
            self.model = model
            super.init(rootView: FeedbackForm(model: model, close: close))
            trackDismiss()
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            nil
        }

        private func trackDismiss() {
            isModalInPresentation = withObservationTracking {
                model.blocksDismiss
            } onChange: { [weak self] in
                Task { @MainActor in self?.trackDismiss() }
            }
        }
    }

    /// Closes the form of `Host`.
    private final class Closer {
        weak var controller: UIViewController?
    }

    static func present(in window: UIWindow, context: FeedbackContext, account: FeedbackAccount) {
        guard var top = window.rootViewController else { return }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        guard !(top is Host) else { return }
        // Before the form shows, so the picture has no form. The encode
        // runs while the form shows.
        let capture = WindowScreenshot.capture(of: window)
        let recorder = AnalyticsRecorder.shared
        let model = FeedbackFormModel(
            screenshot: nil,
            send: { submission in
                await recorder.sendFeedback(
                    FeedbackDraft(text: submission.text, screenshotPNG: submission.screenshotPNG, context: context),
                    account: account,
                    id: submission.id
                )
            },
            discard: { await recorder.discardFeedback($0) }
        )
        if let capture {
            model.prepareScreenshot { WindowScreenshot.png(from: capture) }
        }
        Task { await model.show(refusals: recorder.refusedFeedback(userID: account.userID)) }
        let closer = Closer()
        let host = Host(model: model) {
            closer.controller?.dismiss(animated: true)
        }
        closer.controller = host
        host.modalPresentationStyle = .formSheet
        top.present(host, animated: true)
    }
}

/// The Settings row's action and the shake of a scene (MATRIX-331): both
/// open the form with `open`. A shake counts only in the scene's own
/// window.
struct FeedbackOpening: ViewModifier {
    let window: WeakWindow
    let open: @MainActor () -> Void

    func body(content: Content) -> some View {
        content
            .environment(\.sendFeedback, SendFeedbackAction(open: open))
            .background(WindowReader { [window] in window.window = $0 })
            .onReceive(NotificationCenter.default.publisher(for: .windowDidShake)) { note in
                guard let shaken = note.object as? UIWindow, shaken === window.window else { return }
                open()
            }
    }
}

/// Reports the window of the view it is in.
struct WindowReader: UIViewRepresentable {
    let found: @MainActor (UIWindow?) -> Void

    func makeUIView(context _: Context) -> ReportingView {
        ReportingView(found: found)
    }

    func updateUIView(_: ReportingView, context _: Context) {}

    final class ReportingView: UIView {
        let found: @MainActor (UIWindow?) -> Void

        init(found: @escaping @MainActor (UIWindow?) -> Void) {
            self.found = found
            super.init(frame: .zero)
            isUserInteractionEnabled = false
            isAccessibilityElement = false
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            nil
        }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            found(window)
        }
    }
}

/// A window that a view keeps without owning it.
final class WeakWindow {
    weak var window: UIWindow?
}
