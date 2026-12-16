@testable import MactrixiOS
import Models
import SwiftUI
import UIKit
import XCTest

/// MATRIX-298: when the in-app banner shows and leaves, also with a sheet
/// or an alert over the chat.
@MainActor
final class InAppMessageBannerTests: InAppMessageTestCase {
    // MARK: Something over the chat

    /// A controller that no code of the banner knows.
    func testAMessageWaitsUnderAUIKitSheet() throws {
        let (state, scene) = try hostAChat()
        let root = try XCTUnwrap(window?.rootViewController)
        root.present(UIViewController(), animated: true)
        try checkTheMessageWaits(in: scene) { root.dismiss(animated: true) }
        _ = state
    }

    func testAMessageWaitsUnderASwiftUISheet() throws {
        let (state, scene) = try hostAChat()
        state.showsSheet = true
        try checkTheMessageWaits(in: scene) { state.showsSheet = false }
    }

    func testAMessageWaitsUnderAnAlert() throws {
        let (state, scene) = try hostAChat()
        state.showsAlert = true
        try checkTheMessageWaits(in: scene) { state.showsAlert = false }
    }

    private func checkTheMessageWaits(in scene: InAppMessageScene, close: () -> Void) throws {
        XCTAssertTrue(waitUntil { !scene.isInFront }, "nothing is over the chat")
        scene.show(Self.message())
        spin(4.5)
        XCTAssertNil(scene.message, "the banner shows under the sheet")
        XCTAssertTrue(scene.isWaiting, "the message left unseen")

        close()
        XCTAssertTrue(waitUntil { scene.message != nil }, "the banner did not show")
        let shown = Date.now
        XCTAssertNil(window?.rootViewController?.presentedViewController)
        XCTAssertTrue(waitUntil { scene.message == nil }, "the banner did not leave")
        XCTAssertGreaterThan(Date.now.timeIntervalSince(shown), 3.5)
    }

    // MARK: The banner

    func testTheBannerLeavesByItself() throws {
        let (state, scene) = (ShellState(), InAppMessageScene())
        try host(usesStack: true, state: state, scene: scene)
        state.openRequest = RoomOpenRequest(roomID: "!dm1")
        wait(for: .chat(.room("!dm1")), in: scene)

        scene.show(Self.message())
        let shown = Date.now
        XCTAssertTrue(waitUntil { scene.message == nil }, "the banner did not leave")
        XCTAssertGreaterThan(Date.now.timeIntervalSince(shown), 3.5)
    }

    func testTheBannerStaysLongerWithVoiceOver() {
        XCTAssertEqual(InAppMessageTiming.duration(voiceOver: false), .seconds(4))
        XCTAssertGreaterThan(InAppMessageTiming.duration(voiceOver: true), .seconds(4))
    }

    /// The largest text size: the banner fits the width of a small iPhone
    /// and leaves room for the composer and the keyboard.
    func testTheBannerAtTheLargestTextSize() {
        let banner = InAppMessageBanner(message: Self.message(), imageLoader: nil, open: {}, dismiss: {}, setDragging: { _ in })
        let controller = UIHostingController(rootView: banner.environment(\.dynamicTypeSize, .accessibility5))
        let size = controller.sizeThatFits(in: CGSize(width: 296, height: 2000))
        XCTAssertLessThanOrEqual(size.width, 296)
        XCTAssertLessThan(size.height, 260)
    }
}
