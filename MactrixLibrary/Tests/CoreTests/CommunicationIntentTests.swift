#if os(macOS)
    @testable import Core
    import Foundation
    import Intents
    import Models
    import Testing

    /// MATRIX-146: the `INSendMessageIntent` of a communication notification.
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

        @Test func timeLimitReturnsValueInTime() async {
            let value: Int? = await TimeLimit.value(within: .seconds(5)) { 1 }
            #expect(value == 1)
        }
    }
#endif
