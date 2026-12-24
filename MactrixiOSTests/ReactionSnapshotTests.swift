@testable import MactrixiOS
import Models
import SwiftUI
import Tokens
import UI
import UIKit
import XCTest

/// MATRIX-249: the iOS reaction surfaces, in light and dark. A row with
/// reaction chips (an own reaction, another, and a custom emoji), the card
/// that a long press on a chip shows, and the reaction picker as its sheet
/// draws it at the large and the medium detent (MATRIX-327). A system menu
/// cannot be drawn into an image, so the long-press menus are tested in
/// `ReactionMenuTests`.
///
/// The row is the iOS `TimelineRowContent` that a cell draws, on its non-SDK
/// path (an SDK item cannot be built in a test). Both paths draw the chips
/// with the same shared view.
@MainActor
final class ReactionSnapshotTests: SnapshotTestCase {
    private static let own = "@me:example.org"

    /// The space of the picker sheet on the iPhone 17 (402 by 874 pt) at
    /// each detent, above the home indicator: about the screen less its top
    /// safe area at `.large`, and about half the screen at `.medium`. A test
    /// cannot show a real sheet, so these sizes stand in for it.
    private static let largeSheet = CGSize(width: SnapshotTestCase.screen.width, height: 768)
    private static let mediumSheet = CGSize(width: SnapshotTestCase.screen.width, height: 403)

    // MARK: Chips on a row

    func testChipsOnRowLight() {
        assertPicture(of: reactedRow(), .light)
    }

    func testChipsOnRowDark() {
        assertPicture(of: reactedRow(), .dark)
    }

    // MARK: Who reacted

    func testPeopleCardLight() {
        assertPicture(of: card(), .light)
    }

    func testPeopleCardDark() {
        assertPicture(of: card(), .dark)
    }

    /// A long list wraps inside the card's width.
    func testPeopleCardWithManyPeople() {
        let text = "Ana, Ben, You, Cy, Di, Ed, Flo, Gus, Hal and Ivy"
        assertPicture(of: card(text: text), .light)
    }

    /// A custom emoji with no loader draws the generic glyph in the box of
    /// an emoji, with its shortcode before the people.
    func testPeopleCardForACustomEmoji() {
        assertPicture(of: card(key: "mxc://example.org/parrot", text: ":partyparrot: · Ana and You"), .light)
    }

    // MARK: Picker sheet

    /// The grid fills the sheet down to its bottom edge, 8 columns wide.
    func testPickerSheetLargeLight() {
        assertPicture(of: picker(in: Self.largeSheet), .light)
    }

    func testPickerSheetLargeDark() {
        assertPicture(of: picker(in: Self.largeSheet), .dark)
    }

    func testPickerSheetMediumLight() {
        assertPicture(of: picker(in: Self.mediumSheet), .light)
    }

    func testPickerSheetMediumDark() {
        assertPicture(of: picker(in: Self.mediumSheet), .dark)
    }

    // MARK: - Views

    private func reactedRow() -> some View {
        let event = ReactedEvent(reactionPills: [
            pill("👍", ["@ana:example.org", Self.own]),
            pill("🎉", ["@ana:example.org", "@ben:example.org", "@cy:example.org"]),
            pill("mxc://example.org/parrot", ["@ben:example.org"]),
        ])
        return TimelineRowContent(
            row: event.row,
            showsSenderHeader: true,
            context: TimelineRowContext(
                timeline: nil,
                imageLoader: nil,
                ownUserId: Self.own,
                showsReadReceipts: false,
                typography: TimelineTypography(base: 15),
                retryPagination: {}
            )
        )
        .frame(width: 390)
        .background(Color(.systemBackground))
    }

    private func card(key: String = "👍", text: String = "Ana, Ben and You") -> some View {
        UI.ReactionChipPeopleCard(key: key, text: text, imageLoader: nil)
            .background(Color(.secondarySystemBackground))
    }

    /// The sheet's own picker composition, in the space of a detent.
    private func picker(in sheet: CGSize) -> some View {
        TimelineReactionPickerSheet.picker(recents: ["😂", "🔥", "👀", "🙏"]) { _ in }
            .frame(width: sheet.width, height: sheet.height)
            .background(Color(.systemBackground))
    }

    private func pill(_ key: String, _ senderIds: [String]) -> TimelineReactionPill {
        TimelineReactionPill(
            key: key,
            senders: senderIds.map { TimelineReactionPill.Sender(senderId: $0, date: Date(timeIntervalSince1970: 0)) }
        )
    }
}

/// A message with fixed reactions, sender, time, and body.
private struct ReactedEvent: TimelineTextEvent {
    let reactionPills: [TimelineReactionPill]

    var body: String { "The deploy is green again." }
    var formattedBody: String? { nil }
    var media: TimelineMedia? { nil }
    var quotedReply: ComposerReply? { nil }

    var isRemote: Bool { true }
    var sender: String { "@ben:example.org" }
    var senderProfileDetails: ProfileDetails { .ready(displayName: "Ben", displayNameAmbiguous: false, avatarUrl: nil) }
    var isOwn: Bool { false }
    var isEditable: Bool { false }
    var date: Date {
        let components = DateComponents(year: 2026, month: 11, day: 26, hour: 9, minute: 15)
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
            uniqueId: "$reacted",
            event: self,
            kind: .text,
            heightFingerprint: TimelineRowHeightFingerprint(
                body: MessageBodyGeometry(variant: "text", text: body),
                senderName: "Ben",
                reactions: ReactionStripGeometry(
                    reactions: reactionPills.lazy.map { (key: $0.key, senderCount: $0.senders.count) },
                    hasReadReceipts: false
                )
            )
        )
    }
}
