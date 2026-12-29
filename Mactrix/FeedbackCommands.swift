import AppKit
import Core
import Models
import SwiftUI
import UI

/// Help > Send Feedback… (MATRIX-331), ⇧⌘F.
///
/// The key: ⇧⌘/ is the system's Help search, and the app binds no other
/// F key (the Edit > Find items are ⌘F, ⌥⌘F, ⌘G and ⇧⌘G). F is for
/// feedback, and the key has no Option, which the window manager uses.
///
/// The item is off with no signed-in session: the report needs the
/// session's token.
struct FeedbackCommands: Commands {
    let appState: AppState

    @FocusedValue(WindowState.self) private var windowState: WindowState?

    var body: some Commands {
        CommandGroup(after: .help) {
            Divider()
            Button("Send Feedback…") {
                AnalyticsRecorder.noteMenuCommand(.sendFeedback)
                FeedbackSheetPresenter.present(client: appState.matrixClient, windowState: windowState)
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(appState.matrixClient == nil)
        }
    }
}

/// Shows the feedback form as a sheet on the key window (MATRIX-331).
///
/// The screenshot is of the app's own window, taken before the sheet shows:
/// the key window, or the window that a sheet in front belongs to. The
/// capture is on the main actor; the encode runs while the form shows.
@MainActor
enum FeedbackSheetPresenter {
    /// The form that shows. A second ⇧⌘F brings it forward.
    private static var shown: NSWindow?

    static func present(client: MatrixClient?, windowState: WindowState?) {
        if let shown, shown.isVisible {
            shown.makeKeyAndOrderFront(nil)
            return
        }
        shown = nil
        guard let client, let account = client.feedbackAccount else { return }
        let keyWindow = NSApp.keyWindow
        // Before the sheet shows, so the picture has no sheet.
        let capture = keyWindow.map(rootWindow).flatMap(WindowScreenshot.capture(of:))
        let context = windowState?.feedbackContext(syncState: client.feedbackSyncState)
            ?? FeedbackContext(screen: .other, window: .other, syncState: client.feedbackSyncState)
        let recorder = AnalyticsRecorder.shared
        let model = FeedbackFormModel(
            screenshot: nil,
            send: { submission in
                await recorder.sendFeedback(
                    FeedbackDraft(text: submission.text, screenshotPNG: submission.screenshotPNG, context: context),
                    account: account,
                    id: submission.id
                )
            },
            discard: { await recorder.discardFeedback($0) }
        )
        if let capture {
            model.prepareScreenshot { WindowScreenshot.png(from: capture) }
        }
        Task { await model.show(refusals: recorder.refusedFeedback(userID: account.userID)) }

        let host = NSHostingController(rootView: FeedbackForm(model: model, close: close))
        host.sizingOptions = .preferredContentSize
        let sheet = NSWindow(contentViewController: host)
        sheet.isReleasedWhenClosed = false
        shown = sheet
        if let keyWindow {
            keyWindow.beginSheet(sheet)
        } else {
            sheet.title = "Send Feedback"
            // No close button: Cancel and Done close the form, and they do
            // nothing while a send runs.
            sheet.styleMask.remove([.resizable, .closable])
            sheet.center()
            sheet.makeKeyAndOrderFront(nil)
        }
    }

    /// Closes the form: ends the sheet, or closes its window.
    private static func close() {
        guard let sheet = shown else { return }
        shown = nil
        if let parent = sheet.sheetParent {
            parent.endSheet(sheet)
        } else {
            sheet.close()
        }
    }

    /// The window that a sheet belongs to, or the window itself.
    private static func rootWindow(_ window: NSWindow) -> NSWindow {
        var root = window
        while let parent = root.sheetParent {
            root = parent
        }
        return root
    }
}
