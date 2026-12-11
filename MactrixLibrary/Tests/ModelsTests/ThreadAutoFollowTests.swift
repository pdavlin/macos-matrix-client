import Foundation
import Models
import Testing

/// MATRIX-286: when the app follows a thread by itself.
struct ThreadAutoFollowTests {
    /// An own message follows with no read, also while the support is not
    /// known, and also after an Unfollow on this device.
    @Test func ownMessageFollowsWithNoRead() {
        for support: ThreadSubscriptionSupport in [.unknown, .supported] {
            for isHandled in [false, true] {
                let decision = ThreadAutoFollowRule.decide(.ownMessage, support: support, isHandled: isHandled, read: .notRead)
                #expect(decision == .follow)
            }
        }
        #expect(ThreadAutoFollowRule.decide(.ownMessage, support: .supported, isHandled: false, read: .followed) == .skip(.alreadyFollowed))
        #expect(
            ThreadAutoFollowRule.decide(.ownMessage, support: .unsupported, isHandled: false, read: .notRead)
                == .skip(.serverWithoutThreadSubscriptions)
        )
    }

    /// A mention reads the state first, follows a thread that the account
    /// does not follow, and never undoes an Unfollow on this device.
    @Test func mentionFollowsAfterARead() {
        #expect(ThreadAutoFollowRule.decide(.mention, support: .unknown, isHandled: false, read: .notRead) == .readFollowState)
        #expect(ThreadAutoFollowRule.decide(.mention, support: .supported, isHandled: false, read: .notFollowed) == .follow)
        #expect(ThreadAutoFollowRule.decide(.mention, support: .supported, isHandled: false, read: .followed) == .skip(.alreadyFollowed))
        #expect(ThreadAutoFollowRule.decide(.mention, support: .supported, isHandled: true, read: .notFollowed) == .skip(.alreadyHandled))
        #expect(
            ThreadAutoFollowRule.decide(.mention, support: .unsupported, isHandled: false, read: .notRead)
                == .skip(.serverWithoutThreadSubscriptions)
        )
    }

    /// The own-root trigger is the MATRIX-261 rule.
    @Test func firstReplyToOwnRootIsTheOwnRootRule() {
        for support: ThreadSubscriptionSupport in [.unknown, .supported, .unsupported] {
            for read: ThreadFollowRead in [.notRead, .followed, .notFollowed, .failed] {
                #expect(
                    ThreadAutoFollowRule.decide(.firstReplyToOwnRoot, support: support, isHandled: false, read: read)
                        == OwnRootFollowRule.decide(support: support, isHandled: false, read: read)
                )
            }
        }
    }

    /// A reply that the room's rules make notify follows nothing: only a
    /// mention does. This is the SDK behavior of #6735 that the app replaces.
    @Test func onlyAMentionInAThreadIsATrigger() {
        #expect(ThreadAutoFollowRule.mentionedThread(threadRoot: "$root", hasMention: true) == "$root")
        #expect(ThreadAutoFollowRule.mentionedThread(threadRoot: "$root", hasMention: false) == nil)
        #expect(ThreadAutoFollowRule.mentionedThread(threadRoot: "$root", hasMention: nil) == nil)
        #expect(ThreadAutoFollowRule.mentionedThread(threadRoot: nil, hasMention: true) == nil)
    }
}
