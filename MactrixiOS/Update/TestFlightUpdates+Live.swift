import Core
import Foundation
import Models
import OSLog
import SwiftUI
import UIKit

extension TestFlightUpdates {
    /// The updates of the running app, one for all its scenes. Nil for a
    /// Debug build and for a build that the TestFlight workflow did not make:
    /// such a build never asks GitHub. The workflow sends its builds only to
    /// TestFlight, so the app does not ask iOS where it came from.
    static let live: TestFlightUpdates? = {
        guard PushRegistration.buildKind == .release else { return nil }
        let key = "testFlightUpdates"
        let memory = UserDefaults.standard.data(forKey: key)
            .flatMap { try? JSONDecoder().decode(TestFlightUpdateMemory.self, from: $0) }
        return TestFlightUpdates(
            installed: Bundle.main.buildNumber,
            memory: memory ?? TestFlightUpdateMemory(),
            save: { UserDefaults.standard.set(try? JSONEncoder().encode($0), forKey: key) },
            newestBuild: { await newestBuild() }
        )
    }()

    private static let logger = Logger(subsystem: "io.davlin.matrixclient.ios", category: "update")

    /// Asks GitHub. A session of its own, with no cookies and no cache.
    private static func newestBuild() async -> TestFlightBuild? {
        guard let request = TestFlightRuns.request else { return nil }
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let build = TestFlightRuns.newestBuild(in: data, status: status)
            logger.notice("newest TestFlight build: \(build?.text ?? "none", privacy: .public), status \(status)")
            return build
        } catch {
            logger.notice("newest TestFlight build: no answer: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

extension Bundle {
    /// `CFBundleVersion`.
    var buildNumber: String? {
        object(forInfoDictionaryKey: "CFBundleVersion") as? String
    }
}

extension EnvironmentValues {
    /// The TestFlight updates (MATRIX-320). Nil: this build has none.
    @Entry var testFlightUpdates: TestFlightUpdates?
}

private struct UpdateChecks: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .environment(\.testFlightUpdates, .live)
            .onChange(of: scenePhase, initial: true) {
                if scenePhase == .active { TestFlightUpdates.live?.appBecameActive() }
            }
    }
}

extension View {
    /// Looks for a newer TestFlight build when the scene becomes active, and
    /// gives the result to the views (MATRIX-320).
    func checksForUpdates() -> some View {
        modifier(UpdateChecks())
    }
}

/// Round's page in TestFlight (MATRIX-320). Apple does not document the link.
/// The sources:
/// - Apple's page at `webPage` has `appPage` as its link to TestFlight.
/// - https://testflight.apple.com/.well-known/apple-app-site-association gives
///   the `/v1/*` pages to the TestFlight app.
enum TestFlightPage {
    /// The number of the app in App Store Connect (`ASC_APP_ID` in
    /// `.github/workflows/testflight.yml`).
    private static let path = "testflight.apple.com/v1/app/6845120900"
    static let appPage = URL(string: "itms-beta://\(path)")
    /// Without TestFlight, Safari shows this page. It has the link to
    /// TestFlight in the App Store.
    static let webPage = URL(string: "https://\(path)")

    /// - Parameter open: opens a URL, and tells whether an app took it.
    static func show(open: @MainActor (URL) async -> Bool = { await UIApplication.shared.open($0) }) async {
        for url in [appPage, webPage].compactMap(\.self) where await open(url) {
            return
        }
    }
}
