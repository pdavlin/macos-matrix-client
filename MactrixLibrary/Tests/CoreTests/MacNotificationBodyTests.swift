@testable import Core
import Testing
import UserNotifications
import Utils

/// MATRIX-294: a Mac message notification shows its preview in the body,
/// with the text of the iOS push banner.
struct MacNotificationBodyTests {
    private func summary(body: NotificationSummary.Body, roomDisplayName: String = "Ops") -> NotificationSummary {
        NotificationSummary(
            roomID: "!room:davlin.io",
            roomDisplayName: roomDisplayName,
            isDirect: false,
            senderDisplayName: "Alice",
            body: body,
            isNoisy: true
        )
    }

    private func content(for body: NotificationSummary.Body) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        MatrixNotifications.applyBody(of: summary(body: body), to: content)
        return content
    }

    @Test func textGoesInTheBody() {
        let content = content(for: .text(" hello "))
        #expect(content.body == "hello")
        #expect(content.subtitle.isEmpty)
    }

    @Test(arguments: [
        NotificationSummary.Body.image, .video, .audio, .file, .sticker, .location, .poll, .encrypted, .other, .text("  "),
    ])
    func bodyIsTheIOSText(body: NotificationSummary.Body) {
        let content = content(for: body)
        #expect(content.body == NotificationDisplay.text(for: body))
        #expect(content.subtitle.isEmpty)
    }

    @Test func mediaAndOtherBodies() {
        #expect(content(for: .image).body == "Image")
        #expect(content(for: .encrypted).body == "Encrypted message")
        #expect(content(for: .other).body == "New message")
    }

    /// An invite keeps the room line, in the body.
    @Test func inviteBodyIsTheRoom() {
        let content = UNMutableNotificationContent()
        MatrixNotifications.applyBody(of: summary(body: .invite, roomDisplayName: "Pizza Box Audit Committee"), to: content)
        #expect(content.body == "Room Pizza Box Audit Committee")
        #expect(content.subtitle.isEmpty)
    }

    /// The title and the other fields stay as `sendNotification` set them.
    @Test func otherFieldsStay() {
        let content = UNMutableNotificationContent()
        content.title = "Alice in Ops"
        content.threadIdentifier = "merged:1"
        MatrixNotifications.applyBody(of: summary(body: .text("hi")), to: content)
        #expect(content.title == "Alice in Ops")
        #expect(content.threadIdentifier == "merged:1")
        #expect(content.body == "hi")
    }
}
