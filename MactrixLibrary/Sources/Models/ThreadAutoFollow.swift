import Foundation

/// When the app follows a thread by itself (MATRIX-286): only when the
/// account takes part in it, as MSC4306 intends.
///
/// The SDK's own automatic follow is off (`MatrixClient.sdkThreadSubscriptions`).
/// At the pinned SDK its thread subscriber task followed a thread for every
/// new reply that the room's push rules make notify, because it evaluates
/// the rules with no thread check (`event_cache/tasks.rs`,
/// `handle_thread_subscriber_linked_chunk_update`, upstream issue #6735). In
/// an All Messages room or a DM that is every reply. So the app has the
/// three triggers:
/// - `ownMessage`: the account sent a message in the thread from Round. A
///   manual subscription, as MSC4306 asks of the sending client. It follows
///   again after an Unfollow: a post is an intent to follow.
/// - `mention`: a message in the thread mentions the account (the SDK's
///   `NotificationItem.hasMention`). Skipped for a thread that the app
///   handled on this device, so an Unfollow holds against later mentions.
///   The mention itself still notifies by the server's mention rules.
/// - `firstReplyToOwnRoot`: the own-root rule (MATRIX-261), with
///   `OwnRootFollowRule`.
public enum ThreadAutoFollowRule {
    public enum Trigger: Equatable, Sendable {
        case ownMessage
        case mention
        case firstReplyToOwnRoot
    }

    /// The decision for `trigger`, with the same answers as
    /// `OwnRootFollowRule`.
    ///
    /// - Parameters:
    ///   - support: the server's MSC4306 support. A server that refused
    ///     the endpoint gets no call. An own message and a mention also act
    ///     while the support is not known: one call, and a refusal is
    ///     evidence.
    ///   - isHandled: whether the app handled the root on this device.
    ///   - read: the thread's state, `.notRead` before a read. An own
    ///     message reads the cache only: a set is cheaper than a read and
    ///     changes nothing on a followed thread.
    public static func decide(
        _ trigger: Trigger,
        support: ThreadSubscriptionSupport,
        isHandled: Bool,
        read: ThreadFollowRead
    ) -> OwnRootFollowRule.Decision {
        switch trigger {
        case .firstReplyToOwnRoot:
            return OwnRootFollowRule.decide(support: support, isHandled: isHandled, read: read)
        case .ownMessage:
            guard support != .unsupported else { return .skip(.serverWithoutThreadSubscriptions) }
            return read == .followed ? .skip(.alreadyFollowed) : .follow
        case .mention:
            guard support != .unsupported else { return .skip(.serverWithoutThreadSubscriptions) }
            return OwnRootFollowRule.decide(support: .supported, isHandled: isHandled, read: read)
        }
    }

    /// The thread that a notification asks the mention trigger to follow:
    /// the root of a message in a thread that mentions the account, else
    /// nil.
    public static func mentionedThread(threadRoot: String?, hasMention: Bool?) -> String? {
        hasMention == true ? threadRoot : nil
    }
}
