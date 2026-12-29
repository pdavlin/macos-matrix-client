import Models
import SwiftUI

/// The feedback form (MATRIX-331): Help > Send Feedback… on the Mac, the
/// Settings row and a shake on iOS. The server files the text as a Plane
/// ticket for the Round agent.
///
/// The text is the only free text that leaves the app. The form never shows
/// the context or the events that go with it: they are IDs, enumerated
/// values and counts only.
///
/// On the Mac, ⌘Return sends (Return makes a new line) and Escape cancels.
/// While a send runs, Cancel and Escape do nothing, so that no refusal goes
/// unseen. When the server has the report, the form shows the issue and closes by
/// itself after 2 seconds. When the report waits in the outbox, the form
/// says so and stays until Done.
public struct FeedbackForm: View {
    @Bindable var model: FeedbackFormModel
    let focusesText: Bool
    let close: @MainActor () -> Void

    @FocusState private var isTextFocused: Bool

    public static let width: CGFloat = 480

    /// - Parameter focusesText: Focus the text when the form shows. Tests
    ///   pass false, so no caret draws.
    public init(model: FeedbackFormModel, focusesText: Bool = true, close: @escaping @MainActor () -> Void) {
        self.model = model
        self.focusesText = focusesText
        self.close = close
    }

    public var body: some View {
        content
            .onAppear {
                if focusesText { isTextFocused = true }
            }
            .onDisappear { model.closed() }
            .task(id: model.phase) {
                guard model.closesBySelf else { return }
                do {
                    try await Task.sleep(for: .seconds(2))
                } catch {
                    return
                }
                dismiss()
            }
            .interactiveDismissDisabled(model.blocksDismiss)
    }

    static let intro = "Round files your feedback as a ticket for the Round agent."
    #if os(macOS)
        static let screenshotLabel = "Include a screenshot of this window"
    #else
        static let screenshotLabel = "Include a screenshot of this screen"
    #endif

    /// Closes the form, but not while a send runs.
    private func dismiss() {
        guard model.phase != .sending else { return }
        model.closed()
        close()
    }

    // MARK: - Parts

    private var textEditor: some View {
        TextEditor(text: $model.text)
            .font(.body)
            .focused($isTextFocused)
            .disabled(model.phase == .sending)
            .accessibilityLabel("Feedback")
            .accessibilityIdentifier("feedbackText")
    }

    private var screenshotToggle: some View {
        Toggle(isOn: $model.includesScreenshot) {
            HStack(spacing: 6) {
                Text(Self.screenshotLabel)
                if model.isPreparingScreenshot {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel("Preparing the screenshot")
                }
            }
        }
        .disabled((model.screenshot == nil && !model.isPreparingScreenshot) || model.phase == .sending)
        .accessibilityIdentifier("feedbackScreenshotToggle")
    }

    /// The line under the form: a failed send, or a text over the limit.
    @ViewBuilder private var problemLine: some View {
        if let problem = model.problem {
            Label {
                Text(problem)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            .font(.callout)
            .accessibilityElement(children: .combine)
        } else if model.isTooLong {
            Text("The text is longer than \(FeedbackPayload.maxTextLength) characters.")
                .font(.callout)
                .foregroundStyle(.red)
        }
    }

    private func result(_ outcome: FeedbackOutcome) -> some View {
        Label {
            Text(outcome.message)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("feedbackResult")
        } icon: {
            Image(systemName: outcome.isSent ? "checkmark.circle.fill" : "clock.arrow.circlepath")
                .foregroundStyle(outcome.isSent ? .green : .orange)
        }
        .accessibilityElement(children: .combine)
    }

    private func refusal(_ refusal: FeedbackRefusal) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label {
                Text("An earlier feedback was not sent: \(FeedbackOutcome.refusalReason(refusal.status)).")
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            Text(refusal.text)
                .lineLimit(2)
                .foregroundStyle(.secondary)
            HStack {
                Button("Use Text") {
                    model.useText(of: refusal)
                }
                Button("Remove", role: .destructive) {
                    Task { await model.discard(refusal) }
                }
            }
        }
        .font(.callout)
    }

    private var isFinished: Bool {
        if case .finished = model.phase {
            true
        } else {
            false
        }
    }

    private func submit() {
        Task { await model.send() }
    }

    // MARK: - Mac

    #if os(macOS)
        private var content: some View {
            VStack(alignment: .leading, spacing: 12) {
                Text("Send Feedback")
                    .font(.title2)
                    .bold()
                if case let .finished(outcome) = model.phase {
                    result(outcome)
                } else {
                    Text(Self.intro)
                        .foregroundStyle(.secondary)
                    ForEach(model.refusals) { refusal($0) }
                    textEditor
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .frame(height: 180)
                        .background(Color(nsColor: .textBackgroundColor))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color(nsColor: .separatorColor)))
                    screenshotToggle
                    problemLine
                }
                macButtons
            }
            .padding(20)
            .sheetContentWidth(Self.width)
            .cancelsOnExitCommand(dismiss)
        }

        private var macButtons: some View {
            HStack {
                if model.phase == .sending {
                    ProgressView()
                        .controlSize(.small)
                    Text("Sending…")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if isFinished {
                    Button("Done", action: dismiss)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", action: dismiss)
                        .keyboardShortcut(.cancelAction)
                        .disabled(model.phase == .sending)
                    Button("Send", action: submit)
                        .keyboardShortcut(.return, modifiers: .command)
                        .buttonStyle(.borderedProminent)
                        .disabled(!model.canSend)
                        .accessibilityIdentifier("feedbackSend")
                        .help("Send the feedback (⌘Return)")
                }
            }
        }

        // MARK: - iOS

    #else
        private var content: some View {
            NavigationStack {
                Form {
                    if case let .finished(outcome) = model.phase {
                        Section { result(outcome) }
                    } else {
                        ForEach(model.refusals) { item in
                            Section { refusal(item) }
                        }
                        Section {
                            textEditor
                                .frame(minHeight: 180)
                        } footer: {
                            Text(Self.intro)
                        }
                        Section {
                            screenshotToggle
                        } footer: {
                            problemLine
                        }
                    }
                }
                .navigationTitle("Send Feedback")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { iosToolbar }
            }
        }

        @ToolbarContentBuilder private var iosToolbar: some ToolbarContent {
            if isFinished {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: dismiss)
                }
            } else {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: dismiss)
                        .disabled(model.phase == .sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if model.phase == .sending {
                        ProgressView()
                    } else {
                        Button("Send", action: submit)
                            .disabled(!model.canSend)
                            .accessibilityIdentifier("feedbackSend")
                    }
                }
            }
        }
    #endif
}
