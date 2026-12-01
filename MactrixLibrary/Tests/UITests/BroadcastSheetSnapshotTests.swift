import AppKit
import Models
import SnapshotTesting
import SwiftUI
import Testing
@testable import UI

/// Snapshots of the broadcast sheet (MATRIX-168): the compose step, the
/// review step at 3 and at 21 targets (the typed count), a run in progress,
/// and a finished run with one failure. MATRIX-172: the compose step shows
/// the source line ("All 5 chats of Work"), and a list with missing chats
/// shows how many and why in the compose and the review steps. MATRIX-177:
/// the compose and the review steps with an image, a rejected image, and
/// the upload in flight and failed.
///
/// The sheet has text fields, so every test uses `assertTextFieldSnapshot`.
/// The spinner uses the static stand-in. The loader has no image, so each
/// avatar draws its initials. Local gate only, as the other snapshots
/// (contract R-8).
@MainActor
struct BroadcastSheetSnapshotTests {
    /// Serves no image: the avatars draw their placeholders.
    private struct NoImageLoader: ImageLoader {
        func cachedImage(matrixUrl _: String) -> Image? {
            nil
        }

        func loadImage(matrixUrl _: String, size _: CGSize?) async throws -> Image? {
            nil
        }
    }

    private static let names = [
        "Design Team", "Seth Redacted", "Launch Planning", "Ana Example", "Support Rota", "Billing", "Bob Example",
        "Carol Example", "Dave Example", "Eve Example", "Frank Example", "Grace Example", "Heidi Example",
        "Ivan Example", "Judy Example", "Mallory Example", "Niaj Example", "Olivia Example", "Peggy Example",
        "Rupert Example", "Sybil Example",
    ]

    private func makeTargets(_ count: Int) -> [BroadcastTarget] {
        Self.names.prefix(count).enumerated().map { index, name in
            let id = "!room\(index):example.org"
            let row = ChatListRowModel(id: id, title: name, isDirect: name.hasSuffix("Example"), network: .slack)
            return BroadcastTarget(id: id, row: row, roomId: id)
        }
    }

    private func host(_ view: some View) -> NSViewController {
        let controller = NSHostingController(
            rootView: view
                .environment(\.usesStaticProgressIndicators, true)
                .environment(\.locale, Locale(identifier: "en_US"))
                .background(Color(NSColor.windowBackgroundColor))
        )
        controller.view.frame.size = controller.view.fittingSize
        // Pin the appearance, so the snapshot does not flip with dark mode.
        controller.view.appearance = NSAppearance(named: .aqua)
        return controller
    }

    private func sheet(
        targets: [BroadcastTarget],
        gap: BroadcastTargetGap? = nil,
        draft: BroadcastDraft,
        typedCount: String = "",
        step: BroadcastSheetStep,
        states: [String: BroadcastTargetState] = [:],
        phase: BroadcastRun.Phase = .idle
    ) -> some View {
        BroadcastSheet(
            filterName: "Work",
            targets: targets,
            gap: gap,
            draft: .constant(draft),
            typedCount: .constant(typedCount),
            step: step,
            states: states,
            phase: phase,
            imageLoader: NoImageLoader(),
            actions: BroadcastSheetActions()
        )
    }

    private static let message = "The office is closed on Friday. **Please** move your meetings."

    private func makeDraft(_ targets: [BroadcastTarget]) -> BroadcastDraft {
        var draft = BroadcastDraft(targets: targets)
        draft.text = Self.message
        return draft
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func compose() {
        let targets = makeTargets(5)
        var draft = makeDraft(targets)
        draft.setSelected(false, id: targets[3].id)
        assertTextFieldSnapshot(of: host(sheet(targets: targets, draft: draft, step: .compose)), as: .scaledImage)
    }

    /// An empty draft: the placeholder shows and Review is disabled.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func composeEmpty() {
        let targets = makeTargets(3)
        assertTextFieldSnapshot(
            of: host(sheet(targets: targets, draft: BroadcastDraft(targets: targets), step: .compose)),
            as: .scaledImage
        )
    }

    /// MATRIX-172: the label names 2 chats the account's list does not hold.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func composeWithMissingChats() {
        let targets = makeTargets(5)
        let gap = BroadcastTargetGap(reason: .notInAccountList, count: 2)
        assertTextFieldSnapshot(
            of: host(sheet(targets: targets, gap: gap, draft: makeDraft(targets), step: .compose)),
            as: .scaledImage
        )
    }

    /// MATRIX-172: the review step repeats the missing chats.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func reviewWithMissingChats() {
        let targets = makeTargets(3)
        let gap = BroadcastTargetGap(reason: .accountListNotLoaded, count: nil)
        assertTextFieldSnapshot(
            of: host(sheet(targets: targets, gap: gap, draft: makeDraft(targets), step: .review)),
            as: .scaledImage
        )
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func reviewWithThreeTargets() {
        let targets = makeTargets(3)
        assertTextFieldSnapshot(of: host(sheet(targets: targets, draft: makeDraft(targets), step: .review)), as: .scaledImage)
    }

    /// Above 20 targets: the count field shows, and the send button is
    /// disabled until the count is typed.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func reviewWithTwentyOneTargets() {
        let targets = makeTargets(21)
        assertTextFieldSnapshot(of: host(sheet(targets: targets, draft: makeDraft(targets), step: .review)), as: .scaledImage)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func reviewWithTwentyOneTargetsConfirmed() {
        let targets = makeTargets(21)
        assertTextFieldSnapshot(
            of: host(sheet(targets: targets, draft: makeDraft(targets), typedCount: "21", step: .review)),
            as: .scaledImage
        )
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func sending() {
        let targets = makeTargets(4)
        let states: [String: BroadcastTargetState] = [
            targets[0].id: .sent, targets[1].id: .sending, targets[2].id: .waiting, targets[3].id: .waiting,
        ]
        assertTextFieldSnapshot(
            of: host(sheet(targets: targets, draft: makeDraft(targets), step: .progress, states: states, phase: .running)),
            as: .scaledImage
        )
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func finishedWithOneFailure() {
        let targets = makeTargets(4)
        let states: [String: BroadcastTargetState] = [
            targets[0].id: .sent,
            targets[1].id: .failed("The chat was not found."),
            targets[2].id: .sent,
            targets[3].id: .sent,
        ]
        assertTextFieldSnapshot(
            of: host(sheet(targets: targets, draft: makeDraft(targets), step: .progress, states: states, phase: .finished)),
            as: .scaledImage
        )
    }

    // MARK: - Image (MATRIX-177)

    /// A 4:3 PNG with two color bands, drawn in code so the bytes are the
    /// same on each run.
    private static let imagePNG: Data = {
        let width = 160
        let height = 120
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return Data() }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor(deviceRed: 0.2, green: 0.45, blue: 0.85, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSColor(deviceRed: 0.95, green: 0.7, blue: 0.2, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height / 3).fill()
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:]) ?? Data()
    }()

    private static let imageAttachment = ComposerAttachment(
        source: .data(imagePNG),
        filename: "office-poster.png",
        kind: .image,
        mimeType: "image/png",
        byteCount: 245_000,
        measurement: MediaMeasurement(
            width: 1600, height: 1200, isAnimated: false,
            preview: MediaThumbnail(data: imagePNG, width: 160, height: 120, mimeType: "image/png")
        )
    )

    private func makeImageDraft(_ targets: [BroadcastTarget], caption: String = "The new office poster.") -> BroadcastDraft {
        var draft = BroadcastDraft(targets: targets)
        draft.text = caption
        draft.image = Self.imageAttachment
        return draft
    }

    /// The image chip above the caption field.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func composeWithImage() {
        let targets = makeTargets(3)
        assertTextFieldSnapshot(of: host(sheet(targets: targets, draft: makeImageDraft(targets), step: .compose)), as: .scaledImage)
    }

    /// No caption: the field shows its placeholder, and Review is enabled.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func composeWithImageNoCaption() {
        let targets = makeTargets(3)
        assertTextFieldSnapshot(
            of: host(sheet(targets: targets, draft: makeImageDraft(targets, caption: ""), step: .compose)),
            as: .scaledImage
        )
    }

    /// A rejected drop: the Add Image button with the notice.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func composeWithImageNotice() {
        let targets = makeTargets(3)
        let view = BroadcastSheet(
            filterName: "Work",
            targets: targets,
            draft: .constant(BroadcastDraft(targets: targets)),
            typedCount: .constant(""),
            step: .compose,
            imageLoader: NoImageLoader(),
            imageNotice: "A broadcast sends a JPEG, PNG, GIF, or WebP image. Other files cannot be sent.",
            actions: BroadcastSheetActions()
        )
        assertTextFieldSnapshot(of: host(view), as: .scaledImage)
    }

    /// The thumbnail and the caption.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func reviewWithImage() {
        let targets = makeTargets(3)
        assertTextFieldSnapshot(of: host(sheet(targets: targets, draft: makeImageDraft(targets), step: .review)), as: .scaledImage)
    }

    /// The shared upload is in flight: no chat got a send yet.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func uploadingImage() {
        let targets = makeTargets(3)
        assertTextFieldSnapshot(
            of: host(sheet(targets: targets, draft: makeImageDraft(targets), step: .progress, phase: .uploading)),
            as: .scaledImage
        )
    }

    /// The shared upload failed: Retry Upload and Close.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func imageUploadFailed() {
        let targets = makeTargets(3)
        assertTextFieldSnapshot(
            of: host(sheet(
                targets: targets,
                draft: makeImageDraft(targets),
                step: .progress,
                phase: .uploadFailed("The server refused the upload.")
            )),
            as: .scaledImage
        )
    }

    /// A stop left two targets out.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func finishedAfterStop() {
        let targets = makeTargets(4)
        let states: [String: BroadcastTargetState] = [targets[0].id: .sent, targets[1].id: .sent]
        assertTextFieldSnapshot(
            of: host(sheet(targets: targets, draft: makeDraft(targets), step: .progress, states: states, phase: .finished)),
            as: .scaledImage
        )
    }
}
