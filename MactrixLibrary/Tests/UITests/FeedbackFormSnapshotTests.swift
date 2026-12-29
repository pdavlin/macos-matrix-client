import AppKit
import Models
import SnapshotTesting
import SwiftUI
import Testing
@testable import UI

/// MATRIX-331: the Mac feedback sheet, in light and dark: the empty form,
/// a typed text, a failed send, an earlier refused report, and the two
/// results. The text is not focused, so no caret draws. Local gate only, as
/// the other snapshots (contract R-8).
@MainActor
struct FeedbackFormSnapshotTests {
    private static let png = FeedbackPayload.pngSignature + Data(repeating: 7, count: 100)
    private static let text = "The chat list jumps to the top when a message arrives in a muted chat."

    private func host(_ model: FeedbackFormModel, appearance: NSAppearance.Name = .aqua) -> NSViewController {
        let controller = NSHostingController(
            rootView: FeedbackForm(model: model, focusesText: false, close: {})
                .environment(\.usesStaticProgressIndicators, true)
                .environment(\.locale, Locale(identifier: "en_US"))
                .background(Color(NSColor.windowBackgroundColor))
        )
        controller.view.appearance = NSAppearance(named: appearance)
        controller.view.frame.size = controller.view.fittingSize
        return controller
    }

    private func model(
        text: String = "",
        screenshot: Data? = png,
        refusals: [FeedbackRefusal] = [],
        phase: FeedbackFormModel.Phase = .editing,
        problem: String? = nil
    ) -> FeedbackFormModel {
        FeedbackFormModel(text: text, screenshot: screenshot, refusals: refusals, phase: phase, problem: problem) { _ in .queued }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func emptyLight() {
        assertTextFieldSnapshot(of: host(model()), as: .scaledImage)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func emptyDark() {
        assertTextFieldSnapshot(of: host(model(), appearance: .darkAqua), as: .scaledImage)
    }

    /// A typed text: Send is on.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func typedLight() {
        assertTextFieldSnapshot(of: host(model(text: Self.text)), as: .scaledImage)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func typedDark() {
        assertTextFieldSnapshot(of: host(model(text: Self.text), appearance: .darkAqua), as: .scaledImage)
    }

    /// No screenshot could be made: the box is off and disabled.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func noScreenshot() {
        assertTextFieldSnapshot(of: host(model(text: Self.text, screenshot: nil)), as: .scaledImage)
    }

    /// The server refused the report: the text stays, with the reason.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func refused() {
        let problem = FeedbackOutcome.refused(status: 403).message
        assertTextFieldSnapshot(of: host(model(text: Self.text, problem: problem)), as: .scaledImage)
    }

    /// A report that the server refused after its form closed.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func earlierRefusal() {
        let refusal = FeedbackRefusal(id: UUID(), text: "Search does not find the Design Team room.", status: 400)
        assertTextFieldSnapshot(of: host(model(refusals: [refusal])), as: .scaledImage)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func filedLight() {
        assertSnapshot(of: host(model(text: Self.text, phase: .finished(.filed(issue: "MATRIX-412")))), as: .scaledImage)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func filedDark() {
        assertSnapshot(
            of: host(model(text: Self.text, phase: .finished(.filed(issue: "MATRIX-412"))), appearance: .darkAqua),
            as: .scaledImage
        )
    }

    /// The report waits in the outbox: the form says so, and stays.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func willRetry() {
        assertSnapshot(of: host(model(text: Self.text, phase: .finished(.willRetry))), as: .scaledImage)
    }
}

/// MATRIX-331: the form's model: what a send hands over, and what each
/// outcome shows.
@MainActor
struct FeedbackFormModelTests {
    private static let png = FeedbackPayload.pngSignature + Data(repeating: 7, count: 100)

    final class Sent {
        var submissions: [FeedbackSubmission] = []
        var discarded: [UUID] = []
    }

    private func model(_ outcome: FeedbackOutcome, sent: Sent, screenshot: Data? = png) -> FeedbackFormModel {
        FeedbackFormModel(screenshot: screenshot, send: { submission in
            sent.submissions.append(submission)
            return outcome
        }, discard: { sent.discarded.append($0) })
    }

    @Test func aFiledReportFinishesAndCloses() async {
        let sent = Sent()
        let model = model(.filed(issue: "MATRIX-412"), sent: sent)
        #expect(model.includesScreenshot)
        #expect(!model.canSend)
        model.text = "Slow."
        #expect(model.canSend)
        await model.send()
        #expect(model.phase == .finished(.filed(issue: "MATRIX-412")))
        #expect(model.closesBySelf)
        #expect(sent.submissions == [FeedbackSubmission(text: "Slow.", screenshotPNG: Self.png)])
    }

    @Test func theBoxOffSendsNoScreenshot() async {
        let sent = Sent()
        let model = model(.queued, sent: sent)
        model.text = "Slow."
        model.includesScreenshot = false
        await model.send()
        #expect(sent.submissions.first?.screenshotPNG == nil)
    }

    @Test func noScreenshotMeansTheBoxIsOff() {
        #expect(!model(.queued, sent: Sent(), screenshot: nil).includesScreenshot)
    }

    /// A report in the outbox finishes, but the form stays until Done.
    @Test func aWaitingReportStays() async {
        let model = model(.willRetry, sent: Sent())
        model.text = "Slow."
        await model.send()
        #expect(model.phase == .finished(.willRetry))
        #expect(!model.closesBySelf)
    }

    /// A refused report goes back to the text, with the reason.
    @Test func aRefusalKeepsTheText() async {
        let model = model(.refused(status: 400), sent: Sent())
        model.text = "Slow."
        await model.send()
        #expect(model.phase == .editing)
        #expect(model.text == "Slow.")
        #expect(model.problem == FeedbackOutcome.refused(status: 400).message)
    }

    @Test func aTextOverTheLimitDoesNotSend() {
        let model = model(.queued, sent: Sent())
        model.text = String(repeating: "a", count: 10001)
        #expect(model.isTooLong)
        #expect(!model.canSend)
    }

    @Test func useTextTakesTheEarlierText() async {
        let sent = Sent()
        let model = model(.queued, sent: sent)
        let refusal = FeedbackRefusal(id: UUID(), text: "Earlier.", status: 400)
        model.show(refusals: [refusal])
        await model.useText(of: refusal)
        #expect(model.text == "Earlier.")
        #expect(model.refusals.isEmpty)
        #expect(sent.discarded == [refusal.id])
    }
}

/// MATRIX-331: the Mac screenshot of a window's views, made smaller until it
/// fits in the server's 8 MiB.
@MainActor
struct WindowScreenshotTests {
    /// Draws noise, which PNG cannot compress.
    final class NoiseView: NSView {
        private let bitmap: NSBitmapImageRep

        init(width: Int, height: Int) {
            var state: UInt64 = 0x9E37_79B9_7F4A_7C15
            let rep = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: width * 4, bitsPerPixel: 32
            )
            if let rep, let data = rep.bitmapData {
                for index in 0 ..< width * height * 4 {
                    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
                    data[index] = index % 4 == 3 ? 255 : UInt8(truncatingIfNeeded: state >> 56)
                }
            }
            bitmap = rep ?? NSBitmapImageRep()
            super.init(frame: NSRect(x: 0, y: 0, width: width, height: height))
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            nil
        }

        override func draw(_: NSRect) {
            bitmap.draw(in: bounds)
        }
    }

    @Test func aLargeWindowFitsInEightMiB() throws {
        let view = NoiseView(width: 2400, height: 1600)
        let png = try #require(WindowScreenshot.png(of: view))
        #expect(png.count <= FeedbackPayload.maxScreenshotBytes)
        #expect(png.starts(with: FeedbackPayload.pngSignature))
        let full = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        let image = try #require(NSBitmapImageRep(data: png))
        #expect(image.pixelsWide < full.pixelsWide)
        #expect(image.pixelsWide > 0)
    }

    /// The path of the app: a window, through its frame view. The content
    /// area has the content's colour and the title bar is above it, so the
    /// frame view draws both.
    @Test func aWindowShowsItsContent() throws {
        let host = NSHostingController(rootView: Color(red: 1, green: 0, blue: 0).frame(width: 300, height: 200))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 300, height: 200))
        window.contentView?.layoutSubtreeIfNeeded()
        let png = try #require(WindowScreenshot.png(of: window))
        let image = try #require(NSBitmapImageRep(data: png))
        let frame = try #require(window.contentView?.superview)
        // The frame view is larger than the content: the title bar is in it.
        #expect(frame.bounds.height > 200)
        #expect(image.pixelsHigh > image.pixelsWide * 2 / 3)
        // The PNG holds sRGB values: the content's red, not a shifted one.
        let center = try #require(image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh * 2 / 3))
        #expect(center.redComponent > 0.95)
        #expect(center.greenComponent < 0.05)
        #expect(center.blueComponent < 0.05)
        // The title bar is in the picture too, above the content.
        let top = try #require(image.colorAt(x: image.pixelsWide / 2, y: 2))
        #expect(top.greenComponent > 0.5)
    }

    @Test func aSmallWindowKeepsItsPixels() throws {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let png = try #require(WindowScreenshot.png(of: view))
        let full = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        #expect(NSBitmapImageRep(data: png)?.pixelsWide == full.pixelsWide)
    }

    @Test func anEmptyViewHasNoScreenshot() {
        #expect(WindowScreenshot.png(of: NSView(frame: .zero)) == nil)
    }

    @Test func theFitTriesSmallerScales() {
        var scales: [Double] = []
        let png = FeedbackPayload.fittedScreenshot { scale in
            scales.append(scale)
            return scale > 0.4 ? Data(repeating: 0, count: 10) : FeedbackPayload.pngSignature
        }
        #expect(png == FeedbackPayload.pngSignature)
        #expect(scales == [1, 0.75, 0.5, 0.35])
    }
}
