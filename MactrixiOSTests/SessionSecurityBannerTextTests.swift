import Core
@testable import MactrixiOS
import SwiftUI
import UIKit
import XCTest

/// MATRIX-319: no text of the security banner is cut in the room list at the
/// accessibility text sizes. A cut text has fewer lines, so its accessibility
/// element is less high than the one of the same banner with its ideal
/// height, the one it has when nothing limits it.
@MainActor
final class SessionSecurityBannerTextTests: XCTestCase {
    private var window: UIWindow?

    override func setUp() async throws {
        try await super.setUp()
        AccessibilityElements.setAutomation(true)
    }

    override func tearDown() async throws {
        AccessibilityElements.setAutomation(false)
        window?.isHidden = true
        window = nil
        try await super.tearDown()
    }

    func testEachTextHasItsFullHeight() throws {
        let banners: [[SessionSecurityItem]] = [
            [.identityReset],
            [.unverified(requested: false)],
            [.unverified(requested: true)],
            [.incomingRequest(senderID: "@sample:example.org")],
            [.recoverySetup],
            [.recoveryKeyNeeded],
            [.identityReset, .unverified(requested: true), .recoveryKeyNeeded],
        ]
        let textSizes: [UIContentSizeCategory] = [
            .accessibilityMedium,
            .accessibilityLarge,
            .accessibilityExtraLarge,
            .accessibilityExtraExtraLarge,
            .accessibilityExtraExtraExtraLarge,
        ]
        for items in banners {
            for textSize in textSizes {
                for width in [CGFloat(402), 440] {
                    let banner = SessionSecurityBanner(model: SessionSecurityModel(appState: AppState()), items: items)
                    let full = try texts(of: fullHeight(banner), width: width, textSize)
                    let inList = try texts(of: shell(banner), width: width, textSize)
                    XCTAssertGreaterThanOrEqual(full.count, 3)
                    for text in full {
                        let height = inList.first { $0.label == text.label }?.frame.height ?? 0
                        XCTAssertEqual(height, text.frame.height, accuracy: 1, "\(text.label) \(width) \(textSize.rawValue)")
                    }
                }
            }
        }
    }

    /// In a row, because a list has its own style for a label.
    private func fullHeight(_ banner: SessionSecurityBanner) -> some View {
        List {
            banner
                .fixedSize(horizontal: false, vertical: true)
                .listRowInsets(EdgeInsets())
        }
        .listStyle(.plain)
    }

    private func shell(_ banner: SessionSecurityBanner) -> some View {
        RoomNavigationShell(
            rooms: SampleRoomListItem.all,
            isLoading: false,
            imageLoader: nil,
            usesStack: true,
            filter: .constant(.inbox),
            banner: banner
        ) { _ in
            EmptyView()
        }
    }

    private func texts(
        of view: some View,
        width: CGFloat,
        _ textSize: UIContentSizeCategory
    ) throws -> [AccessibilityElements.Element] {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        window?.isHidden = true
        let window = UIWindow(windowScene: scene)
        self.window = window
        window.frame = CGRect(x: 0, y: 0, width: width, height: 874)
        window.traitOverrides.preferredContentSizeCategory = textSize
        window.rootViewController = UIHostingController(rootView: view)
        window.makeKeyAndVisible()

        // Until the layout does not change.
        let deadline = Date.now.addingTimeInterval(5)
        var last: [AccessibilityElements.Element] = []
        while Date.now < deadline {
            RunLoop.main.run(until: Date.now.addingTimeInterval(0.1))
            let found = AccessibilityElements.all(in: window)
            if !found.isEmpty, found == last { break }
            last = found
        }
        return last
    }
}
