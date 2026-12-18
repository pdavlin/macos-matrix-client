import SwiftUI

/// The Mac's screen when the saved session did not open (MATRIX-309).
///
/// The server has no part in a restore, so this is not "Offline": the
/// keychain or the store on this Mac failed. The session is still saved.
/// Retry runs the restore again. Sign In is the way out when the session
/// never opens. It is the rule of the iPhone's `RestoreFailedLine`, and the
/// screen is opaque content, with no glass.
public struct RestoreFailedView: View {
    /// The window that shows the screen.
    public enum Place {
        /// The main window, with Retry and Sign In.
        case mainWindow(signIn: () -> Void)
        /// A room window, with Retry and Show Main Window. The main window
        /// has the sign-in.
        case roomWindow(showMainWindow: () -> Void)
    }

    /// Whether a restore runs now. The buttons then do nothing.
    let isTrying: Bool
    /// Whether Retry can run. Not while the main window shows the sign-in.
    let canRetry: Bool
    let retry: () -> Void
    let place: Place

    public init(isTrying: Bool, canRetry: Bool = true, retry: @escaping () -> Void, place: Place) {
        self.isTrying = isTrying
        self.canRetry = canRetry
        self.retry = retry
        self.place = place
    }

    public var body: some View {
        ContentUnavailableView {
            Label {
                Text(isTrying ? "Opening Chats…" : "Could Not Open Chats")
            } icon: {
                Image(systemName: "exclamationmark.triangle")
            }
        } description: {
            Text(description)
        } actions: {
            Button("Retry", action: retry)
                .keyboardShortcut(.defaultAction)
                .disabled(isTrying || !canRetry)
                .accessibilityIdentifier("restoreRetryButton")
            switch place {
            case let .mainWindow(signIn):
                Button("Sign In", action: signIn)
                    .disabled(isTrying)
                    .accessibilityIdentifier("restoreSignInButton")
            case let .roomWindow(showMainWindow):
                Button("Show Main Window", action: showMainWindow)
            }
        }
        .accessibilityIdentifier("restoreFailedView")
    }

    private var description: String {
        if isTrying {
            return "Round tries again to open the saved session on this Mac."
        }
        switch place {
        case .mainWindow:
            return "The saved session on this Mac did not open. It is still saved. Try again, or sign in."
        case .roomWindow:
            return canRetry
                ? "The saved session on this Mac did not open. It is still saved. Try again, or sign in from the main window."
                : "The saved session on this Mac did not open. The main window shows the sign-in."
        }
    }
}
