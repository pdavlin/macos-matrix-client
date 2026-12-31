import Core
import Models
import OSLog
import SwiftUI
import UI

/// The account facts the settings screen shows, read from Core's session.
struct SettingsAccount: Equatable {
    let userID: String
    let deviceID: String
    let homeserver: String

    init(userID: String, deviceID: String, homeserver: String) {
        self.userID = userID
        self.deviceID = deviceID
        self.homeserver = homeserver
    }

    init(session: UserSession) {
        self.init(userID: session.userID, deviceID: session.deviceID, homeserver: session.homeserverURL)
    }
}

/// The minimal iOS settings: account, notifications (MATRIX-299), usage
/// data (MATRIX-330), feedback (MATRIX-331), the build (MATRIX-320), and
/// sign out.
struct SettingsView: View {
    /// The status to show in place of the app's, for the DEBUG fixture.
    var fixtureNotifications: NotificationStatus?

    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.testFlightUpdates) private var updates
    /// MATRIX-331: nil in the DEBUG fixture, which then has no row.
    @Environment(\.sendFeedback) private var sendFeedback

    @AppStorage(LinkPreviewPreferences.storageKey) private var loadsLinkPreviews = LinkPreviewPreferences.defaultValue
    @State private var confirmsSignOut = false
    @State private var isSigningOut = false
    @State private var signOutError: String?

    private let push = PushRegistration.shared

    private var account: SettingsAccount? {
        (try? appState.matrixClient?.userSession()).map(SettingsAccount.init(session:))
    }

    var body: some View {
        NavigationStack {
            Form {
                accountSection
                NotificationSettingsSection(status: fixtureNotifications ?? push.status) {
                    Task { await push.requestPermission() }
                }
                // MATRIX-341.
                linkPreviewSection
                // MATRIX-330.
                UsageDataSettingsSection()
                // MATRIX-331.
                if let sendFeedback {
                    Section {
                        Button("Send Feedback", systemImage: "exclamationmark.bubble") {
                            sendFeedback()
                        }
                        .accessibilityIdentifier("sendFeedbackRow")
                    } footer: {
                        Text("A shake of the device opens the form too.")
                    }
                }
                if let installed = updates?.installed.text ?? Bundle.main.buildNumber {
                    UpdateSettingsSection(installed: installed, available: updates?.available) {
                        Task { await TestFlightPage.show() }
                    }
                }
                signOutSection
            }
            .inAppMessages(on: .settings)
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(role: .close) { dismiss() }
                }
            }
            // Also when the user comes back from iOS Settings.
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                await push.refresh()
            }
        }
    }

    /// MATRIX-341: a link with no bundled preview gets a card from the
    /// page's own metadata, which the device reads.
    private var linkPreviewSection: some View {
        Section {
            Toggle("Load link previews", isOn: $loadsLinkPreviews)
                .onChange(of: loadsLinkPreviews) {
                    FetchedLinkPreviewStore.shared.preferenceDidChange()
                }
        } footer: {
            Text("Each linked site sees this device's IP address.")
        }
    }

    private var accountSection: some View {
        Section("Account") {
            if let account {
                LabeledContent("User", value: account.userID)
                    .textSelection(.enabled)
                    .accessibilityIdentifier("settingsUserID")
                LabeledContent("Device", value: account.deviceID)
                    .textSelection(.enabled)
                LabeledContent("Homeserver", value: account.homeserver)
            } else {
                Text("Not signed in")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var signOutSection: some View {
        Section {
            Button("Sign Out", role: .destructive) {
                confirmsSignOut = true
            }
            .disabled(isSigningOut || account == nil)
            .accessibilityIdentifier("signOutButton")
            .confirmationDialog("Sign out of this device?", isPresented: $confirmsSignOut, titleVisibility: .visible) {
                Button("Sign Out", role: .destructive) {
                    Task { await signOut() }
                }
            } message: {
                Text("This removes the session and its local encryption keys from this device.")
            }
        } footer: {
            if let signOutError {
                Text(signOutError)
                    .foregroundStyle(.red)
            }
        }
    }

    /// Sign out goes through Core: `AppState.reset()` stops sync, logs out,
    /// and removes the session store and keychain items. The root view leaves
    /// the signed-in shell when `matrixClient` becomes nil.
    private func signOut() async {
        isSigningOut = true
        defer { isSigningOut = false }
        do {
            try await appState.reset()
        } catch {
            Logger.settings.error("sign out failed: \(error)")
            signOutError = error.localizedDescription
        }
    }
}
