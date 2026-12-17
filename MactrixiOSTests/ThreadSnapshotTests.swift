@testable import MactrixiOS
import Models
import SwiftUI
import Tokens
import UIKit
import XCTest

/// MATRIX-245: the iOS thread chip on a root row, and the thread screen's
/// title, in light and dark.
///
/// The row is the iOS `TimelineRowContent` that a cell draws, on its non-SDK
/// path (an SDK item cannot be built in a test). Both paths draw the chip
/// with the same shared view and the same rule (`ThreadRootRule.showsChip`).
@MainActor
final class ThreadSnapshotTests: SnapshotTestCase {
    // MARK: Chip on a root row

    func testChipOnRootRowLight() {
        assertPicture(of: rootRow(), .light)
    }

    func testChipOnRootRowDark() {
        assertPicture(of: rootRow(), .dark)
    }

    // MARK: Thread screen title

    func testThreadScreenTitleLight() {
        assertPicture(of: title(), .light)
    }

    func testThreadScreenTitleDark() {
        assertPicture(of: title(), .dark)
    }

    /// The thread still loads: the room name only.
    func testThreadScreenTitleWhileLoading() {
        assertPicture(of: title(replyCount: nil), .light)
    }

    // MARK: - Views

    private func rootRow() -> some View {
        let event = ThreadRootEvent()
        return TimelineRowContent(
            row: event.row,
            showsSenderHeader: true,
            context: TimelineRowContext(
                timeline: nil,
                imageLoader: nil,
                ownUserId: "@me:example.org",
                showsReadReceipts: false,
                typography: TimelineTypography(base: 15),
                retryPagination: {}
            )
        )
        .frame(width: 390)
        .background(Color(.systemBackground))
    }

    private func title(replyCount: Int? = 4) -> some View {
        ThreadScreenTitle(roomName: "#general", replyCount: replyCount)
            .padding(8)
            .frame(width: 280)
            .background(Color(.systemBackground))
    }
}

/// A thread summary with a fixed count, latest reply, and repliers.
private struct StubThreadSummary: Models.ThreadSummary {
    func numReplies() -> UInt64 {
        4
    }

    var description: String? { "fixed, rerun now" }

    var repliers: [ThreadReplier] {
        [
            ThreadReplier(userId: "@cy:example.org", displayName: "Cy", avatarUrl: nil),
            ThreadReplier(userId: "@ana:example.org", displayName: "Ana", avatarUrl: nil),
        ]
    }
}

/// A thread root message with a fixed sender, time, and body.
private struct ThreadRootEvent: TimelineTextEvent {
    var body: String { "The deploy failed on the second step." }
    var formattedBody: String? { nil }
    var media: TimelineMedia? { nil }
    var quotedReply: ComposerReply? { nil }
    var reactionPills: [TimelineReactionPill] { [] }
    var threadSummary: (any Models.ThreadSummary)? { StubThreadSummary() }

    var isRemote: Bool { true }
    var sender: String { "@ben:example.org" }
    var senderProfileDetails: ProfileDetails { .ready(displayName: "Ben", displayNameAmbiguous: false, avatarUrl: nil) }
    var isOwn: Bool { false }
    var isEditable: Bool { false }
    var date: Date {
        let components = DateComponents(year: 2026, month: 11, day: 25, hour: 10, minute: 42)
        return Calendar.current.date(from: components) ?? Date(timeIntervalSince1970: 0)
    }

    var sendState: LocalSendState? { nil }
    var localCreatedAt: UInt64? { nil }
    var userReadReceipts: [String: Receipt] { [:] }
    var canBeRepliedTo: Bool { true }
    var userId: String { "@ben:example.org" }
    var displayName: String? { "Ben" }
    var avatarUrl: String? { nil }

    var row: TimelineRow {
        .message(
            uniqueId: "$root",
            event: self,
            kind: .text,
            heightFingerprint: TimelineRowHeightFingerprint(
                body: MessageBodyGeometry(variant: "text", text: body),
                hasThreadSummary: true,
                senderName: "Ben",
                reactions: ReactionStripGeometry(pills: [], hasReadReceipts: false)
            )
        )
    }
}
