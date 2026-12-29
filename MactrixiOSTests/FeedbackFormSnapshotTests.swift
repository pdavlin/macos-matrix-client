import Core
@testable import MactrixiOS
import Models
import SwiftUI
import UI
import UIKit
import XCTest

/// MATRIX-331: the iOS feedback form, in light and dark: the empty form, a
/// typed text, and a filed report; and the Settings row. The text is not
/// focused, so no caret and no keyboard show.
@MainActor
final class FeedbackFormSnapshotTests: SnapshotTestCase {
    private static let png = FeedbackPayload.pngSignature + Data(repeating: 7, count: 100)
    private static let text = "The chat list jumps to the top when a message arrives in a muted chat."

    func testEmptyLight() {
        assertScreen(of: form(), .light)
    }

    func testEmptyDark() {
        assertScreen(of: form(), .dark)
    }

    func testTypedLight() {
        assertScreen(of: form(text: Self.text), .light)
    }

    func testFiledLight() {
        assertScreen(of: form(text: Self.text, phase: .finished(.filed(issue: "MATRIX-412"))), .light)
    }

    func testFiledDark() {
        assertScreen(of: form(text: Self.text, phase: .finished(.filed(issue: "MATRIX-412"))), .dark)
    }

    /// The row under Usage Data, with the shake line.
    func testSettingsRowLight() {
        let settings = SettingsView(fixtureNotifications: .isOn)
            .environment(AppState())
            .environment(\.sendFeedback, SendFeedbackAction {})
        assertScreen(of: settings, .light, scrolledToEnd: true)
    }

    private func form(text: String = "", phase: FeedbackFormModel.Phase = .editing) -> some View {
        let model = FeedbackFormModel(text: text, screenshot: Self.png, phase: phase) { _ in .queued }
        return FeedbackForm(model: model, focusesText: false, close: {})
    }
}
