@testable import MactrixiOS
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-301: the whole conversation screen in a window, with the system
/// keyboard: the timeline's inset follows the composer, the rows move with
/// it, and no change of the composer loses the typed text.
@MainActor
final class ConversationLayoutTests: XCTestCase {
    private struct Screen {
        let window: UIWindow
        let host: UIHostingController<AnyView>
        let feed: TimelineFixtureFeed
        let composer: ComposerModel
        let timeline: TimelineCollectionView
        let field: ComposerFocusableTextView

        /// The top edge of the text field, as the screen shows it now.
        @MainActor var fieldTopAboveScreenBottom: CGFloat {
            let layer = field.layer.presentation() ?? field.layer
            let top = layer.convert(layer.bounds, to: nil).minY
            return window.bounds.height - top
        }

        /// The bottom edge of the newest row, as the screen shows it now.
        @MainActor var rowsAboveScreenBottom: CGFloat {
            -(timeline.layer.presentation() ?? timeline.layer).bounds.minY
        }

        /// The distance of the viewport from the newest end.
        @MainActor var distance: CGFloat {
            timeline.contentOffset.y + timeline.contentInset.top
        }
    }

    private var window: UIWindow?

    override func tearDown() async throws {
        window?.endEditing(true)
        window?.isHidden = true
        window = nil
        try await super.tearDown()
    }

    /// What the conversation is in: a plain stack, or the app's own shell with
    /// its list, as the stack of the iPhone or the split view of the iPad.
    private enum Container {
        case navigationStack
        case roomShell(usesStack: Bool)
    }

    private func makeScreen(in container: Container = .navigationStack) async throws -> Screen {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let feed = TimelineFixtureFeed()
        let composer = ComposerModel()
        let conversation = TimelineFixtureConversation(feed: feed, composer: composer)
            .navigationBarTitleDisplayMode(.inline)
        let root = switch container {
        case .navigationStack:
            AnyView(NavigationStack { conversation })
        case let .roomShell(usesStack):
            AnyView(
                RoomNavigationShell(
                    rooms: SampleRoomListItem.all,
                    isLoading: false,
                    imageLoader: nil,
                    usesStack: usesStack,
                    openedRoomID: "!dm1"
                ) { _ in conversation }
            )
        }
        let host = UIHostingController(rootView: root)
        let window = UIWindow(windowScene: scene)
        if case .roomShell(usesStack: false) = container {
            host.traitOverrides.horizontalSizeClass = .regular
            window.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        }
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        try await wait(until: { host.view.firstSubview(of: ComposerFocusableTextView.self)?.window != nil })
        let timeline = try XCTUnwrap(host.view.firstSubview(of: TimelineCollectionView.self))
        let field = try XCTUnwrap(host.view.firstSubview(of: ComposerFocusableTextView.self))
        try await wait(until: { timeline.contentInset.top > ComposerGlassMetrics.controlSize && timeline.bounds.height > 0 })
        try await settle()
        return Screen(window: window, host: host, feed: feed, composer: composer, timeline: timeline, field: field)
    }

    private func settle(_ seconds: Double = 0.4) async throws {
        try await Task.sleep(for: .seconds(seconds))
    }

    /// Waits for a state that a slow CI machine can take longer to reach.
    private func wait(until condition: () -> Bool) async throws {
        for _ in 0 ..< 250 where !condition() {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Every change of the composer's height, in the order of a long reply.
    private func steps(on screen: Screen) async -> [(name: String, change: () -> Void)] {
        let files = await TimelineFixtureComposerSteps.files()
        let composer = screen.composer
        return [
            ("keyboard up", { screen.field.becomeFirstResponder() }),
            ("text", { screen.field.insertText(TimelineFixtureComposerSteps.longText) }),
            ("reply", { screen.feed.openReply() }),
            ("attachments", { composer.attachments.add(fileURLs: files) }),
            ("keyboard down", { screen.field.resignFirstResponder() }),
            ("no attachments", { composer.attachments.attachments.forEach { composer.attachments.remove($0.id) } }),
            ("no reply", { screen.feed.cancelReply() }),
        ]
    }

    // MARK: - The inset follows the composer

    /// The inset is the height of the composer and what is under it. The
    /// field is at the bottom of the composer, so with one line of text its
    /// top is the composer's margin below the composer's top.
    func testTheInsetIsTheHeightOfTheComposer() async throws {
        try await checkTheInset(on: makeScreen())
    }

    /// The bars of the chat list, such as the sync line, add nothing to the
    /// inset of the conversation beside it or over it.
    func testTheInsetIsTheHeightOfTheComposerInTheRoomShell() async throws {
        for usesStack in [true, false] {
            let screen = try await makeScreen(in: .roomShell(usesStack: usesStack))
            checkTheInset(on: screen)
            screen.window.isHidden = true
        }
    }

    private func checkTheInset(on screen: Screen) {
        let composerTop = screen.fieldTopAboveScreenBottom + ComposerGlassMetrics.verticalMargin
        XCTAssertEqual(screen.timeline.contentInset.top, composerTop + TimelineComposerInset.gap, accuracy: 0.5)
        XCTAssertEqual(screen.timeline.frame.maxY, screen.timeline.superview?.bounds.maxY)
        let bottom = screen.timeline.convert(screen.timeline.bounds, to: nil).maxY
        XCTAssertEqual(bottom, screen.window.bounds.height, accuracy: 0.5, "the timeline goes to the bottom edge")
    }

    func testTheNewestRowStaysAboveTheComposer() async throws {
        let screen = try await makeScreen()
        XCTAssertEqual(screen.distance, 0, accuracy: 0.01)

        for step in await steps(on: screen) {
            step.change()
            try await settle(0.6)
            XCTAssertEqual(screen.distance, 0, accuracy: 0.01, step.name)
        }
        XCTAssertTrue(screen.feed.isAtBottom)
    }

    func testTheReadingPositionHoldsWhileTheComposerChanges() async throws {
        let screen = try await makeScreen()
        screen.timeline.contentOffset.y += 600
        try await settle()
        let before = screen.distance

        for step in await steps(on: screen) {
            let inset = screen.timeline.contentInset.top
            step.change()
            if !step.name.hasPrefix("keyboard") {
                try await wait(until: { screen.timeline.contentInset.top != inset })
                XCTAssertNotEqual(screen.timeline.contentInset.top, inset, "\(step.name) changes the height")
            }
            try await settle(0.6)
            XCTAssertEqual(screen.distance, before, accuracy: 0.01, step.name)
        }
        XCTAssertFalse(screen.feed.isAtBottom)
    }

    /// The rows and the composer are in one animation: on each frame the
    /// space between them is the same.
    func testTheRowsMoveWithTheKeyboard() async throws {
        let screen = try await makeScreen()
        let inset = screen.timeline.contentInset.top
        let space = screen.rowsAboveScreenBottom - screen.fieldTopAboveScreenBottom

        for opens in [true, false] {
            if opens { screen.field.becomeFirstResponder() } else { screen.field.resignFirstResponder() }
            var worst: CGFloat = 0
            for _ in 0 ..< 40 {
                worst = max(worst, abs(screen.rowsAboveScreenBottom - screen.fieldTopAboveScreenBottom - space))
                try await Task.sleep(for: .milliseconds(16))
            }
            if opens {
                try XCTSkipUnless(screen.timeline.contentInset.top > inset + 100, "the simulator shows no software keyboard")
            }
            XCTAssertLessThan(worst, 1, "keyboard \(opens ? "up" : "down")")
        }
    }

    // MARK: - The typed text

    /// A text view that is made again loses the text typed since the last
    /// draft save (MATRIX-253 saves after a pause in typing).
    func testNoChangeOfTheComposerLosesTheTypedText() async throws {
        let screen = try await makeScreen()
        let typed = TimelineFixtureComposerSteps.longText

        for step in await steps(on: screen) {
            step.change()
            try await settle()
            if step.name != "keyboard up" {
                XCTAssertEqual(screen.composer.text, typed, step.name)
            }
            XCTAssertIdentical(screen.host.view.firstSubview(of: ComposerFocusableTextView.self), screen.field, step.name)
        }
        // A rotation, the other size class, and back.
        let size = screen.window.bounds.size
        for turned in [CGSize(width: size.height, height: size.width), size] {
            screen.window.frame.size = turned
            try await settle()
            XCTAssertEqual(screen.field.text, typed)
            XCTAssertEqual(screen.composer.text, typed)
            XCTAssertIdentical(screen.host.view.firstSubview(of: ComposerFocusableTextView.self), screen.field)
            XCTAssertEqual(screen.distance, 0, accuracy: 0.01)
        }
    }

    /// Reduce Transparency can change while the user types.
    func testReduceTransparencyKeepsTheFieldAndTheKeyboard() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func chrome(usesGlass: Bool, showsAttach: Bool = true) -> some View {
            ComposerGlassChrome(usesGlass: usesGlass) {
                if showsAttach { Image(systemName: "plus").frame(width: 44, height: 44) }
            } field: {
                ComposerTextView(text: .constant("Typed"), placeholder: "")
            }
        }
        let host = UIHostingController(rootView: chrome(usesGlass: true))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.makeKeyAndVisible()
        self.window = window
        try await settle()
        let field = try XCTUnwrap(host.view.firstSubview(of: ComposerFocusableTextView.self))
        field.becomeFirstResponder()

        // The last one is edit mode, which has no attach button.
        for root in [chrome(usesGlass: false), chrome(usesGlass: true), chrome(usesGlass: true, showsAttach: false)] {
            host.rootView = root
            try await settle(0.1)
            XCTAssertIdentical(host.view.firstSubview(of: ComposerFocusableTextView.self), field)
            XCTAssertTrue(field.isFirstResponder)
        }
    }

    // MARK: - Little space

    /// The largest text on a phone in landscape: the field gets smaller and
    /// scrolls, and the composer stays under the navigation bar.
    func testTheFieldFitsTheSpaceThatIsLeft() async throws {
        let screen = try await makeScreen()
        screen.window.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        screen.window.frame.size = CGSize(width: 874, height: 402)
        screen.composer.text = String(repeating: TimelineFixtureComposerSteps.longText, count: 4)
        screen.feed.openReply()
        try await wait(until: { screen.field.isScrollEnabled })
        try await settle()

        let top = screen.window.bounds.height - screen.fieldTopAboveScreenBottom
        XCTAssertGreaterThan(top, screen.host.view.safeAreaInsets.top)
        XCTAssertTrue(screen.field.isScrollEnabled)
    }
}

// MARK: - Touches

extension ConversationLayoutTests {
    /// The fade hides the messages beside and under the field, so a touch
    /// there reaches no row, but it can still scroll the timeline.
    func testAHiddenRowGetsNoTouch() async throws {
        let screen = try await makeScreen()
        screen.timeline.contentOffset.y += 300
        try await settle()

        try checkTouches(on: screen, "one line")
        screen.field.insertText(TimelineFixtureComposerSteps.longText)
        screen.feed.openReply()
        try await settle()
        try checkTouches(on: screen, "reply")
        screen.field.becomeFirstResponder()
        try await settle(1)
        try checkTouches(on: screen, "keyboard")
    }

    /// The last row is a failed message with Retry and Discard. Discard asks
    /// nothing, so a tap on it must be a tap that the user means.
    func testDiscardBehindTheComposerGetsNoTouch() async throws {
        let screen = try await makeScreen()
        // The buttons are in the last line of the newest row.
        func hit(_ heightInRow: CGFloat) -> UIView? {
            let point = CGPoint(x: 310, y: heightInRow)
            return screen.window.hitTest(screen.timeline.convert(point, to: nil), with: nil)
        }
        XCTAssertTrue(try XCTUnwrap(hit(15)).isInACell)

        // Up until the row is in the empty area under the field.
        screen.timeline.contentOffset.y += screen.timeline.contentInset.top - 12
        try await settle()
        XCTAssertTrue(hit(15) === screen.timeline, "\(String(describing: hit(15)))")
    }

    private func checkTouches(on screen: Screen, _ message: String) throws {
        let timeline = screen.timeline
        let composerTop = screen.window.bounds.height - (timeline.contentInset.top - TimelineComposerInset.gap)
        func hit(_ x: CGFloat, _ y: CGFloat) -> UIView? {
            screen.window.hitTest(CGPoint(x: x, y: y), with: nil)
        }

        // The margin beside the field, from the half of the fade to its end.
        let fieldBottom = screen.field.convert(screen.field.bounds, to: nil).maxY
        for y in stride(from: composerTop + ComposerGlassMetrics.fadeVisibleLength + 1, to: fieldBottom, by: 4) {
            XCTAssertFalse(hit(4, y)?.isInACell ?? false, "\(message): y \(y)")
        }
        XCTAssertTrue(hit(4, fieldBottom) === timeline, "\(message): a drag there scrolls")
        if !screen.field.isFirstResponder {
            // The empty area under the field.
            for x in stride(from: CGFloat(10), to: screen.window.bounds.width, by: 20) {
                XCTAssertTrue(hit(x, screen.window.bounds.height - 12) === timeline, "\(message): x \(x)")
            }
        }
        for y in [composerTop - 60, composerTop - 20, composerTop + 4] {
            XCTAssertTrue(try XCTUnwrap(hit(4, y)).isInACell, "\(message): y \(y) is visible")
        }
    }
}

private extension UIView {
    var isInACell: Bool {
        sequence(first: self, next: \.superview).contains { $0 is TimelineCell }
    }
}

extension UIView {
    /// The first view of `type` in this view's tree.
    func firstSubview<Found: UIView>(of type: Found.Type) -> Found? {
        if let found = self as? Found { return found }
        for subview in subviews {
            if let found = subview.firstSubview(of: type) { return found }
        }
        return nil
    }
}
