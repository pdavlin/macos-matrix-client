@testable import MactrixiOS
import Models
import SnapshotTesting
import SwiftUI
import Tokens
import UI
import UIKit
import XCTest

/// MATRIX-280: the iOS merged timeline of a DM with one person on two
/// networks (Slack and WhatsApp), in light, and the composer's target chip
/// and the screen title.
///
/// The rows are the shared merge and row builder (`MergedTimelineMerger`,
/// `MergedTimelineRowBuilder`), drawn with the iOS `TimelineRowContent` a
/// cell draws, on its non-SDK path (an SDK item cannot be built in a test):
/// the timeline start, the day divider, a source note over each run from
/// another network, and the messages in time order.
///
/// Pixels differ between simulator runtimes, so the references hold for the
/// runtime and device they were recorded on (`SnapshotRuntime`). Another
/// runtime, as on CI, skips these tests. To record: run the tests one time
/// on that runtime (they record and fail), then run them again.
@MainActor
final class MergedTimelineSnapshotTests: XCTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(SnapshotRuntime.matchesReferences, SnapshotRuntime.skipReason)
    }

    func testMergedTimelineOfTwoNetworksLight() {
        assertSnapshot(of: timeline(), as: image(.light), named: "light")
    }

    func testComposerTargetChipLight() {
        assertSnapshot(of: targetChip(reason: .recentActivity), as: image(.light), named: "light")
    }

    func testComposerTargetChipWhileReplyingLight() {
        assertSnapshot(of: targetChip(reason: .reply), as: image(.light), named: "light")
    }

    func testMergedChatTitleLight() {
        let title = MergedChatTitle(name: "Justin", subtitle: "Slack • DevObsessed and WhatsApp")
            .padding(8)
            .frame(width: 280)
            .background(Color(.systemBackground))
        assertSnapshot(of: title, as: image(.light), named: "light")
    }

    // MARK: - Views

    private func timeline() -> some View {
        let rows = MergedSnapshotRows.rows()
        // Display order is newest first; the screen draws the oldest on top.
        let chronological = Array(rows.reversed())
        let context = TimelineRowContext(
            timeline: nil,
            imageLoader: nil,
            ownUserId: MergedSnapshotRows.me,
            showsReadReceipts: false,
            typography: TimelineTypography(base: 15),
            retryPagination: {}
        )
        return VStack(spacing: 0) {
            ForEach(Array(chronological.enumerated()), id: \.offset) { index, row in
                TimelineRowContent(
                    row: row,
                    showsSenderHeader: TimelineSenderGrouping.showsSenderHeader(
                        row,
                        olderNeighbor: index > 0 ? chronological[index - 1] : nil
                    ),
                    context: context
                )
            }
        }
        .frame(width: 390)
        .background(Color(.systemBackground))
    }

    private func targetChip(reason: MergedSendTarget.Reason) -> some View {
        MergedComposerTargetChip(
            options: [
                ComposerTargetOption(id: MergedSnapshotRows.slackRoom, name: "DevObsessed", network: .slack),
                ComposerTargetOption(id: MergedSnapshotRows.whatsAppRoom, name: "", network: .whatsApp),
            ],
            target: MergedSendTarget(roomId: MergedSnapshotRows.slackRoom, reason: reason),
            onSelect: { _ in }
        )
        .padding(.bottom, 8)
        .frame(width: 390)
        .background(Color(.systemBackground))
    }

    private func image<Content: View>(_ style: UIUserInterfaceStyle) -> Snapshotting<Content, UIImage> {
        .image(layout: .sizeThatFits, traits: UITraitCollection(userInterfaceStyle: style))
    }
}

/// The merged rows of the snapshot: Justin on Slack and on WhatsApp, with
/// the account's own replies, through the shared merge.
enum MergedSnapshotRows {
    static let slackRoom = "!justin-slack:example.org"
    static let whatsAppRoom = "!justin-wa:example.org"
    static let me = "@me:example.org"
    static let justinSlack = "@slack_justin:example.org"
    static let justinWhatsApp = "@whatsapp_justin:example.org"

    static func rows() -> [TimelineRow] {
        let slack: [MergedSnapshotItem] = [
            .message("s1", in: slackRoom, from: justinSlack, minute: 0, body: "Did the deploy go out?"),
            .message("s2", in: slackRoom, from: me, minute: 2, body: "Yes, at noon."),
            .message("s3", in: slackRoom, from: justinSlack, minute: 30, body: "Thanks, the dashboard is green."),
        ]
        let whatsApp: [MergedSnapshotItem] = [
            .message("w1", in: whatsAppRoom, from: justinWhatsApp, minute: 10, body: "Lunch on Friday?"),
            .message("w2", in: whatsAppRoom, from: justinWhatsApp, minute: 11, body: "The new place on 5th."),
            .message("w3", in: whatsAppRoom, from: me, minute: 15, body: "Sounds good 👍"),
        ]
        let calendar = Calendar.current
        let content = MergedTimelineMerger.merge(
            [
                MergedTimelineMember(roomId: slackRoom, items: slack, reachedStart: true),
                MergedTimelineMember(roomId: whatsAppRoom, items: whatsApp, reachedStart: true),
            ],
            calendar: calendar
        )
        let labels = [
            slackRoom: MergedSourceLabel(roomId: slackRoom, network: .slack, roomName: "DevObsessed"),
            whatsAppRoom: MergedSourceLabel(roomId: whatsAppRoom, network: .whatsApp, roomName: nil),
        ]
        return MergedTimelineRowBuilder.displayRows(from: content, labels: labels, calendar: calendar).map(\.row)
    }
}

/// One message of a member room, with its row.
struct MergedSnapshotItem: MergedTimelineRowItem {
    let mergedItemId: String
    let mergedItemKind: MergedTimelineItemKind
    let mergedRow: TimelineRow
    let mergedContentRevision: Int
    let mergedReceiptEventId: String?

    static func message(
        _ id: String,
        in room: String,
        from sender: String,
        minute: Int,
        body: String
    ) -> MergedSnapshotItem {
        let name = sender == MergedSnapshotRows.me ? "Me" : "Justin"
        let components = DateComponents(year: 2026, month: 11, day: 25, hour: 12, minute: minute)
        let date = Calendar.current.date(from: components) ?? Date(timeIntervalSince1970: 0)
        let event = MergedSnapshotEvent(
            sender: sender,
            displayName: name,
            body: body,
            date: date,
            isOwn: sender == MergedSnapshotRows.me
        )
        return MergedSnapshotItem(
            mergedItemId: id,
            mergedItemKind: .event(serverTimestamp: date),
            mergedRow: .message(
                uniqueId: MergedTimelineEntryID.item(roomId: room, itemId: id),
                event: event,
                kind: .text,
                heightFingerprint: TimelineRowHeightFingerprint(
                    body: MessageBodyGeometry(variant: "text", text: body),
                    hasThreadSummary: false,
                    senderName: name,
                    reactions: ReactionStripGeometry(pills: [], hasReadReceipts: false)
                )
            ),
            mergedContentRevision: 0,
            mergedReceiptEventId: "$" + id
        )
    }
}

/// A text message with a fixed sender, time, and body.
struct MergedSnapshotEvent: TimelineTextEvent {
    let sender: String
    let displayName: String?
    let body: String
    let date: Date
    let isOwn: Bool

    var formattedBody: String? { nil }
    var media: TimelineMedia? { nil }
    var quotedReply: ComposerReply? { nil }
    var reactionPills: [TimelineReactionPill] { [] }

    var isRemote: Bool { true }
    var senderProfileDetails: ProfileDetails {
        .ready(displayName: displayName, displayNameAmbiguous: false, avatarUrl: nil)
    }

    var isEditable: Bool { false }
    var sendState: LocalSendState? { nil }
    var localCreatedAt: UInt64? { nil }
    var userReadReceipts: [String: Receipt] { [:] }
    var canBeRepliedTo: Bool { true }
    var userId: String { sender }
    var avatarUrl: String? { nil }
}
