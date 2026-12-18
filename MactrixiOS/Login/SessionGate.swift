import Core
import SwiftUI

/// Shows the sign-in screen, the chat list's shape while the launch restores
/// the saved session (MATRIX-297), or the signed-in content.
///
/// The signed-in content gets the verification and recovery sheets, and
/// the verification and recovery banner to place.
///
/// MATRIX-274: the content places the banner inside its navigation
/// container, on the root screen. As an inset around the container, the
/// banner overlapped the navigation bar and the list on a new sign-in.
struct SessionGate<SignedIn: View>: View {
    let session: SessionLifecycle
    @ViewBuilder let signedIn: (SessionSecurityBanner) -> SignedIn

    @State private var security: SessionSecurityModel
    /// MATRIX-297: above the two shells, so one load has one start.
    @State private var firstLoad = FirstLoadClock()

    @Environment(\.scenePhase) private var scenePhase

    init(session: SessionLifecycle, @ViewBuilder signedIn: @escaping (SessionSecurityBanner) -> SignedIn) {
        self.session = session
        self.signedIn = signedIn
        _security = State(initialValue: SessionSecurityModel(appState: session.appState))
    }

    var body: some View {
        Group {
            switch session.phase {
            case .restoring, .restoreFailed:
                // One branch, so the list does not change when a restore
                // fails or runs again.
                RestoringRoomNavigation(isFailed: session.phase == .restoreFailed)
                    .overlay(alignment: .bottom) {
                        if session.phase == .restoreFailed {
                            RestoreFailedLine(
                                isTrying: session.isRestoring,
                                retry: { Task { await session.restoreOnLaunch() } },
                                signIn: { Task { await session.signInAgain() } }
                            )
                        }
                    }
            case .signedOut:
                LoginView(
                    model: LoginViewModel(service: .live { client in
                        await session.attach(client)
                    }),
                    goBack: session.signsInAgain ? { Task { await session.goBackToRestore() } } : nil
                )
            case let .softLoggedOut(account):
                // MATRIX-324: the server kept the device. A sign-in here
                // keeps its store and keys.
                SignInAgainView(
                    account: account,
                    signIn: { try await session.signInOnKeptDevice(username: $0, password: $1) },
                    signOut: { await session.signOutKeptDevice() }
                )
            case .signedIn:
                signedIn(SessionSecurityBanner(model: security))
                    .sessionSecuritySheets(model: security)
            }
        }
        .environment(\.firstLoadStart, firstLoad.start)
        .onChange(of: shownPhase, initial: true) {
            firstLoad.show(shownPhase)
        }
        .task { await session.restoreOnLaunch() }
        .onChange(of: session.appState.matrixClient?.authenticationFailed) { _, failed in
            if failed == true {
                Task { await session.handleAuthenticationFailure() }
            }
        }
    }

    /// The phase on screen, or nil while the scene is in the background.
    private var shownPhase: SessionLifecycle.Phase? {
        scenePhase == .background ? nil : session.phase
    }
}
