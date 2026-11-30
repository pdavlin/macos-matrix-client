@testable import MactrixiOS
import Models
import XCTest

/// MATRIX-252: the Edit and Delete entries of the iOS long-press menu. The
/// shared action model decides them, with the own part of the room's redact
/// permission: the iOS fence deletes own messages only.
@MainActor
final class EditMenuTests: XCTestCase {
    private static let member = MessageRedactPermission(canRedactOwn: true, canRedactOther: false)
    private static let moderator = MessageRedactPermission(canRedactOwn: true, canRedactOther: true)

    private func subject(
        _ content: MessageActionSubject.Content = .text,
        isOwn: Bool = true,
        eventId: String? = "$message",
        redactPermission: MessageRedactPermission = member,
        isEditable: Bool = true
    ) -> MessageActionSubject {
        MessageActionSubject(
            content: content,
            isOwn: isOwn,
            eventId: eventId,
            canBeRepliedTo: eventId != nil,
            isPinned: false,
            copyableText: content == .text ? "hello" : nil,
            redactPermission: redactPermission.ownMessagesOnly,
            isEditable: isEditable
        )
    }

    func testOwnEditableMessageOffersEditThenDelete() {
        XCTAssertEqual(TimelineEditMenu.actions(for: subject()), [.edit, .redact])
    }

    func testOwnMediaOffersCaptionEditAndDelete() {
        XCTAssertEqual(TimelineEditMenu.actions(for: subject(.image)), [.edit, .redact])
    }

    /// A bridge or a message type the SDK cannot edit: Delete only.
    func testOwnMessageTheSDKCannotEditOffersDeleteOnly() {
        XCTAssertEqual(TimelineEditMenu.actions(for: subject(isEditable: false)), [.redact])
    }

    /// The SDK edits and redacts a local echo through its transaction ID.
    func testOwnLocalEchoOffersEditAndDelete() {
        XCTAssertEqual(TimelineEditMenu.actions(for: subject(eventId: nil)), [.edit, .redact])
    }

    /// No moderator delete on iOS, also for a moderator.
    func testOtherPersonsMessageOffersNeither() {
        XCTAssertEqual(TimelineEditMenu.actions(for: subject(isOwn: false, redactPermission: Self.moderator)), [])
    }

    func testPowerLevelsThatForbidOwnDeleteGiveEditOnly() {
        let forbidden = MessageRedactPermission(canRedactOwn: false, canRedactOther: true)
        XCTAssertEqual(TimelineEditMenu.actions(for: subject(redactPermission: forbidden)), [.edit])
    }

    func testNoDeleteBeforeThePowerLevelsLoad() {
        XCTAssertEqual(TimelineEditMenu.actions(for: subject(redactPermission: .none)), [.edit])
    }

    func testRedactedMessageOffersNeither() {
        XCTAssertEqual(TimelineEditMenu.actions(for: subject(.redacted)), [])
    }
}
