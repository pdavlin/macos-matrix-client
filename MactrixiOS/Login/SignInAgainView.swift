import Core
import SwiftUI

/// MATRIX-324: the screen after a soft logout. The server ended the session
/// and kept the device, so a sign-in here uses the same device, with its
/// store and keys. Sign Out removes them, and the sign-in shows.
///
/// The user ID is in an editable field, filled in, so that the password
/// AutoFill finds the account. A user name of another account is refused
/// before any request (`SoftLogoutAccount.loginUsername(for:)`).
struct SignInAgainView: View {
    let account: SoftLogoutAccount
    let signIn: @MainActor (_ username: String, _ password: String) async throws -> Void
    let signOut: @MainActor () async -> Void

    @State private var username: String
    @State private var password = ""
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var confirmsSignOut = false

    @FocusState private var focusedField: Field?

    private enum Field {
        case username, password
    }

    init(
        account: SoftLogoutAccount,
        errorMessage: String? = nil,
        signIn: @escaping @MainActor (_ username: String, _ password: String) async throws -> Void,
        signOut: @escaping @MainActor () async -> Void
    ) {
        self.account = account
        self.signIn = signIn
        self.signOut = signOut
        _username = State(initialValue: account.userID)
        _errorMessage = State(initialValue: errorMessage)
    }

    private var canSubmit: Bool {
        !isLoading && !username.isEmpty && !password.isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(
                        "Your homeserver ended the session on this iPhone. Enter your password to sign in again. "
                            + "This iPhone keeps its chats and encryption keys."
                    )
                    .foregroundStyle(.secondary)
                }

                Section("Account") {
                    TextField("User ID", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.next)
                        .focused($focusedField, equals: .username)
                        .onSubmit { focusedField = .password }
                        .accessibilityIdentifier("signInAgainUsernameField")

                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .submitLabel(.go)
                        .focused($focusedField, equals: .password)
                        .onSubmit { submit() }
                        .accessibilityIdentifier("signInAgainPasswordField")

                    Button("Sign In") { submit() }
                        .disabled(!canSubmit)
                        .accessibilityIdentifier("signInAgainButton")
                }

                if let errorMessage {
                    Section {
                        Label(errorMessage, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("signInAgainError")
                    }
                }

                Section {
                    Button("Sign Out", role: .destructive) { confirmsSignOut = true }
                        .accessibilityIdentifier("signInAgainSignOutButton")
                } footer: {
                    Text(
                        "Sign Out removes the chats and encryption keys of this session from this iPhone. "
                            + "Then you can sign in with a new session."
                    )
                }
            }
            .disabled(isLoading)
            .navigationTitle("Sign In Again")
            .toolbar {
                if isLoading {
                    ToolbarItem(placement: .topBarTrailing) {
                        ProgressView()
                    }
                }
            }
            .confirmationDialog("Sign Out?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                Button("Sign Out", role: .destructive) {
                    Task { await signOut() }
                }
            } message: {
                Text("This removes the chats and encryption keys of this session from this iPhone.")
            }
        }
    }

    private func submit() {
        guard canSubmit else { return }
        focusedField = nil
        Task {
            isLoading = true
            defer { isLoading = false }
            do {
                try await signIn(username, password)
                password = ""
                errorMessage = nil
            } catch {
                // MATRIX-324: the marker and the store stay. Another try
                // can follow.
                errorMessage = SignInAgainError.message(for: error)
            }
        }
    }
}

#Preview {
    SignInAgainView(
        account: SoftLogoutAccount(userID: "@dev:example.org", homeserverURL: "https://example.org", deviceID: "DEVICE"),
        signIn: { _, _ in },
        signOut: {}
    )
}
