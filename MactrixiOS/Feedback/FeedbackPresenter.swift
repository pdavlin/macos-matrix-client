import Core
import Models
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
    /// `windowDidShake`, and then on to the app as before (shake to undo).
    override open func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake {
            NotificationCenter.default.post(name: .windowDidShake, object: self)
        }
        super.motionEnded(motion, with: event)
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
    final class Host: UIHostingController<FeedbackForm> {}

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
        // Before the form shows, so the picture has no form.
        let screenshot = WindowScreenshot.png(of: window)
        let recorder = AnalyticsRecorder.shared
        let model = FeedbackFormModel(
            screenshot: screenshot,
            send: { submission in
                await recorder.sendFeedback(
                    FeedbackDraft(text: submission.text, screenshotPNG: submission.screenshotPNG, context: context),
                    account: account
                )
            },
            discard: { await recorder.discardFeedback($0) }
        )
        Task { await model.show(refusals: recorder.refusedFeedback(userID: account.userID)) }
        let closer = Closer()
        let host = Host(rootView: FeedbackForm(model: model) {
            closer.controller?.dismiss(animated: true)
        })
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
