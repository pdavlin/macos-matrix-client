import Foundation
import Models
import Observation

/// What the form hands to the sender: the report's ID, the text and, if
/// the user keeps the box on, the screenshot. A second send of the same ID
/// replaces the report in the outbox.
public struct FeedbackSubmission: Equatable, Sendable {
    public let id: UUID
    public let text: String
    public let screenshotPNG: Data?

    public init(id: UUID = UUID(), text: String, screenshotPNG: Data?) {
        self.id = id
        self.text = text
        self.screenshotPNG = screenshotPNG
    }
}

/// The state of the feedback form (MATRIX-331), on the Mac and on iOS.
///
/// The app makes it with the send action, which knows the account and the
/// context, and gives it the screenshot, taken before the form shows: a
/// finished PNG, or the work that makes one (`prepareScreenshot(_:)`).
///
/// A refusal while the form shows: the form shows the problem, keeps the
/// text, and discards the refused report. A refusal after the form closed:
/// the outbox keeps the report, marked, and the next form shows it.
@MainActor @Observable
public final class FeedbackFormModel {
    public enum Phase: Equatable, Sendable {
        case editing
        case sending
        /// The server has the report, or the outbox keeps it for later.
        case finished(FeedbackOutcome)
    }

    public var text: String
    /// "Include a screenshot": on by default when a screenshot exists or
    /// is in preparation.
    public var includesScreenshot: Bool
    /// A PNG of the window, or nil when none could be made.
    public private(set) var screenshot: Data?
    /// The PNG is in preparation: the toggle shows progress.
    public private(set) var isPreparingScreenshot = false
    public private(set) var phase: Phase
    /// The line of a send that failed, while the user edits again.
    public private(set) var problem: String?
    /// Reports that the server refused when no form showed the refusal.
    public private(set) var refusals: [FeedbackRefusal]
    /// The ID of the report that the next send makes.
    public private(set) var reportID = UUID()
    /// The form closed: a refusal now stays in the outbox for the next form.
    public private(set) var isClosed = false

    @ObservationIgnored private let sendAction: @MainActor (FeedbackSubmission) async -> FeedbackOutcome
    @ObservationIgnored private let discardAction: @MainActor (UUID) async -> Void
    @ObservationIgnored private var screenshotTask: Task<Data?, Never>?
    /// Refused reports whose text is in the form: they go after a good send.
    @ObservationIgnored private var usedRefusals: [UUID] = []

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

    /// A swipe or a tap outside must not close the form: a send runs, or
    /// the form has text.
    public var blocksDismiss: Bool {
        phase == .sending || (phase == .editing && !text.isEmpty)
    }

    /// Makes the screenshot with `make`, away from the main actor, while the
    /// form shows. A send waits for it when the box is on.
    public func prepareScreenshot(_ make: @escaping @Sendable () async -> Data?) {
        let task = Task.detached(priority: .userInitiated) { await make() }
        screenshotTask = task
        isPreparingScreenshot = true
        includesScreenshot = true
        Task { [weak self] in
            let png = await task.value
            self?.screenshotDidFinish(png)
        }
    }

    private func screenshotDidFinish(_ png: Data?) {
        screenshot = png
        isPreparingScreenshot = false
        if png == nil { includesScreenshot = false }
    }

    public func send() async {
        guard canSend else { return }
        phase = .sending
        problem = nil
        let png: Data? = if includesScreenshot {
            if let screenshotTask {
                await screenshotTask.value
            } else {
                screenshot
            }
        } else {
            nil
        }
        let id = reportID
        let outcome = await sendAction(FeedbackSubmission(id: id, text: text, screenshotPNG: png))
        if outcome.isSent || outcome == .willRetry {
            phase = .finished(outcome)
            let used = usedRefusals
            usedRefusals = []
            for refusal in used {
                await discardAction(refusal)
            }
            return
        }
        // The text stays in the form.
        let showsRefusal = if case .refused = outcome {
            !isClosed
        } else {
            false
        }
        if showsRefusal {
            // A new ID before the form can send again: the next Send is a
            // new report, never the refused one.
            reportID = UUID()
        }
        phase = .editing
        problem = outcome.message
        if showsRefusal {
            // The user sees the refusal: the outbox need not keep it. A
            // closed form leaves it for the next form.
            await discardAction(id)
        }
        // `notSaved`: no report is kept, and a second send uses the same ID.
    }

    /// The form closed: Cancel, Done, Escape, or the window went.
    public func closed() {
        isClosed = true
    }

    /// Shows the refused reports that the outbox keeps.
    public func show(refusals: [FeedbackRefusal]) {
        self.refusals = refusals
    }

    /// Puts a refused report's text in the form. The outbox keeps the report
    /// until a send of the form goes well.
    public func useText(of refusal: FeedbackRefusal) {
        text = text.isEmpty ? refusal.text : text + "\n\n" + refusal.text
        refusals.removeAll { $0.id == refusal.id }
        usedRefusals.append(refusal.id)
    }

    public func discard(_ refusal: FeedbackRefusal) async {
        refusals.removeAll { $0.id == refusal.id }
        await discardAction(refusal.id)
    }
}
