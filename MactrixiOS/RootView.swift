import Core
import Models
import SwiftUI

/// Placeholder root for the iOS shell (MATRIX-82). It shows the Core session
/// state only. The room list and timeline arrive in MATRIX-84 and MATRIX-85.
struct RootView: View {
    let model: RootViewModel

    var body: some View {
        // MATRIX-83: sign-in, restore, verification, and recovery wrap the
        // signed-in content. MATRIX-84: the signed-in content is the room
        // list navigation.
        SessionGate(session: model.session) { banner in
            if let matrixClient = model.appState.matrixClient {
                SignedInRoomNavigation(
                    matrixClient: matrixClient,
                    sentURL: sentURL,
                    notificationOpen: notificationOpen,
                    banner: banner
                ) {
                    await model.session.retrySync()
                }
                .checksForUpdates()
            } else {
                signedOut
            }
        }
        // MATRIX-257: a `matrix:` URI from another app. It waits here until
        // the signed-in shell shows, so a cold launch keeps it.
        .onOpenURL { url in
            model.sentURL = url
        }
    }

    private var sentURL: Binding<URL?> {
        Binding(get: { model.sentURL }, set: { model.sentURL = $0 })
    }

    /// MATRIX-287: a notification tap waits in the model, as a sent URL
    /// does, until the signed-in shell opens it.
    private var notificationOpen: Binding<NotificationOpenInbox> {
        Binding(get: { model.notificationOpen }, set: { model.notificationOpen = $0 })
    }

    private var signedOut: some View {
        ContentUnavailableView {
            Label("Round", systemImage: "bubble.left.and.bubble.right")
        } description: {
            Text(model.status.title)
                .accessibilityIdentifier("sessionStatus")
        }
    }
}

#Preview {
    RootView(model: RootViewModel(appState: .init()))
}
