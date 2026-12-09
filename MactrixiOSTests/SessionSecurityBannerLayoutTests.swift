import Core
@testable import MactrixiOS
import SwiftUI
import UIKit
import XCTest

/// MATRIX-274: the security banner on the signed-in room list. The banner
/// must push the list down: it must not cover the navigation bar, and the
/// first row must start below it.
///
/// The shell is hosted in a window, as `RoomNavigationTests` does. The test
/// reads the navigation bar and the first row from UIKit, and the banner's
/// frame from the banner itself. These frame checks are the agent's eyes
/// here: they run on every simulator, where the image snapshots
/// (`SessionSecurityBannerSnapshotTests`) run on one runtime only.
@MainActor
final class SessionSecurityBannerLayoutTests: XCTestCase {
    private typealias Item = SampleRoomListItem

    /// Where the banner goes.
    private enum Placement {
        /// Inside the navigation container, on the room list (the fix).
        case shell
        /// Around the navigation container, as `SessionGate` placed it
        /// before MATRIX-274.
        case outerInset
    }

    private final class FrameBox {
        var frame: CGRect?
    }

    private struct Layout {
        let safeTop: CGFloat
        let banner: CGRect
        let bar: CGRect
        let firstRow: CGRect

        var bannerCoversBar: Bool {
            banner.maxY > bar.minY + 0.5 && banner.minY < bar.maxY - 0.5
        }

        var bannerCoversRows: Bool {
            firstRow.minY < banner.maxY - 0.5
        }

        var description: String {
            """
            safe top \(safeTop), banner \(banner.minY)...\(banner.maxY), \
            bar \(bar.minY)...\(bar.maxY), first row at \(firstRow.minY)
            """
        }
    }

    // MARK: - The fix

    /// The first-sign-in case: the unverified prompt and the recovery key
    /// prompt together.
    func testUnverifiedAndRecoveryPushTheListDownOnIPhone() throws {
        try assertNoOverlap(items: [.unverified(requested: false), .recoveryKeyNeeded], usesStack: true)
    }

    func testOneItemPushesTheListDownOnIPhone() throws {
        try assertNoOverlap(items: [.unverified(requested: false)], usesStack: true)
    }

    func testIdentityResetPushesTheListDownOnIPhone() throws {
        try assertNoOverlap(items: [.identityReset], usesStack: true)
    }

    /// iPad: the banner sits on the sidebar's room list.
    func testUnverifiedAndRecoveryPushTheListDownOnIPad() throws {
        try assertNoOverlap(items: [.unverified(requested: false), .recoveryKeyNeeded], usesStack: false)
    }

    // MARK: - The cause

    /// Measures the placement before MATRIX-274, an inset around the
    /// `NavigationStack`, and reports what it did as the skip reason: the
    /// result depends on the simulator's UIKit, so it is a record, not a
    /// check.
    func testOuterInsetPlacementBeforeTheFix() throws {
        let layout = try measure(items: [.unverified(requested: false), .recoveryKeyNeeded], usesStack: true, placement: .outerInset)
        let verdict = layout.bannerCoversBar || layout.bannerCoversRows
            ? "the banner overlaps the navigation bar or the rows"
            : "the banner pushes the navigation bar down, no overlap at rest"
        throw XCTSkip("MATRIX-274 outer inset: \(verdict). \(layout.description)")
    }

    // MARK: - Layout check

    private func assertNoOverlap(items: [SessionSecurityItem], usesStack: Bool) throws {
        let layout = try measure(items: items, usesStack: usesStack, placement: .shell)
        XCTAssertGreaterThan(layout.banner.height, 0, "the banner shows nothing")
        XCTAssertFalse(layout.bannerCoversBar, "the banner covers the navigation bar: \(layout.description)")
        XCTAssertFalse(layout.bannerCoversRows, "the banner covers the first row: \(layout.description)")
        XCTAssertGreaterThanOrEqual(
            layout.banner.minY,
            layout.bar.maxY - 0.5,
            "the banner is not under the navigation bar: \(layout.description)"
        )
    }

    private func measure(items: [SessionSecurityItem], usesStack: Bool, placement: Placement) throws -> Layout {
        let box = FrameBox()
        let window = try host(items: items, usesStack: usesStack, placement: placement, box: box)

        var bar: CGRect?
        var row: CGRect?
        let laidOut = waitUntil {
            bar = Self.navigationBarFrame(in: window, sidebar: !usesStack)
            row = Self.firstRowFrame(in: window)
            return bar != nil && row != nil && box.frame != nil
        }
        XCTAssertTrue(laidOut, "the list or the banner did not show")
        // Let the layout settle, then read again.
        RunLoop.main.run(until: Date.now.addingTimeInterval(0.5))
        bar = Self.navigationBarFrame(in: window, sidebar: !usesStack)
        row = Self.firstRowFrame(in: window)

        return try Layout(
            safeTop: window.safeAreaInsets.top,
            banner: XCTUnwrap(box.frame),
            bar: XCTUnwrap(bar),
            firstRow: XCTUnwrap(row)
        )
    }

    // MARK: - Hosting

    private func host(items: [SessionSecurityItem], usesStack: Bool, placement: Placement, box: FrameBox) throws -> UIWindow {
        let banner = SessionSecurityBanner(model: SessionSecurityModel(appState: AppState()), items: items) { frame in
            box.frame = frame
        }
        let controller: UIViewController = switch placement {
        case .shell:
            UIHostingController(rootView: shell(usesStack: usesStack, banner: banner))
        case .outerInset:
            UIHostingController(
                rootView: shell(usesStack: usesStack, banner: nil)
                    .safeAreaInset(edge: .top, spacing: 0) { banner }
            )
        }
        if !usesStack {
            // A regular-width window, so the split view shows its sidebar
            // beside the detail column.
            controller.traitOverrides.horizontalSizeClass = .regular
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        if !usesStack {
            window.frame = CGRect(x: 0, y: 0, width: 1024, height: 768)
        }
        window.rootViewController = controller
        window.makeKeyAndVisible()
        addTeardownBlock { @MainActor in
            window.isHidden = true
        }
        return window
    }

    private func shell(usesStack: Bool, banner: SessionSecurityBanner?) -> some View {
        RoomNavigationShell(
            rooms: Item.all,
            isLoading: false,
            imageLoader: nil,
            usesStack: usesStack,
            filter: .constant(.inbox),
            banner: banner
        ) { _ in
            EmptyView()
        }
    }

    // MARK: - UIKit reads

    /// The navigation bar of the room list, in window coordinates. On iPad,
    /// the leftmost bar (the sidebar's).
    private static func navigationBarFrame(in window: UIWindow, sidebar: Bool) -> CGRect? {
        let bars = views(of: UINavigationBar.self, in: window)
            .filter { !$0.isHidden && $0.bounds.height > 0 }
            .map { $0.convert($0.bounds, to: window) }
        return sidebar ? bars.min { $0.minX < $1.minX } : bars.first
    }

    /// The top row of the room list, in window coordinates. On iPad, of
    /// the leftmost list (the sidebar's).
    private static func firstRowFrame(in window: UIWindow) -> CGRect? {
        let lists = views(of: UICollectionView.self, in: window)
            .filter { !$0.visibleCells.isEmpty }
        let list = lists.min { $0.convert($0.bounds, to: window).minX < $1.convert($1.bounds, to: window).minX }
        return list?.visibleCells
            .map { $0.convert($0.bounds, to: window) }
            .min { $0.minY < $1.minY }
    }

    private static func views<View: UIView>(of type: View.Type, in root: UIView) -> [View] {
        var found: [View] = []
        if let view = root as? View {
            found.append(view)
        }
        for subview in root.subviews {
            found += views(of: type, in: subview)
        }
        return found
    }

    /// Runs the main run loop until `condition` holds, or the timeout passes.
    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) -> Bool {
        let deadline = Date.now.addingTimeInterval(timeout)
        while Date.now < deadline {
            if condition() { return true }
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.05))
        }
        return condition()
    }
}
