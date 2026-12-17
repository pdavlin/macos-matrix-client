import Core
@testable import MactrixiOS
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-320: the pill takes its space from the chat list, and its tap opens
/// Round's page in TestFlight.
@MainActor
final class UpdatePillTests: XCTestCase {
    // MARK: - The link

    private func openedPages(_ canOpen: @escaping (URL) -> Bool) async -> [String] {
        var asked: [String] = []
        await TestFlightPage.show { url in
            asked.append(url.absoluteString)
            return canOpen(url)
        }
        return asked
    }

    func testTheLinkOpensThePageOfTheAppInTestFlight() async {
        let pages = await openedPages { _ in true }
        XCTAssertEqual(pages, ["itms-beta://testflight.apple.com/v1/app/6845120900"])
    }

    /// iOS knows no app for the scheme: the web page has the link to
    /// TestFlight in the App Store.
    func testWithoutTestFlightTheWebPageOpens() async {
        let pages = await openedPages { $0.scheme == "https" }
        XCTAssertEqual(pages, [
            "itms-beta://testflight.apple.com/v1/app/6845120900",
            "https://testflight.apple.com/v1/app/6845120900",
        ])
    }

    // MARK: - No check

    /// The tests are a Debug build.
    func testADebugBuildNeverChecks() {
        XCTAssertNil(TestFlightUpdates.live)
    }

    // MARK: - The place

    /// Whether the search field of the last shell is open.
    private var isSearchOpen = false

    private static let rooms = (0 ..< 30).map { SampleRoomListItem(id: "!\($0)", title: "Sam \($0)") }

    private func shell(_ updates: TestFlightUpdates?) -> some View {
        RoomNavigationShell(
            rooms: Self.rooms,
            isLoading: false,
            imageLoader: nil,
            usesStack: true,
            filter: .constant(.inbox),
            search: RoomListSearch(results: { _ in nil }, setActive: { self.isSearchOpen = $0 }),
            sync: RoomListSync(line: .hidden) {}
        ) { _ in
            EmptyView()
        }
        .environment(\.testFlightUpdates, updates)
    }

    /// The inset of the list with no pill, for a build that is the newest and
    /// for a build with no updates.
    private func insetWithoutPill() throws -> CGFloat {
        let inset = try host(shell(nil)).adjustedContentInset.bottom
        let same = TestFlightUpdates.fixture(available: TestFlightBuild(run: 147, attempt: 1))
        XCTAssertEqual(try host(shell(same)).adjustedContentInset.bottom, inset, accuracy: 0.5)
        return inset
    }

    func testTheListKeepsSpaceForThePillUntilItCloses() throws {
        let empty = try insetWithoutPill()
        let updates = try XCTUnwrap(TestFlightUpdates.fixture())
        let list = try host(shell(updates))
        XCTAssertGreaterThanOrEqual(list.adjustedContentInset.bottom - empty, 44 + 16)

        updates.closePill()
        XCTAssertTrue(wait { abs(list.adjustedContentInset.bottom - empty) < 0.5 }, "The space goes with the pill")
    }

    /// The pill is for the chat list, and not for the search.
    func testTheSearchFieldHidesThePill() throws {
        AccessibilityElements.setAutomation(true)
        defer { AccessibilityElements.setAutomation(false) }
        let window = try XCTUnwrap(host(shell(.fixture())).window)
        let showsPill = { AccessibilityElements.all(in: window).contains { $0.label == "Update available, build 148.1" } }
        XCTAssertTrue(wait(until: showsPill))

        let search = try XCTUnwrap(Self.searchController(of: window.rootViewController))
        search.searchBar.searchTextField.becomeFirstResponder()
        XCTAssertTrue(wait { isSearchOpen }, "the search did not open")
        XCTAssertTrue(wait { !showsPill() }, "the search is open")
        window.endEditing(true)
    }

    /// An iPhone in landscape has no height for the pill.
    func testACompactHeightHasNoPill() throws {
        let empty = try insetWithoutPill()
        let list = try host(shell(.fixture()), heightClass: .compact)
        XCTAssertEqual(list.traitCollection.verticalSizeClass, .compact)
        XCTAssertEqual(list.adjustedContentInset.bottom, empty, accuracy: 0.5)
    }

    // MARK: - VoiceOver and the largest text

    /// Two buttons, and each one is large enough for a finger. The close
    /// button closes only.
    func testThePillHasTwoButtons() throws {
        AccessibilityElements.setAutomation(true)
        defer { AccessibilityElements.setAutomation(false) }
        for size in [UIContentSizeCategory.large, .accessibilityExtraExtraExtraLarge] {
            let list = try host(shell(TestFlightUpdates.fixture()), textSize: size)
            let window = try XCTUnwrap(list.window)
            var elements: [AccessibilityElements.Element] = []
            XCTAssertTrue(wait {
                elements = AccessibilityElements.all(in: window)
                return elements.contains { $0.label == "Update available, build 148.1" }
            })
            let update = try XCTUnwrap(elements.first { $0.label == "Update available, build 148.1" }).frame
            let closes = elements.filter { $0.label == "Close" }.map(\.frame)
            XCTAssertEqual(closes.count, 1)
            let close = try XCTUnwrap(closes.first)
            for frame in [update, close] {
                XCTAssertGreaterThanOrEqual(frame.height, 44)
                XCTAssertGreaterThanOrEqual(frame.width, 44)
                XCTAssertTrue(window.bounds.contains(frame))
            }
            XCTAssertFalse(update.intersects(close))
            // The bar of the list starts over the pill.
            XCTAssertLessThanOrEqual(window.bounds.maxY - list.adjustedContentInset.bottom, min(update.minY, close.minY))
        }
    }

    /// With the largest text, the pill takes at most a fifth of a small iPhone.
    func testThePillIsSmallAtTheLargestText() throws {
        let screen = CGSize(width: 375, height: 667)
        func inset(_ updates: TestFlightUpdates?) throws -> CGFloat {
            try host(shell(updates), textSize: .accessibilityExtraExtraExtraLarge, screen: screen).adjustedContentInset.bottom
        }
        let pill = try inset(.fixture()) - inset(nil)
        XCTAssertGreaterThan(pill, 60)
        XCTAssertLessThan(pill, screen.height / 5)
    }

    // MARK: - Hosting

    private func host(
        _ view: some View,
        textSize: UIContentSizeCategory = .large,
        heightClass: UIUserInterfaceSizeClass = .unspecified,
        screen: CGSize = CGSize(width: 402, height: 874)
    ) throws -> UICollectionView {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(origin: .zero, size: screen)
        window.traitOverrides.preferredContentSizeCategory = textSize
        if heightClass != .unspecified { window.traitOverrides.verticalSizeClass = heightClass }
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            window.isHidden = true
        }
        XCTAssertTrue(wait { Self.list(in: window)?.visibleCells.isEmpty == false })
        let list = try XCTUnwrap(Self.list(in: window))
        settle(list)
        return list
    }

    /// Waits until the inset is the same for half a second.
    private func settle(_ list: UICollectionView) {
        var insets: [CGFloat] = []
        _ = wait {
            insets.append(list.adjustedContentInset.bottom)
            return insets.count > 5 && Set(insets.suffix(5)).count == 1
        }
    }

    /// Runs the main loop until `condition`, 10 seconds at most.
    private func wait(until condition: () -> Bool) -> Bool {
        let end = Date.now.addingTimeInterval(10)
        repeat {
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.1))
            if condition() { return true }
        } while Date.now < end
        return false
    }

    private static func list(in view: UIView) -> UICollectionView? {
        (view as? UICollectionView) ?? view.subviews.lazy.compactMap { list(in: $0) }.first
    }

    private static func searchController(of controller: UIViewController?) -> UISearchController? {
        guard let controller else { return nil }
        return controller.navigationItem.searchController
            ?? controller.children.lazy.compactMap { searchController(of: $0) }.first
    }
}
