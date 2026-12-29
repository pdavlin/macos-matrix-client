import AppKit
import Core
import Models

/// MATRIX-330: starts usage analytics and gives it the app's activity. On
/// the Mac, "background" is the time the app is not the active app. When it
/// stops being active, the events that wait go to the store, and an upload
/// runs only if the last one with a 200 is older than the upload interval:
/// a Cmd-Tab is no POST. The quit writes the events that wait.
@MainActor
enum AnalyticsLifecycle {
    static func install() {
        AnalyticsSetup.start()
        let center = NotificationCenter.default
        _ = center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AnalyticsSetup.appDidBecomeActive() }
        }
        _ = center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { AnalyticsSetup.appDidEnterBackground() }
            Task { await AnalyticsRecorder.shared.uploadIfDue() }
        }
        _ = center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            AnalyticsRecorder.shared.appWillTerminate()
        }
    }
}

@MainActor
extension AnalyticsRecorder {
    /// `command.invoke` from a main menu item: `shortcut` when a key press
    /// ran it, else `menu`.
    static func noteMenuCommand(_ command: AnalyticsEvent.Command) {
        let via: AnalyticsEvent.CommandVia = NSApp.currentEvent?.type == .keyDown ? .shortcut : .menu
        note(.commandInvoke(command: command, via: via))
    }

    /// `command.invoke` from a chat's context menu in the sidebar.
    static func noteContextCommand(_ command: AnalyticsEvent.Command) {
        note(.commandInvoke(command: command, via: .contextMenu))
    }
}
