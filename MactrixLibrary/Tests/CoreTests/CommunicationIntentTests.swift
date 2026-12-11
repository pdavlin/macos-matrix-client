@testable import Core
import Foundation
import Intents
import Models
import Testing
import UserNotifications
import Utils

/// MATRIX-146: the `INSendMessageIntent` of a communication notification.
/// MATRIX-284: the iOS Notification Service Extension uses the same intent,
/// avatar loader, and presentation.
@MainActor struct CommunicationIntentTests {
    private func plan(groupName: String?) -> CommunicationNotificationPlan {
        CommunicationNotificationPlan(
            conversationIdentifier: "!room",
            senderId: "@seth:x",
            senderDisplayName: "Seth Smith",
            senderAvatarUrl: nil,
            groupName: groupName,
            groupAvatarUrl: nil
        )
    }

    @Test func directMessageIntent() {
        let intent = MatrixNotifications.intent(
            for: plan(groupName: nil),
            body: "hi",
            ownUserId: "@me:x",
            senderImage: nil,
            groupImage: INImage(imageData: Data([1]))
        )
        #expect(intent.speakableGroupName == nil)
        #expect(intent.conversationIdentifier == "!room")
        #expect(intent.content == "hi")
        #expect(intent.sender?.displayName == "Seth Smith")
        #expect(intent.sender?.customIdentifier == "@seth:x")
        #expect(intent.recipients?.count == 1)
        #expect(intent.recipients?.first?.isMe == true)
        #expect(intent.__image(forParameterNamed: MatrixNotifications.groupImageParameter) == nil)
    }

    @Test func groupIntent() {
        let groupImage = INImage(imageData: Data([1]))
        let intent = MatrixNotifications.intent(
            for: plan(groupName: "Pizza Box Audit Committee"),
            body: "hi",
            ownUserId: nil,
            senderImage: INImage(imageData: Data([2])),
            groupImage: groupImage
        )
        #expect(intent.speakableGroupName?.spokenPhrase == "Pizza Box Audit Committee")
        #expect(intent.recipients?.count == 2)
        #expect(intent.sender?.image != nil)
        #expect(intent.__image(forParameterNamed: MatrixNotifications.groupImageParameter) != nil)
    }

    /// The timeout returns nil while the operation still runs.
    @Test func timeLimitReturnsNilAtTimeout() async {
        let value: Int? = await TimeLimit.value(within: .milliseconds(20)) {
            try? await Task.sleep(for: .seconds(5))
            return 1
        }
        #expect(value == nil)
    }

    /// The operation runs on the main actor. In a full parallel test run on
    /// CI, the main actor was busy for more than 5 seconds (run 48711306437),
    /// so the limit is long: an operation in time returns at once.
    @Test func timeLimitReturnsValueInTime() async {
        let value: Int? = await TimeLimit.value(within: .seconds(60)) { 1 }
        #expect(value == 1)
    }

    // MARK: MATRIX-284: the push's avatar time budget

    /// An avatar that does not load in time is left out.
    @Test func avatarLeftOutAtTimeout() async {
        let data = await NotificationAvatar.data("mxc://x/seth", within: .milliseconds(20)) { _ in
            try? await Task.sleep(for: .seconds(5))
            return Data([1])
        }
        #expect(data == nil)
    }

    @Test func avatarLoadedInTime() async {
        // A long limit, as in `timeLimitReturnsValueInTime`.
        let data = await NotificationAvatar.data("mxc://x/seth", within: .seconds(60)) { url in
            url == "mxc://x/seth" ? Data([7]) : nil
        }
        #expect(data == Data([7]))
    }

    /// No URL: nothing loads.
    @Test func noAvatarUrlLoadsNothing() async {
        let data = await NotificationAvatar.data(nil, within: .seconds(5)) { _ in
            Issue.record("no load without a URL")
            return Data([1])
        }
        #expect(data == nil)
    }

    /// No pictures (a timeout, or no time left): the group intent still has
    /// its name, so the banner is still a group conversation.
    @Test func groupIntentWithoutPicturesKeepsTheGroup() {
        let intent = MatrixNotifications.intent(
            for: plan(groupName: "Pizza Box Audit Committee"),
            body: "hi",
            ownUserId: "@me:x",
            senderImage: nil,
            groupImage: nil
        )
        #expect(intent.speakableGroupName?.spokenPhrase == "Pizza Box Audit Committee")
        #expect(intent.sender?.image == nil)
        #expect(intent.__image(forParameterNamed: MatrixNotifications.groupImageParameter) == nil)
    }

    // MARK: MATRIX-284: the push's presentation

    private let display = NotificationDisplay(
        title: "Seth Smith",
        subtitle: "",
        body: "hi",
        threadIdentifier: "!dm",
        playsSound: true
    )

    @Test func bannerPushKeepsTheSound() {
        let content = UNMutableNotificationContent()
        PushNotificationContent.apply(display, presentation: .banner(playsSound: true), to: content)
        #expect(content.title == "Seth Smith")
        #expect(content.body == "hi")
        #expect(content.threadIdentifier == "!dm")
        #expect(content.sound != nil)
        #expect(content.interruptionLevel != .passive)
    }

    /// A label-muted or Low Priority chat's push: no banner, no sound.
    @Test func gatedPushIsPassiveAndSilent() {
        let content = UNMutableNotificationContent()
        content.sound = .default
        PushNotificationContent.apply(display, presentation: .listOnly(.mutedByLabel), to: content)
        #expect(content.title == "Seth Smith")
        #expect(content.sound == nil)
        #expect(content.interruptionLevel == .passive)
    }
}
