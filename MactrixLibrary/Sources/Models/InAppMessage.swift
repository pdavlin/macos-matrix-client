import Foundation

/// A message that the iOS app shows in its own banner while the app is open
/// (MATRIX-298), in place of the system's banner.
public struct InAppMessage: Equatable, Identifiable, Sendable {
    public let id: UUID
    /// The message: a tap opens its chat, and its thread (MATRIX-287).
    public let target: NotificationTarget
    /// The chat's row, for its name and its avatar: the room, or the merged
    /// chat that holds the room.
    public let chat: ChatListRowModel
    /// The sender, or nil when the chat's name already says it.
    public let sender: String?
    /// The text of the message, as the push has it.
    public let text: String

    /// - Parameters:
    ///   - sender: the push's subtitle: the sender of a message in a group,
    ///     else empty (`NotificationDisplay`).
    ///   - text: the push's body.
    public init(id: UUID = UUID(), target: NotificationTarget, chat: ChatListRowModel, sender: String, text: String) {
        self.id = id
        self.target = target
        self.chat = chat
        let isChatName = sender.compare(chat.title, options: .caseInsensitive) == .orderedSame
        self.sender = sender.isEmpty || isChatName ? nil : sender
        self.text = text
    }

    /// What VoiceOver reads: "Design Team, Ada: Lunch?".
    public var spokenText: String {
        sender.map { "\(chat.title), \($0): \(text)" } ?? "\(chat.title): \(text)"
    }
}

/// Where the in-app banner draws (MATRIX-298).
public enum InAppMessagePlace: Equatable, Sendable {
    /// A screen of the rule.
    case screen(ForegroundScreen)
    /// The full-screen media viewer. It keeps the rule of the chat or the
    /// thread under it.
    case mediaViewer
    /// The iPhone drawer over the chat list.
    case drawer
    /// The empty side of the iPad split view, with no chat open. It is the
    /// place when the sidebar is hidden, and keeps the chat list's rule.
    case emptyDetail
}

/// The swipe that takes the in-app banner away (MATRIX-298).
public enum InAppMessageSwipe {
    /// How far up the finger must go, in points.
    static let distance: CGFloat = 24
    /// How far up a flick must be on its way to go, in points.
    static let predictedDistance: CGFloat = 80

    /// Whether a drag that ends at `translation` takes the banner away.
    /// Up is negative.
    public static func dismisses(translation: CGFloat, predictedEnd: CGFloat) -> Bool {
        translation <= -distance || (translation < 0 && predictedEnd <= -predictedDistance)
    }

    /// How far the banner moves with the finger: up with it, down not at
    /// all.
    public static func offset(translation: CGFloat) -> CGFloat {
        min(translation, 0)
    }
}
