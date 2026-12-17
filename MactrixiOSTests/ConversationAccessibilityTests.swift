@testable import MactrixiOS
import SwiftUI
import UIKit
import XCTest

/// MATRIX-301: what VoiceOver finds in a conversation with the composer over
/// the timeline: the order, the size of the targets, and the scroll-to-bottom
/// chip, which shows only where it has space.
@MainActor
final class ConversationAccessibilityTests: XCTestCase {
    private var window: UIWindow?

    /// SwiftUI makes its accessibility elements only while an assistive
    /// technology or a test asks for them.
    private static func setAutomation(_ isOn: Bool) {
        let library = dlopen("/usr/lib/libAccessibility.dylib", RTLD_NOW)
        for name in ["_AXSSetAutomationEnabled", "_AXSApplicationAccessibilitySetEnabled"] {
            guard let symbol = dlsym(library, name) else { continue }
            unsafeBitCast(symbol, to: (@convention(c) (Int32) -> Void).self)(isOn ? 1 : 0)
        }
    }

    override func setUp() async throws {
        try await super.setUp()
        Self.setAutomation(true)
    }

    override func tearDown() async throws {
        Self.setAutomation(false)
        window?.isHidden = true
        window = nil
        try await super.tearDown()
    }

    func testTheMessagesComeBeforeTheComposer() async throws {
        try await show()

        let labels = try await elements { $0.contains { $0.label == "Attach" } }.map(\.label)
        let message = try XCTUnwrap(labels.firstIndex { $0.contains("This one did not make it.") }, "\(labels)")
        let attach = try XCTUnwrap(labels.firstIndex(of: "Attach"), "\(labels)")
        XCTAssertLessThan(message, attach, "\(labels)")
    }

    func testTheCancelButtonHasAFullTarget() async throws {
        let feed = try await show()
        feed.openReply()

        let cancel = try await elements { $0.contains { $0.label == "Cancel reply" } }.first { $0.label == "Cancel reply" }
        let frame = try XCTUnwrap(cancel).frame
        XCTAssertGreaterThanOrEqual(frame.width, 44)
        XCTAssertGreaterThanOrEqual(frame.height, 44)
    }

    /// A phone in landscape with the keyboard and a reply has almost no space
    /// over the composer.
    func testTheChipShowsOnlyWhereItHasSpace() async throws {
        for (height, isShown) in [(CGFloat(700), true), (150, false)] {
            let feed = try await show(height: height)
            feed.openReply()
            let timeline = try XCTUnwrap(window?.firstSubview(of: TimelineCollectionView.self))
            timeline.contentOffset.y += 600
            try await Task.sleep(for: .milliseconds(600))

            XCTAssertFalse(feed.isAtBottom)
            let labels = try await elements { $0.contains { $0.label == "Cancel reply" } }.map(\.label)
            XCTAssertEqual(labels.contains { $0.hasPrefix("Scroll to bottom") }, isShown, "height \(height): \(labels)")
        }
    }

    // MARK: - Helpers

    private struct Element {
        let label: String
        let frame: CGRect
    }

    @discardableResult
    private func show(height: CGFloat = 800) async throws -> TimelineFixtureFeed {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let feed = TimelineFixtureFeed()
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 390, height: height)
        window.rootViewController = UIHostingController(rootView: TimelineFixtureConversation(feed: feed))
        window.makeKeyAndVisible()
        self.window?.isHidden = true
        self.window = window
        try await Task.sleep(for: .milliseconds(600))
        return feed
    }

    /// The elements in the order of VoiceOver, when they are `ready`.
    private func elements(_ ready: ([Element]) -> Bool) async throws -> [Element] {
        let window = try XCTUnwrap(window)
        var found: [Element] = []
        for _ in 0 ..< 250 {
            found = Self.elements(in: window)
            if ready(found) { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        return found
    }

    private static func elements(in root: NSObject, depth: Int = 0) -> [Element] {
        guard depth < 80 else { return [] }
        if root.isAccessibilityElement {
            return [Element(label: root.accessibilityLabel ?? "", frame: root.accessibilityFrame)]
        }
        if let view = root as? UIView, view.isHidden || view.accessibilityElementsHidden { return [] }
        if let children = root.accessibilityElements, !children.isEmpty {
            return children.compactMap { $0 as? NSObject }.flatMap { elements(in: $0, depth: depth + 1) }
        }
        let count = root.accessibilityElementCount()
        if count > 0, count != NSNotFound {
            return (0 ..< count).compactMap { root.accessibilityElement(at: $0) as? NSObject }
                .flatMap { elements(in: $0, depth: depth + 1) }
        }
        return (root as? UIView)?.subviews.flatMap { elements(in: $0, depth: depth + 1) } ?? []
    }
}
