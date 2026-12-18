import SwiftUI

/// MATRIX-324: the Mac's screen after a soft logout. The server ended the
/// session and kept the device, so a sign-in here uses the same device, with
/// its store and keys. Sign Out removes them, and the sign-in shows.
///
/// The user ID is in an editable field, filled in, so that the password
/// AutoFill finds the account. A user name of another account is refused
/// before any request. The screen is opaque content, with no glass.
public struct SignInAgainView: View {
    let userID: String
    @Binding var username: String
    @Binding var password: String
    /// Whether a sign-in runs now. The fields and buttons then do nothing.
    let isSigningIn: Bool
    let errorMessage: String?
    let signIn: () -> Void
    let signOut: () -> Void

    public init(
        userID: String,
        username: Binding<String>,
        password: Binding<String>,
        isSigningIn: Bool,
        errorMessage: String?,
        signIn: @escaping () -> Void,
        signOut: @escaping () -> Void
    ) {
        self.userID = userID
        _username = username
        _password = password
        self.isSigningIn = isSigningIn
        self.errorMessage = errorMessage
        self.signIn = signIn
        self.signOut = signOut
    }

    private var canSubmit: Bool {
        !isSigningIn && !username.isEmpty && !password.isEmpty
    }

    public var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "person.crop.circle.badge.exclamationmark")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
            Text("Sign In Again")
                .font(.title2.bold())
            Text(
                "Your homeserver ended the session on this Mac. Enter the password of \(userID) to sign in again. "
                    + "This Mac keeps its chats and encryption keys."
            )
            .multilineTextAlignment(.center)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            Form {
                TextField("User ID", text: $username)
                    .textContentType(.username)
                    .accessibilityIdentifier("signInAgainUsernameField")
                SecureField("Password", text: $password)
                    .textContentType(.password)
                    .onSubmit { if canSubmit { signIn() } }
                    .accessibilityIdentifier("signInAgainPasswordField")
            }
            .disabled(isSigningIn)
            .frame(maxWidth: 320)

            if let errorMessage {
                Text(errorMessage)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("signInAgainError")
            }

            HStack {
                Button("Sign Out", action: signOut)
                    .disabled(isSigningIn)
                    .accessibilityIdentifier("signInAgainSignOutButton")
                Button("Sign In", action: signIn)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("signInAgainButton")
                ProgressView()
                    .controlSize(.small)
                    .opacity(isSigningIn ? 1 : 0)
            }
        }
        .padding(24)
        .frame(maxWidth: 440)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("signInAgainView")
    }
}
