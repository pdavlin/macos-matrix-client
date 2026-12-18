import Core
import SwiftUI
import UI

/// MATRIX-324: "Sign In Again" in the main window after a soft logout. A
/// sign-in uses the kept device (`AppState.signInOnKeptDevice`) and starts
/// as a sign-in of the sheet does (`AppState.installSignedIn`). Sign Out
/// asks first, because it removes the store and its keys.
struct SignInAgainContainer: View {
    @Environment(AppState.self) private var appState

    let account: SoftLogoutAccount
    /// Called after the new session started.
    let didSignIn: () async -> Void

    @State private var username: String
    @State private var password = ""
    @State private var errorMessage: String?
    @State private var confirmsSignOut = false

    init(account: SoftLogoutAccount, didSignIn: @escaping () async -> Void) {
        self.account = account
        self.didSignIn = didSignIn
        _username = State(initialValue: account.userID)
    }

    var body: some View {
        UI.SignInAgainView(
            userID: account.userID,
            username: $username,
            password: $password,
            isSigningIn: appState.signInAgainRuns,
            errorMessage: errorMessage,
            signIn: signIn,
            signOut: { confirmsSignOut = true }
        )
        .confirmationDialog("Sign Out?", isPresented: $confirmsSignOut) {
            Button("Sign Out", role: .destructive) {
                appState.signOutKeptDevice()
            }
        } message: {
            Text("This removes the chats and encryption keys of this session from this Mac. Then you can sign in with a new session.")
        }
    }

    private func signIn() {
        guard !appState.signInAgainRuns, !password.isEmpty else { return }
        Task {
            do {
                let client = try await appState.signInOnKeptDevice(username: username, password: password)
                password = ""
                errorMessage = nil
                await appState.installSignedIn(client)
                await didSignIn()
            } catch {
                // The marker and the store stay. Another try can follow.
                errorMessage = SignInAgainError.message(for: error)
            }
        }
    }
}
