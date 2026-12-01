import Foundation
import Observation

/// The state of one target of a broadcast run (MATRIX-168).
public enum BroadcastTargetState: Equatable, Sendable {
    /// Not sent. The state of every target before the run, and of the
    /// targets a stop left out.
    case waiting
    /// The send call is in flight.
    case sending
    /// The room's send queue has the message.
    case sent
    /// The send call threw. The value is a short reason for the user.
    case failed(String)
}

/// The counts of a broadcast run.
public struct BroadcastSummary: Equatable, Sendable {
    public var sent: Int
    public var failed: Int
    /// The targets that are still waiting, or in flight.
    public var notSent: Int

    public init(sent: Int = 0, failed: Int = 0, notSent: Int = 0) {
        self.sent = sent
        self.failed = failed
        self.notSent = notSent
    }

    /// The targets the run is done with: sent or failed.
    public var completed: Int {
        sent + failed
    }

    public var total: Int {
        sent + failed + notSent
    }
}

/// One broadcast: the same message to each target, one send at a time, in
/// order (MATRIX-168; contract §11, 2026-11-16, decision 2).
///
/// - A failure does not stop the run: the target becomes `.failed` and the
///   run continues.
/// - `stop()` ends the run after the send in flight. That send is not
///   abandoned: its target becomes `.sent` or `.failed`. The targets after
///   it stay `.waiting`. A stop does not recall what was sent.
/// - `retryFailed()` sends again to the failed targets only. A target that
///   is `.sent` never gets a second message.
///
/// MATRIX-177: an image broadcast (contract §11, 2026-12-01). The targets in
/// `sharedUploadTargetIds` (the unencrypted chats) get the image from one
/// shared upload: `upload` runs one time, before the first send, and each
/// of these targets gets `.uploadedImage` with its result. Every other
/// target (an encrypted chat, or one whose encryption is unknown) gets
/// `.ownImage`: the room's send queue uploads and encrypts the image for
/// that room. With no shared-upload target there is no shared upload.
///
/// - While the upload runs the phase is `.uploading`. A failed upload makes
///   the phase `.uploadFailed`: no chat got the message, and
///   `retryUpload()` tries again. `stop()` in either phase ends the run with
///   nothing sent.
/// - A retry of failed targets uses the upload the run already has.
///
/// The send, the upload, and the pause are injected, so tests use no
/// network and no clock.
///
/// ```swift
/// let run = BroadcastRun(targets: targets, text: "Lunch at noon",
///                        send: { target, text in try await client.send(text, to: target.roomId) },
///                        pause: { try? await Task.sleep(for: .milliseconds(400)) })
/// await run.start()
/// // run.summary == BroadcastSummary(sent: 3, failed: 0, notSent: 0)
/// ```
@MainActor @Observable
public final class BroadcastRun {
    /// What one target gets (MATRIX-177).
    public enum Delivery: Equatable, Sendable {
        /// The text message.
        case text(String)
        /// The image from the shared upload: an unencrypted chat.
        case uploadedImage(BroadcastImage, BroadcastUpload)
        /// The image, which the room's send queue uploads (and encrypts) for
        /// this room only: an encrypted chat, or one whose encryption is
        /// unknown.
        case ownImage(BroadcastImage)
    }

    public typealias Send = @MainActor (_ target: BroadcastTarget, _ delivery: Delivery) async throws -> Void
    public typealias TextSend = @MainActor (_ target: BroadcastTarget, _ text: String) async throws -> Void
    public typealias Upload = @MainActor (_ image: BroadcastImage) async throws -> BroadcastUpload
    public typealias Pause = @MainActor () async -> Void

    public enum Phase: Equatable, Sendable {
        /// Before `start()`.
        case idle
        /// The shared image upload is in flight (MATRIX-177). No send has
        /// started.
        case uploading
        /// The shared image upload failed (MATRIX-177). No chat got the
        /// message. The value is a short reason for the user.
        case uploadFailed(String)
        /// Sends are in progress.
        case running
        /// `stop()` was called and one send is still in flight.
        case stopping
        /// The run ended: all targets done, or stopped.
        case finished
    }

    /// Why a target has no image to send.
    public enum UploadError: LocalizedError, Equatable {
        /// The run has no upload call, or no upload result.
        case unavailable

        public var errorDescription: String? {
            "The image cannot be uploaded."
        }
    }

    /// The longest failure reason the run keeps.
    public static let reasonLimit = 120

    /// The targets, in send order.
    public let targets: [BroadcastTarget]
    /// The message every target gets.
    public let message: BroadcastMessage
    /// The IDs of the targets that get the image from the shared upload.
    /// Empty for a text broadcast.
    public let sharedUploadTargetIds: Set<String>
    public private(set) var phase: Phase = .idle
    /// The state of each target, by target ID.
    public private(set) var states: [String: BroadcastTargetState]
    /// The shared upload, when it is done.
    public private(set) var sharedUpload: BroadcastUpload?

    @ObservationIgnored private let send: Send
    @ObservationIgnored private let upload: Upload?
    @ObservationIgnored private let pause: Pause
    @ObservationIgnored private var stopRequested = false

    /// - Parameters:
    ///   - targets: the checked targets, in sidebar order. A second target
    ///     with an ID or a room the list already holds is dropped, so no
    ///     room gets the message twice.
    ///   - message: the text, or the image with its caption.
    ///   - sharedUploadTargetIds: for an image, the targets that get the
    ///     shared upload (`BroadcastImageRoute`). Ignored for a text.
    ///   - send: sends the message to one target. A throw is a failure.
    ///   - upload: uploads the image one time for the shared-upload targets.
    ///     Nil for a text broadcast.
    ///   - pause: waits between two sends.
    public init(
        targets: [BroadcastTarget],
        message: BroadcastMessage,
        sharedUploadTargetIds: Set<String> = [],
        send: @escaping Send,
        upload: Upload? = nil,
        pause: @escaping Pause
    ) {
        var seenIds = Set<String>()
        var seenRooms = Set<String>()
        let unique = targets.filter { seenIds.insert($0.id).inserted && seenRooms.insert($0.roomId).inserted }
        self.targets = unique
        self.message = message
        if case .image = message {
            self.sharedUploadTargetIds = sharedUploadTargetIds.intersection(unique.map(\.id))
        } else {
            self.sharedUploadTargetIds = []
        }
        self.send = send
        self.upload = upload
        self.pause = pause
        self.states = Dictionary(uniqueKeysWithValues: unique.map { ($0.id, BroadcastTargetState.waiting) })
    }

    /// A text broadcast (MATRIX-168).
    ///
    /// - Parameters:
    ///   - targets: the checked targets, as for the designated init.
    ///   - text: the message.
    ///   - send: sends the text to one target. A throw is a failure.
    ///   - pause: waits between two sends.
    public convenience init(targets: [BroadcastTarget], text: String, send: @escaping TextSend, pause: @escaping Pause) {
        self.init(
            targets: targets,
            message: .text(text),
            send: { target, delivery in
                if case let .text(text) = delivery {
                    try await send(target, text)
                }
            },
            pause: pause
        )
    }

    /// Whether the run uploads the image one time before the sends.
    public var needsSharedUpload: Bool {
        !sharedUploadTargetIds.isEmpty
    }

    /// The state of a target. A target the run does not hold is waiting.
    public func state(of targetId: String) -> BroadcastTargetState {
        states[targetId] ?? .waiting
    }

    /// Whether the run is busy: the shared upload or the sends are in
    /// progress, or one send is still in flight.
    public var isActive: Bool {
        phase == .uploading || phase == .running || phase == .stopping
    }

    public var summary: BroadcastSummary {
        var summary = BroadcastSummary()
        for target in targets {
            switch state(of: target.id) {
            case .sent: summary.sent += 1
            case .failed: summary.failed += 1
            case .waiting, .sending: summary.notSent += 1
            }
        }
        return summary
    }

    /// Uploads the image if the run needs it, then sends to every waiting
    /// target, in order. Returns when the run ends or the upload fails.
    /// Does nothing if the run started before.
    public func start() async {
        guard phase == .idle else { return }
        guard await uploadIfNeeded() else { return }
        await run(targets.map(\.id))
    }

    /// Tries the shared upload again after it failed, then sends to every
    /// target. Does nothing in another phase.
    public func retryUpload() async {
        guard case .uploadFailed = phase else { return }
        guard await uploadIfNeeded() else { return }
        await run(targets.map(\.id))
    }

    /// Ends the run after the send in flight. Before the first send (the
    /// upload is in flight, or it failed) it ends the run at once with
    /// nothing sent: an upload in flight finishes, and the run does not use
    /// its result. Does nothing if no run is in progress.
    public func stop() {
        switch phase {
        case .running:
            stopRequested = true
            phase = .stopping
        case .uploading, .uploadFailed:
            stopRequested = true
            phase = .finished
        case .idle, .stopping, .finished:
            break
        }
    }

    /// Sends again to the failed targets, in order. Returns when that run
    /// ends. Does nothing while a run is in progress or with no failure.
    public func retryFailed() async {
        guard phase == .finished else { return }
        let failedIds = targets.map(\.id).filter {
            if case .failed = state(of: $0) {
                return true
            }
            return false
        }
        guard !failedIds.isEmpty else { return }
        for id in failedIds {
            states[id] = .waiting
        }
        await run(failedIds)
    }

    /// What a target gets, or nil when it needs the shared upload and the
    /// run has none.
    public func delivery(for target: BroadcastTarget) -> Delivery? {
        switch message {
        case let .text(text):
            return .text(text)
        case let .image(image):
            guard sharedUploadTargetIds.contains(target.id) else { return .ownImage(image) }
            return sharedUpload.map { .uploadedImage(image, $0) }
        }
    }

    /// Runs the shared upload if the run needs it and has none yet.
    ///
    /// - Returns: true if the sends can start.
    private func uploadIfNeeded() async -> Bool {
        guard case let .image(image) = message, needsSharedUpload, sharedUpload == nil else { return true }
        phase = .uploading
        stopRequested = false
        do {
            guard let upload else { throw UploadError.unavailable }
            let result = try await upload(image)
            // A stop during the upload ended the run.
            guard phase == .uploading else { return false }
            sharedUpload = result
            return true
        } catch {
            guard phase == .uploading else { return false }
            phase = .uploadFailed(Self.reason(for: error))
            return false
        }
    }

    private func run(_ ids: [String]) async {
        let wanted = Set(ids)
        phase = .running
        stopRequested = false
        var isFirst = true
        for target in targets where wanted.contains(target.id) {
            if stopRequested { break }
            // Only a waiting target gets a send, so nothing is sent twice.
            guard state(of: target.id) == .waiting else { continue }
            if !isFirst {
                await pause()
                if stopRequested { break }
            }
            isFirst = false
            states[target.id] = .sending
            do {
                guard let delivery = delivery(for: target) else { throw UploadError.unavailable }
                try await send(target, delivery)
                states[target.id] = .sent
            } catch {
                states[target.id] = .failed(Self.reason(for: error))
            }
        }
        phase = .finished
    }

    /// A short reason for a failed send: the error's own description, on
    /// one line, cut to `reasonLimit` characters.
    public static func reason(for error: any Error) -> String {
        let description = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        let oneLine = description
            .split(whereSeparator: \.isNewline)
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !oneLine.isEmpty else { return "The message was not sent." }
        guard oneLine.count > reasonLimit else { return oneLine }
        return String(oneLine.prefix(reasonLimit - 1)) + "…"
    }
}
