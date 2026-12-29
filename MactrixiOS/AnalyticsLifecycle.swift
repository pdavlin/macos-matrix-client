import Core
import Models
import UIKit

/// MATRIX-330: starts usage analytics and gives it the app's foreground and
/// background. The upload at the background runs inside a background task,
/// so iOS does not suspend the app in the middle of it.
@MainActor
enum AnalyticsLifecycle {
    static func install() {
        let prewarmed = ProcessInfo.processInfo.environment["ActivePrewarm"] == "1"
        AnalyticsSetup.start(prewarmed: prewarmed)
        let center = NotificationCenter.default
        _ = center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AnalyticsSetup.appDidBecomeActive() }
        }
        _ = center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { enterBackground() }
        }
        _ = center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            AnalyticsRecorder.shared.appWillTerminate()
        }
    }

    private static func enterBackground() {
        AnalyticsSetup.appDidEnterBackground()
        let task = BackgroundTask()
        task.id = UIApplication.shared.beginBackgroundTask(withName: "Analytics upload") {
            // Out of time: the upload stops, and the events stay in the
            // store for the next upload.
            AnalyticsRecorder.shared.cancelUpload()
            task.end()
        }
        Task {
            await AnalyticsRecorder.shared.upload()
            task.end()
        }
    }

    /// One background task, which ends once.
    private final class BackgroundTask {
        var id = UIBackgroundTaskIdentifier.invalid

        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }
}
