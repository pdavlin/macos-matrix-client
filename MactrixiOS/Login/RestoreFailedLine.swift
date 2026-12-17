import SwiftUI

/// The line over the placeholder rows when the saved session did not open
/// (MATRIX-304).
///
/// The server has no part in a restore, so this is not "Offline": the
/// keychain or the store on this device failed. Retry runs the restore
/// again. Sign In is the way out when the session never opens.
///
/// It has the place of the sync line (`RoomListSyncLine`). It is not in the
/// shell, because the shell of the restore takes no touch. So it is not in the
/// list's bottom bar and has no scroll edge effect behind it: the text is on
/// glass of its own (MATRIX-299).
struct RestoreFailedLine: View {
    /// Whether a restore runs now: after Retry, or when the app becomes
    /// active. The buttons then do nothing.
    var isTrying = false
    let retry: @MainActor () -> Void
    let signIn: @MainActor () -> Void

    /// The height of the bottom toolbar under the line.
    private static let toolbarHeight: CGFloat = 56

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { content }
            VStack(spacing: 12) { content }
        }
        .font(.subheadline)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: 22))
        .padding(.horizontal, 16)
        .padding(.bottom, Self.toolbarHeight)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("restoreFailedLine")
    }

    @ViewBuilder
    private var content: some View {
        Label {
            Text(isTrying ? "Opening chats…" : "Could not open chats")
        } icon: {
            if isTrying {
                ProgressView()
                    .controlSize(.small)
            } else {
                Image(systemName: "exclamationmark.triangle")
            }
        }
        .foregroundStyle(.secondary)

        Button("Retry", action: retry)
            .fontWeight(.semibold)
            .disabled(isTrying)
            .accessibilityIdentifier("restoreRetryButton")

        Button("Sign In", action: signIn)
            .disabled(isTrying)
            .accessibilityIdentifier("restoreSignInButton")
    }
}
