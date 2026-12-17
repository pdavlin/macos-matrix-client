@testable import MactrixiOS
import SwiftUI
import UIKit
import XCTest

/// MATRIX-252: the edit bar above the iOS composer field, in light and dark,
/// and with no preview line (a media message with no caption).
@MainActor
final class ComposerEditSnapshotTests: SnapshotTestCase {
    func testEditBarLight() {
        assertPicture(of: ComposerBarRows.edit(), .light)
    }

    func testEditBarDark() {
        assertPicture(of: ComposerBarRows.edit(), .dark)
    }

    func testEditBarWithoutPreview() {
        assertPicture(of: ComposerBarRows.edit(preview: ""), .light)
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
