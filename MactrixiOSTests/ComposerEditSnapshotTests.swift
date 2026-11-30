@testable import MactrixiOS
import SnapshotTesting
import SwiftUI
import UIKit
import XCTest

/// MATRIX-252: the edit bar above the iOS composer field, in light and dark,
/// and with no preview line (a media message with no caption).
///
/// The references hold for the runtime and device they were recorded on
/// (`SnapshotRuntime`); another runtime skips these tests. To record again:
/// delete `__Snapshots__/ComposerEditSnapshotTests`, run the tests one time
/// (they record and fail), then run them again.
@MainActor
final class ComposerEditSnapshotTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(SnapshotRuntime.matchesReferences, SnapshotRuntime.skipReason)
    }

    func testEditBarLight() {
        assertSnapshot(of: ComposerBarRows.edit(), as: image(.light), named: "light")
    }

    func testEditBarDark() {
        assertSnapshot(of: ComposerBarRows.edit(), as: image(.dark), named: "dark")
    }

    func testEditBarWithoutPreview() {
        assertSnapshot(of: ComposerBarRows.edit(preview: ""), as: image(.light), named: "light")
    }

    private func image<Content: View>(_ style: UIUserInterfaceStyle) -> Snapshotting<Content, UIImage> {
        .image(layout: .sizeThatFits, traits: UITraitCollection(userInterfaceStyle: style))
    }
}

/// MATRIX-252: the edit bar takes the reply bar's place above the field, so
/// the field does not move when an edit starts. These run on any runtime, as
/// on CI: a height compares with a height of the same run.
@MainActor
final class ComposerEditBarHeightTests: XCTestCase {
    func testEditBarIsAsTallAsTheReplyBar() {
        XCTAssertEqual(height(of: ComposerBarRows.edit()), height(of: ComposerBarRows.reply()))
    }

    /// A long original text stays on one line.
    func testLongPreviewKeepsOneLine() {
        let long = String(repeating: "A long original message that does not fit. ", count: 6)
        XCTAssertEqual(height(of: ComposerBarRows.edit(preview: long)), height(of: ComposerBarRows.edit()))
    }

    private func height(of view: some View) -> CGFloat {
        UIHostingController(rootView: view).sizeThatFits(in: CGSize(width: 390, height: CGFloat.greatestFiniteMagnitude)).height
    }
}

/// The bars the composer tests draw, at a phone width.
enum ComposerBarRows {
    @MainActor
    static func edit(preview: String = "See you at 5 by the north entrance") -> some View {
        ComposerEditPreview(previewText: preview) {}
            .frame(width: 390)
            .background(Color(.systemBackground))
    }

    @MainActor
    static func reply() -> some View {
        ComposerReplyPreview(reply: ComposerReply(id: "$reply", senderName: "Ada", preview: "Lunch?")) {}
            .frame(width: 390)
            .background(Color(.systemBackground))
    }
}
