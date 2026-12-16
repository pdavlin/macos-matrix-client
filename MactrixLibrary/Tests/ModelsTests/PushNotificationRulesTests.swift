import Foundation
import Models
import Testing

/// MATRIX-284: the iOS push rules.
struct PushNotificationRulesTests {
    // MARK: The sync listener's platform rule

    @Test func macBannersComeFromTheSyncListener() {
        #expect(MessageBannerSource.source(on: .macOS) == .syncListener)
    }

    @Test func iOSBannersComeFromPush() {
        #expect(MessageBannerSource.source(on: .iOS) == .push)
    }

    /// `swift test` runs on the Mac.
    @Test func thisBuildIsTheMac() {
        #expect(MessageBannerSource.currentPlatform == .macOS)
        #expect(MessageBannerSource.current == .syncListener)
    }

    // MARK: The extension's gate

    @Test func postedPushIsABannerWithSound() {
        let decision = NotificationDecision.decide(isMutedByLabel: false, isLowPriority: false, settings: NotificationPreferences())
        #expect(PushPresentation.presentation(decision: decision, isNoisy: true) == .banner(playsSound: true))
        #expect(PushPresentation.presentation(decision: decision, isNoisy: nil) == .banner(playsSound: true))
    }

    /// The push rules say the event is not noisy: a banner without the sound.
    @Test func quietPushIsABannerWithoutSound() {
        let decision = NotificationDecision.decide(isMutedByLabel: false, isLowPriority: false, settings: NotificationPreferences())
        #expect(PushPresentation.presentation(decision: decision, isNoisy: false) == .banner(playsSound: false))
    }

    @Test func labelMutedChatHasNoBanner() {
        let decision = NotificationDecision.decide(isMutedByLabel: true, isLowPriority: false, settings: NotificationPreferences())
        #expect(PushPresentation.presentation(decision: decision, isNoisy: true) == .listOnly(.mutedByLabel))
    }

    @Test func lowPriorityChatHasNoBanner() {
        let decision = NotificationDecision.decide(isMutedByLabel: true, isLowPriority: true, settings: NotificationPreferences())
        #expect(PushPresentation.presentation(decision: decision, isNoisy: true) == .listOnly(.lowPriority))
    }

    // MARK: The avatar time budget

    @Test func earlyPushGetsTheFullAvatarTime() {
        #expect(PushAvatarBudget.timeout(elapsed: .seconds(1)) == PushAvatarBudget.maximum)
    }

    /// A slow event lookup leaves the avatars only the time to the deadline.
    @Test func latePushGetsTheTimeThatIsLeft() {
        #expect(PushAvatarBudget.timeout(elapsed: .seconds(24)) == .seconds(1))
    }

    /// No time left: the banner shows without pictures.
    @Test func pushAtTheDeadlineGetsNoAvatars() {
        #expect(PushAvatarBudget.timeout(elapsed: .milliseconds(24900)) == nil)
        #expect(PushAvatarBudget.timeout(elapsed: .seconds(40)) == nil)
    }
}
