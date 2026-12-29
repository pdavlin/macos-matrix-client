import Foundation
import Models
import Observation

/// What the form hands to the sender: the text and, if the user keeps the
/// box on, the screenshot.
public struct FeedbackSubmission: Equatable, Sendable {
    public let text: String
    public let screenshotPNG: Data?

    public init(text: String, screenshotPNG: Data?) {
        self.text = text
        self.screenshotPNG = screenshotPNG
    }
}

/// The state of the feedback form (MATRIX-331), on the Mac and on iOS.
///
/// The app makes it with the screenshot, taken before the form shows, and
/// with the send action, which knows the account and the context.
@MainActor @Observable
public final class FeedbackFormModel {
    public enum Phase: Equatable, Sendable {
        case editing
        case sending
        /// The server has the report, or the outbox keeps it for later.
        case finished(FeedbackOutcome)
    }

    public var text: String
    /// "Include a screenshot of this window": on by default when a
    /// screenshot exists.
    public var includesScreenshot: Bool
    /// A PNG of the window, or nil when none could be made.
    public let screenshot: Data?
    public private(set) var phase: Phase
    /// The line of a send that failed, while the user edits again.
    public private(set) var problem: String?
    /// Reports that the server refused after their form closed.
    public private(set) var refusals: [FeedbackRefusal]

    @ObservationIgnored private let sendAction: @MainActor (FeedbackSubmission) async -> FeedbackOutcome
    @ObservationIgnored private let discardAction: @MainActor (UUID) async -> Void

    public init(
        text: String = "",
        screenshot: Data?,
        refusals: [FeedbackRefusal] = [],
        phase: Phase = .editing,
        problem: String? = nil,
        send: @escaping @MainActor (FeedbackSubmission) async -> FeedbackOutcome,
        discard: @escaping @MainActor (UUID) async -> Void = { _ in }
    ) {
        self.text = text
        self.screenshot = screenshot
        includesScreenshot = screenshot != nil
        self.refusals = refusals
        self.phase = phase
        self.problem = problem
        sendAction = send
        discardAction = discard
    }

    public var canSend: Bool {
        phase == .editing && FeedbackPayload.isSendable(text)
    }

    /// The text is over the server's 10000 code points.
    public var isTooLong: Bool {
        FeedbackPayload.cleanText(text).unicodeScalars.count > FeedbackPayload.maxTextLength
    }

    /// The server has the report: the form closes by itself.
    public var closesBySelf: Bool {
        if case let .finished(outcome) = phase {
            outcome.isSent
        } else {
            false
        }
    }

    public func send() async {
        guard canSend else { return }
        phase = .sending
        problem = nil
        let outcome = await sendAction(FeedbackSubmission(text: text, screenshotPNG: includesScreenshot ? screenshot : nil))
        if outcome.isSent || outcome == .willRetry {
            phase = .finished(outcome)
        } else {
            // Refused, not kept: the text stays in the form.
            phase = .editing
            problem = outcome.message
        }
    }

    /// Shows the refused reports that the outbox keeps.
    public func show(refusals: [FeedbackRefusal]) {
        self.refusals = refusals
    }

    /// Puts a refused report's text in the form, and removes the report.
    public func useText(of refusal: FeedbackRefusal) async {
        text = text.isEmpty ? refusal.text : text + "\n\n" + refusal.text
        await discard(refusal)
    }

    public func discard(_ refusal: FeedbackRefusal) async {
        refusals.removeAll { $0.id == refusal.id }
        await discardAction(refusal.id)
    }
}
