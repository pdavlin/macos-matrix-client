import Foundation
@testable import Models
import Testing

/// MATRIX-177: an image broadcast. The unencrypted chats share one upload,
/// every other chat gets its own upload through its send queue, and the run
/// has an upload phase before the first send. The send, the upload, and the
/// pause are injected: no test here uses a clock or a network.
@MainActor
struct BroadcastImageRunTests {
    private struct UploadFailure: LocalizedError {
        var errorDescription: String? {
            "The server refused the upload."
        }
    }

    private struct SendFailure: LocalizedError {
        var errorDescription: String? {
            "The room refused the message."
        }
    }

    private static let upload = BroadcastUpload(url: "mxc://example.org/image", thumbnailUrl: "mxc://example.org/thumb")

    fileprivate static let image = BroadcastImage(
        attachment: ComposerAttachment(
            id: UUID(uuidString: "00000000-0000-0000-0000-000000000177") ?? UUID(),
            source: .data(Data([0x89, 0x50, 0x4E, 0x47])),
            filename: "poster.png",
            kind: .image,
            mimeType: "image/png",
            byteCount: 4,
            measurement: .empty
        ),
        caption: "The new poster"
    )

    /// Records the uploads, the sends, and the pauses of a run.
    @MainActor
    private final class Recorder {
        var uploadCount = 0
        var deliveries: [String: BroadcastRun.Delivery] = [:]
        var sentRoomIds: [String] = []
        /// The uploads that throw, from the first. Each upload takes one.
        var failingUploads = 0
        var failingRoomIds: Set<String> = []
        /// Runs in each upload, before it returns.
        var onUpload: () -> Void = {}
        /// Runs in each send, before it returns, with the room ID.
        var onSend: (String) -> Void = { _ in }
        /// The run phase when each send started.
        var phasesAtSend: [BroadcastRun.Phase] = []
        weak var run: BroadcastRun?

        func makeRun(_ targets: [BroadcastTarget], shared: Set<String>) -> BroadcastRun {
            let run = BroadcastRun(
                targets: targets,
                message: .image(BroadcastImageRunTests.image),
                sharedUploadTargetIds: shared,
                send: { target, delivery in
                    self.sentRoomIds.append(target.roomId)
                    self.deliveries[target.id] = delivery
                    if let phase = self.run?.phase {
                        self.phasesAtSend.append(phase)
                    }
                    self.onSend(target.roomId)
                    if self.failingRoomIds.contains(target.roomId) {
                        throw SendFailure()
                    }
                },
                upload: { _ in
                    self.uploadCount += 1
                    self.onUpload()
                    if self.failingUploads > 0 {
                        self.failingUploads -= 1
                        throw UploadFailure()
                    }
                    return BroadcastImageRunTests.upload
                },
                pause: {}
            )
            self.run = run
            return run
        }
    }

    private func makeTargets(_ ids: [String]) -> [BroadcastTarget] {
        ids.map { BroadcastTarget(id: $0, row: ChatListRowModel(id: $0, title: $0), roomId: $0) }
    }

    // MARK: - Route

    @Test func onlyAKnownUnencryptedRoomSharesTheUpload() {
        #expect(BroadcastImageRoute.route(for: .notEncrypted) == .sharedUpload)
        #expect(BroadcastImageRoute.route(for: .encrypted) == .ownUpload)
        #expect(BroadcastImageRoute.route(for: .unknown) == .ownUpload)
        #expect(BroadcastImageRoute.route(for: nil) == .ownUpload)
    }

    @Test func sharedUploadTargetsAreTheUnencryptedRooms() {
        let targets = makeTargets(["!plain", "!secret", "!unknown", "!gone"])
        let states: [String: EncryptionState] = ["!plain": .notEncrypted, "!secret": .encrypted, "!unknown": .unknown]
        let shared = BroadcastImageRoute.sharedUploadTargetIds(targets) { states[$0] }
        #expect(shared == ["!plain"])
    }

    // MARK: - Split

    /// The unencrypted chats share one upload. Each encrypted chat gets the
    /// image with its own upload.
    @Test func mixedTargetsUploadOneTime() async {
        let recorder = Recorder()
        let run = recorder.makeRun(makeTargets(["!a", "!secret", "!b", "!c"]), shared: ["!a", "!b", "!c"])
        #expect(run.needsSharedUpload)

        await run.start()

        #expect(recorder.uploadCount == 1)
        #expect(run.sharedUpload == Self.upload)
        #expect(recorder.sentRoomIds == ["!a", "!secret", "!b", "!c"])
        #expect(recorder.deliveries["!a"] == .uploadedImage(Self.image, Self.upload))
        #expect(recorder.deliveries["!b"] == .uploadedImage(Self.image, Self.upload))
        #expect(recorder.deliveries["!c"] == .uploadedImage(Self.image, Self.upload))
        #expect(recorder.deliveries["!secret"] == .ownImage(Self.image))
        #expect(run.summary == BroadcastSummary(sent: 4, failed: 0, notSent: 0))
        #expect(run.phase == .finished)
    }

    /// Every chat is encrypted: there is no shared upload.
    @Test func allEncryptedHasNoSharedUpload() async {
        let recorder = Recorder()
        let run = recorder.makeRun(makeTargets(["!x", "!y"]), shared: [])
        #expect(!run.needsSharedUpload)

        await run.start()

        #expect(recorder.uploadCount == 0)
        #expect(run.sharedUpload == nil)
        #expect(recorder.deliveries["!x"] == .ownImage(Self.image))
        #expect(recorder.deliveries["!y"] == .ownImage(Self.image))
        #expect(run.summary == BroadcastSummary(sent: 2, failed: 0, notSent: 0))
    }

    /// A shared-upload ID that is not a target is dropped.
    @Test func sharedIdsOutsideTheTargetsAreIgnored() {
        let recorder = Recorder()
        let run = recorder.makeRun(makeTargets(["!x"]), shared: ["!other"])
        #expect(run.sharedUploadTargetIds.isEmpty)
        #expect(!run.needsSharedUpload)
    }

    /// A text run never uploads, whatever the shared IDs say.
    @Test func textRunHasNoSharedUpload() {
        let run = BroadcastRun(
            targets: makeTargets(["!a"]),
            message: .text("Hello"),
            sharedUploadTargetIds: ["!a"],
            send: { _, _ in },
            pause: {}
        )
        #expect(!run.needsSharedUpload)
        #expect(run.delivery(for: run.targets[0]) == .text("Hello"))
    }

    // MARK: - Upload phase

    /// The upload comes before the first send: no chat, encrypted or not,
    /// gets a send while it is in flight.
    @Test func uploadPhaseComesBeforeAnySend() async {
        let recorder = Recorder()
        let run = recorder.makeRun(makeTargets(["!secret", "!a"]), shared: ["!a"])
        var phaseInUpload: BroadcastRun.Phase?
        var activeInUpload = false
        recorder.onUpload = {
            phaseInUpload = run.phase
            activeInUpload = run.isActive
        }

        await run.start()

        #expect(phaseInUpload == .uploading)
        #expect(activeInUpload)
        #expect(recorder.phasesAtSend == [.running, .running])
    }

    /// A failed upload stops the run before any send. Retry Upload uploads
    /// again and then sends to every target.
    @Test func failedUploadSendsNothingAndRetryWorks() async {
        let recorder = Recorder()
        recorder.failingUploads = 1
        let run = recorder.makeRun(makeTargets(["!secret", "!a", "!b"]), shared: ["!a", "!b"])

        await run.start()

        #expect(run.phase == .uploadFailed("The server refused the upload."))
        #expect(!run.isActive)
        #expect(recorder.sentRoomIds.isEmpty)
        #expect(run.summary == BroadcastSummary(sent: 0, failed: 0, notSent: 3))
        // A retry of failed targets does nothing in this phase.
        await run.retryFailed()
        #expect(recorder.sentRoomIds.isEmpty)

        await run.retryUpload()

        #expect(recorder.uploadCount == 2)
        #expect(recorder.sentRoomIds == ["!secret", "!a", "!b"])
        #expect(run.summary == BroadcastSummary(sent: 3, failed: 0, notSent: 0))
        #expect(run.phase == .finished)
    }

    /// A second failure keeps the failed phase, with the new reason.
    @Test func retryUploadCanFailAgain() async {
        let recorder = Recorder()
        recorder.failingUploads = 2
        let run = recorder.makeRun(makeTargets(["!a"]), shared: ["!a"])
        await run.start()
        await run.retryUpload()
        #expect(recorder.uploadCount == 2)
        #expect(run.phase == .uploadFailed("The server refused the upload."))
        #expect(recorder.sentRoomIds.isEmpty)
    }

    /// Stop while the upload is in flight: the run ends with nothing sent,
    /// and the upload's result is not used.
    @Test func stopDuringUploadSendsNothing() async {
        let recorder = Recorder()
        let run = recorder.makeRun(makeTargets(["!secret", "!a"]), shared: ["!a"])
        recorder.onUpload = { run.stop() }

        await run.start()

        #expect(run.phase == .finished)
        #expect(run.sharedUpload == nil)
        #expect(recorder.sentRoomIds.isEmpty)
        #expect(run.summary == BroadcastSummary(sent: 0, failed: 0, notSent: 2))
        // Stop has no resume.
        await run.retryUpload()
        await run.retryFailed()
        #expect(recorder.sentRoomIds.isEmpty)
    }

    /// Stop after a failed upload (the sheet closes): the run ends.
    @Test func stopAfterFailedUploadEndsTheRun() async {
        let recorder = Recorder()
        recorder.failingUploads = 1
        let run = recorder.makeRun(makeTargets(["!a"]), shared: ["!a"])
        await run.start()
        run.stop()
        #expect(run.phase == .finished)
        await run.retryUpload()
        #expect(recorder.uploadCount == 1)
        #expect(recorder.sentRoomIds.isEmpty)
    }

    /// A retry of failed sends uses the upload the run has: no second
    /// upload.
    @Test func retryFailedReusesTheUpload() async {
        let recorder = Recorder()
        recorder.failingRoomIds = ["!b", "!secret"]
        let run = recorder.makeRun(makeTargets(["!a", "!b", "!secret"]), shared: ["!a", "!b"])
        await run.start()
        #expect(run.summary == BroadcastSummary(sent: 1, failed: 2, notSent: 0))

        recorder.failingRoomIds = []
        recorder.sentRoomIds = []
        await run.retryFailed()

        #expect(recorder.uploadCount == 1)
        #expect(recorder.sentRoomIds == ["!b", "!secret"])
        #expect(recorder.deliveries["!b"] == .uploadedImage(Self.image, Self.upload))
        #expect(recorder.deliveries["!secret"] == .ownImage(Self.image))
        #expect(run.summary == BroadcastSummary(sent: 3, failed: 0, notSent: 0))
    }

    /// A stop during a send keeps the MATRIX-168 rule with an image: that
    /// send finishes, the rest stay waiting.
    @Test func stopDuringImageSendFinishesThatSend() async {
        let recorder = Recorder()
        let run = recorder.makeRun(makeTargets(["!a", "!b", "!c"]), shared: ["!a", "!b", "!c"])
        recorder.onSend = { roomId in
            if roomId == "!b" {
                run.stop()
            }
        }

        await run.start()

        #expect(recorder.sentRoomIds == ["!a", "!b"])
        #expect(run.state(of: "!b") == .sent)
        #expect(run.state(of: "!c") == .waiting)
        #expect(run.summary == BroadcastSummary(sent: 2, failed: 0, notSent: 1))
        #expect(run.phase == .finished)
    }

    /// No upload call: the shared targets fail, the others still get the
    /// image.
    @Test func missingUploadCallFailsTheUpload() async {
        var sent: [String] = []
        let run = BroadcastRun(
            targets: makeTargets(["!a"]),
            message: .image(Self.image),
            sharedUploadTargetIds: ["!a"],
            send: { target, _ in sent.append(target.roomId) },
            pause: {}
        )
        await run.start()
        #expect(run.phase == .uploadFailed("The image cannot be uploaded."))
        #expect(sent.isEmpty)
    }
}

/// MATRIX-177: the draft of an image broadcast.
@MainActor
struct BroadcastImageDraftTests {
    private func makeTargets(_ ids: [String]) -> [BroadcastTarget] {
        ids.map { BroadcastTarget(id: $0, row: ChatListRowModel(id: $0, title: $0), roomId: $0) }
    }

    @Test func draftWithImageNeedsNoCaption() {
        let targets = makeTargets(["!a"])
        var draft = BroadcastDraft(targets: targets)
        #expect(!draft.canReview(targets: targets))
        draft.image = BroadcastImageRunTests.image.attachment
        #expect(draft.canReview(targets: targets))
        #expect(draft.outgoingMessage == .image(BroadcastImage(attachment: BroadcastImageRunTests.image.attachment, caption: nil)))
        draft.text = "  The new poster \n"
        #expect(draft.outgoingMessage == .image(BroadcastImageRunTests.image))
        draft.image = nil
        #expect(draft.outgoingMessage == .text("The new poster"))
    }

    /// Review waits for the measurement (the size and the thumbnail).
    @Test func draftWaitsForTheMeasurement() {
        let targets = makeTargets(["!a"])
        var attachment = BroadcastImageRunTests.image.attachment
        attachment.measurement = nil
        let draft = BroadcastDraft(text: "", selectedIds: ["!a"], image: attachment)
        #expect(!draft.canReview(targets: targets))
        let none = BroadcastDraft(text: "", selectedIds: [], image: BroadcastImageRunTests.image.attachment)
        #expect(!none.canReview(targets: targets))
    }
}
