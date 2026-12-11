import Foundation

/// MATRIX-284: the path that posts a message banner on each platform.
///
/// The Mac has no push: the SDK's sync notification listener posts each
/// banner. On iOS, APNs and the Notification Service Extension post each
/// banner, also while the app runs. A sync listener banner would show a
/// second banner for the same message, so the iOS app does not register the
/// listener.
public enum MessageBannerSource: Equatable, Sendable {
    /// `MatrixNotifications`, the SDK's sync notification listener.
    case syncListener
    /// APNs and the Notification Service Extension.
    case push

    /// The platforms of the app.
    public enum Platform: Equatable, Sendable {
        case macOS
        case iOS
    }

    /// The banner source of `platform`.
    public static func source(on platform: Platform) -> MessageBannerSource {
        switch platform {
        case .macOS: .syncListener
        case .iOS: .push
        }
    }

    /// The platform of this build.
    public static var currentPlatform: Platform {
        #if os(macOS)
            .macOS
        #else
            .iOS
        #endif
    }

    /// The banner source of this build.
    public static var current: MessageBannerSource {
        source(on: currentPlatform)
    }
}

/// MATRIX-284: how the Notification Service Extension shows a push, from the
/// client gate (`NotificationDecision`) and the SDK's `isNoisy`.
///
/// The extension cannot drop a push: that needs the
/// `com.apple.developer.usernotifications.filtering` entitlement, which this
/// app does not have. A push that the gate suppresses therefore goes to the
/// Notification Center list only, at the passive interruption level: no
/// banner, no sound, and the screen does not light up.
public enum PushPresentation: Equatable, Sendable {
    /// A communication notification banner, with or without the sound.
    case banner(playsSound: Bool)
    /// The Notification Center list only (passive, no sound, no picture).
    case listOnly(NotificationDecision.SuppressReason)

    /// - Parameters:
    ///   - decision: the gate's decision for the push's room.
    ///   - isNoisy: `NotificationItem.isNoisy`, or nil when it is not known.
    public static func presentation(decision: NotificationDecision, isNoisy: Bool?) -> PushPresentation {
        switch decision {
        case let .post(playsSound):
            .banner(playsSound: playsSound && (isNoisy ?? true))
        case let .suppress(reason):
            .listOnly(reason)
        }
    }
}

/// MATRIX-284: the time that the Notification Service Extension gives the
/// avatar downloads of a push.
///
/// iOS gives the extension about 30 seconds, and the event lookup uses part
/// of it. The avatars get at most `maximum`, and never time after
/// `deadline` (counted from the push's arrival). With less than `minimum`
/// left, the push shows without pictures. An avatar that is not loaded in
/// time is left out: the banner shows without it.
public enum PushAvatarBudget {
    /// The longest wait for the avatars.
    public static let maximum: Duration = .seconds(3)
    /// The time after the push's arrival when the extension must deliver.
    /// iOS calls `serviceExtensionTimeWillExpire` at about 30 seconds.
    public static let deadline: Duration = .seconds(25)
    /// Less time than this is not worth a download.
    public static let minimum: Duration = .milliseconds(250)
    /// The largest picture that the extension keeps. The extension has a
    /// small memory limit (about 24 MB), and a 192 pixel thumbnail is far
    /// smaller than this.
    public static let maximumBytes = 512 * 1024

    /// The avatar timeout, or nil when no time is left for a download.
    ///
    /// - Parameter elapsed: the time since the push arrived.
    public static func timeout(elapsed: Duration) -> Duration? {
        let left = deadline - elapsed
        guard left >= minimum else { return nil }
        return min(maximum, left)
    }
}

/// MATRIX-284: the chats that the iOS app shows on screen. Two scenes can
/// show the same chat, so each chat has a count.
public struct OpenChats: Equatable, Sendable {
    private var counts: [ChatSelection: Int] = [:]

    public init() {}

    /// The chats on screen.
    public var chats: Set<ChatSelection> {
        Set(counts.keys)
    }

    /// A screen of `chat` appeared.
    public mutating func opened(_ chat: ChatSelection) {
        counts[chat, default: 0] += 1
    }

    /// A screen of `chat` disappeared.
    public mutating func closed(_ chat: ChatSelection) {
        guard let count = counts[chat] else { return }
        counts[chat] = count > 1 ? count - 1 : nil
    }
}
