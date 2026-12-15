@testable import MactrixiOS
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-290: the chat list's filter button. A tap shows the choices; a
/// long-press shows Unread at once, or returns to the Inbox from Unread,
/// and does not show the choices. On iPhone (stack) and in the iPad layout
/// (split view).
///
/// A unit test cannot make touches. The tap test sends the button's
/// primary action, as a tap does. The long-press tests run the action that
/// the button's long-press recognizer runs, and check that the recognizer
/// is on the button and cancels the button's touches when it recognizes,
/// the UIKit rule that keeps a long-press from also counting as a tap.
@MainActor
final class RoomListFilterMenuTests: XCTestCase {
    private typealias Item = SampleRoomListItem

    /// The filter the shell's binding holds.
    private final class FilterBox {
        var filter: ChatListFilter

        init(_ filter: ChatListFilter) {
            self.filter = filter
        }
    }

    private var window: UIWindow?

    /// Each test ends in seconds. With test timeouts on, a test that
    /// hangs fails after one minute, not when the CI job is cancelled.
    override func setUp() {
        super.setUp()
        executionTimeAllowance = 60
    }

    // MARK: Tap

    func testATapShowsTheChoicesOnIPhone() throws {
        try checkATapShowsTheChoices(usesStack: true)
    }

    func testATapShowsTheChoicesOnIPad() throws {
        try checkATapShowsTheChoices(usesStack: false)
    }

    // MARK: Long-press

    func testALongPressFromTheInboxShowsUnreadOnIPhone() throws {
        try checkALongPress(usesStack: true, from: .inbox, shows: .unread)
    }

    func testALongPressFromTheInboxShowsUnreadOnIPad() throws {
        try checkALongPress(usesStack: false, from: .inbox, shows: .unread)
    }

    func testALongPressFromLowPriorityShowsUnread() throws {
        try checkALongPress(usesStack: true, from: .lowPriority, shows: .unread)
    }

    func testALongPressFromUnreadReturnsToTheInboxOnIPhone() throws {
        try checkALongPress(usesStack: true, from: .unread, shows: .inbox)
    }

    func testALongPressFromUnreadReturnsToTheInboxOnIPad() throws {
        try checkALongPress(usesStack: false, from: .unread, shows: .inbox)
    }

    func testTheLongPressRecognizerCancelsTheTapOnIPhone() throws {
        try checkTheLongPressRecognizer(usesStack: true)
    }

    func testTheLongPressRecognizerCancelsTheTapOnIPad() throws {
        try checkTheLongPressRecognizer(usesStack: false)
    }

    /// VoiceOver has no long-press: a custom action does the same.
    func testVoiceOverHasTheLongPressAction() throws {
        let box = FilterBox(.inbox)
        let button = try host(usesStack: true, box: box)

        let action = try XCTUnwrap(button.accessibilityCustomActions?.first)
        XCTAssertEqual(action.name, "Show Unread")
        XCTAssertEqual(button.accessibilityValue, "Inbox")
        XCTAssertTrue(action.actionHandler?(action) ?? false)
        XCTAssertEqual(box.filter, .unread)
    }

    // MARK: Choices width

    func testTheChoicesWidthFollowsTheRows() {
        XCTAssertEqual(RoomListFilterChoicesWidth.width(ideal: 320, available: 370), 320)
    }

    func testTheChoicesKeepAMenusWidth() {
        XCTAssertEqual(RoomListFilterChoicesWidth.width(ideal: 180, available: 370), RoomListFilterChoicesWidth.minimumWidth)
    }

    func testTheChoicesStayInTheOfferedWidth() {
        XCTAssertEqual(RoomListFilterChoicesWidth.width(ideal: 480, available: 360), 360)
        XCTAssertEqual(RoomListFilterChoicesWidth.width(ideal: 180, available: 200), 200)
    }

    func testTheChoicesWithNoLimitGetTheirWidth() {
        XCTAssertEqual(RoomListFilterChoicesWidth.width(ideal: 480, available: nil), 480)
    }

    /// The default text size keeps the MATRIX-290 width; the largest text
    /// size makes the choices wider, but not wider than the offered width.
    func testTheChoicesWidthAtTheTextSizes() {
        let offered = CGSize(width: 360, height: 2000)
        let large = choicesController(.large).sizeThatFits(in: offered)
        let largest = choicesController(.accessibility5).sizeThatFits(in: offered)

        XCTAssertEqual(large.width, RoomListFilterChoicesWidth.minimumWidth, accuracy: 0.5)
        XCTAssertGreaterThan(largest.width, RoomListFilterChoicesWidth.minimumWidth)
        XCTAssertLessThanOrEqual(largest.width, offered.width)
    }

    /// At the iPhone 17e's offer every title is on one line, at every text
    /// size, with and without Bold Text: the choices are as high as with no
    /// width limit. A title that wraps or breaks adds at least one line, so
    /// half a line is the tolerance.
    func testEachTitleIsOnOneLineAtTheIPhone17eWidth() {
        for size in DynamicTypeSize.allCases {
            for weight in [LegibilityWeight.regular, .bold] {
                let offered = choicesSize(size, weight, width: 370)
                let unlimited = choicesSize(size, weight, width: 2000)
                let tolerance = bodyLineHeight(size) / 2
                XCTAssertEqual(offered.height, unlimited.height, accuracy: tolerance, "a title wraps at \(size), \(weight)")
            }
        }
    }

    /// On a 320-point screen (Display Zoom) with the largest text and Bold
    /// Text, only "Low Priority" wraps, between its two words: one line
    /// more. A break inside a word adds another line, so half a line is the
    /// tolerance: `UIFont` and SwiftUI line heights differ a little.
    func testNoTitleBreaksInsideAWordOnANarrowScreen() {
        let regular = choicesSize(.accessibility5, .regular, width: 2000)
        let unlimited = choicesSize(.accessibility5, .bold, width: 2000)
        XCTAssertGreaterThan(unlimited.width, regular.width, "Bold Text has no effect, so the test checks nothing")

        let line = bodyLineHeight(.accessibility5)
        let narrow = choicesSize(.accessibility5, .bold, width: 300)
        XCTAssertEqual(narrow.height, unlimited.height + line, accuracy: line / 2)
    }

    /// The rows scroll when they do not fit the popover's height.
    func testTheChoicesScrollWhenTheyDoNotFit() throws {
        let controller = try hostChoices(.accessibility5, height: 200)

        XCTAssertTrue(waitUntil { Self.hasScrollView(in: controller.view) }, "the choices do not scroll")
    }

    func testTheChoicesDoNotScrollWhenTheyFit() throws {
        let controller = try hostChoices(.large, height: 800)

        RunLoop.main.run(until: Date.now.addingTimeInterval(0.5))
        XCTAssertFalse(Self.hasScrollView(in: controller.view), "the choices scroll with room to spare")
    }

    // MARK: - Checks

    private func checkATapShowsTheChoices(usesStack: Bool) throws {
        let box = FilterBox(.inbox)
        let button = try host(usesStack: usesStack, box: box)

        button.sendActions(for: .primaryActionTriggered)

        XCTAssertTrue(waitUntil { self.presented != nil }, "a tap did not show the choices")
        XCTAssertEqual(box.filter, .inbox, "a tap changed the filter")
    }

    private func checkALongPress(usesStack: Bool, from start: ChatListFilter, shows expected: ChatListFilter) throws {
        let box = FilterBox(start)
        let button = try host(usesStack: usesStack, box: box)

        button.performLongPress()

        XCTAssertEqual(box.filter, expected)
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.5))
        XCTAssertNil(presented, "a long-press showed the choices")
    }

    private func checkTheLongPressRecognizer(usesStack: Bool) throws {
        let button = try host(usesStack: usesStack, box: FilterBox(.inbox))

        let recognizer = button.longPressRecognizer
        XCTAssertTrue(button.gestureRecognizers?.contains(recognizer) ?? false)
        XCTAssertTrue(recognizer.isEnabled)
        XCTAssertTrue(recognizer.cancelsTouchesInView)
        XCTAssertNil(button.menu, "a menu on the button opens when the touch starts")
        XCTAssertFalse(button.showsMenuAsPrimaryAction)
    }

    // MARK: - Hosting

    /// Hosts the shell with the filter in `box` and returns the filter
    /// button from its toolbar.
    private func host(usesStack: Bool, box: FilterBox) throws -> RoomListFilterUIButton {
        let shell = RoomNavigationShell(
            rooms: Item.all,
            isLoading: false,
            imageLoader: nil,
            usesStack: usesStack,
            filter: Binding(get: { box.filter }, set: { box.filter = $0 })
        ) { _ in
            Text("Room")
        }
        let controller = UIHostingController(rootView: shell)
        if !usesStack {
            controller.traitOverrides.horizontalSizeClass = .regular
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = usesStack ? CGRect(x: 0, y: 0, width: 390, height: 844) : CGRect(x: 0, y: 0, width: 1024, height: 768)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        self.window = window
        addTeardownBlock { @MainActor in
            controller.dismiss(animated: false)
            window.isHidden = true
            self.window = nil
        }
        XCTAssertTrue(waitUntil { self.filterButton != nil }, "the filter button is not in the toolbar")
        return try XCTUnwrap(filterButton)
    }

    private var filterButton: RoomListFilterUIButton? {
        window.flatMap { Self.filterButton(in: $0) }
    }

    /// The controller that the shell presents, the choices popover.
    private var presented: UIViewController? {
        var controller = window?.rootViewController?.presentedViewController
        while let next = controller?.presentedViewController {
            controller = next
        }
        return controller
    }

    /// A plain loop, not `subviews.lazy.compactMap { … }.first`: the lazy
    /// `first` runs the closure more than once for the subview that has the
    /// button, so each level of depth multiplied the search, and the deep
    /// iPad layout kept the main thread busy for minutes (CI hung on it).
    private static func filterButton(in view: UIView) -> RoomListFilterUIButton? {
        if let button = view as? RoomListFilterUIButton {
            return button
        }
        for subview in view.subviews {
            if let button = filterButton(in: subview) {
                return button
            }
        }
        return nil
    }

    private func choicesController(_ size: DynamicTypeSize) -> UIHostingController<some View> {
        UIHostingController(rootView: RoomListFilterChoices(selection: .inbox) { _ in }.environment(\.dynamicTypeSize, size))
    }

    private func bodyLineHeight(_ size: DynamicTypeSize) -> CGFloat {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(size))
        return UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).lineHeight
    }

    /// The size of the choices when the popover offers `width` points and
    /// more height than they need.
    private func choicesSize(_ size: DynamicTypeSize, _ weight: LegibilityWeight, width: CGFloat) -> CGSize {
        let choices = RoomListFilterChoices(selection: .inbox) { _ in }
            .environment(\.dynamicTypeSize, size)
            .environment(\.legibilityWeight, weight)
        return UIHostingController(rootView: choices).sizeThatFits(in: CGSize(width: width, height: 3000))
    }

    /// Hosts the choices in a window of `height` points and 360 points
    /// wide.
    private func hostChoices(_ size: DynamicTypeSize, height: CGFloat) throws -> UIViewController {
        let controller = choicesController(size)
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 360, height: height)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        self.window = window
        addTeardownBlock { @MainActor in
            window.isHidden = true
            self.window = nil
        }
        return controller
    }

    private static func hasScrollView(in view: UIView) -> Bool {
        if view is UIScrollView {
            return true
        }
        for subview in view.subviews where hasScrollView(in: subview) {
            return true
        }
        return false
    }

    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.05))
        }
        return condition()
    }
}
