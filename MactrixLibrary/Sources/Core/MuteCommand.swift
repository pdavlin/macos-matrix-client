/// The key window's Mute command, for the File menu (MATRIX-272).
///
/// Built the same way as `InboxCommand` (MATRIX-235): SwiftUI keeps a
/// focused value while each new value is equal to it, and the menu item
/// runs the value it kept. So the command holds the window only, and reads
/// the window's chat when it runs (`target`). Two commands are equal when
/// they have the same title and state in the same window.
public struct MuteCommand: Equatable {
    /// The chat the command acts on.
    public struct Target: Equatable, Sendable {
        /// The chat's rooms: one room, or the members of a merged chat.
        public let roomIds: [String]
        /// The chat is muted: every room has the `.mute` notification mode.
        public let isMuted: Bool
        /// The chat is in Low Priority: every room has the low priority tag
        /// (MATRIX-273).
        public let isLowPriority: Bool

        public init(roomIds: [String], isMuted: Bool, isLowPriority: Bool = false) {
            self.roomIds = roomIds
            self.isMuted = isMuted
            self.isLowPriority = isLowPriority
        }

        /// MATRIX-273: a Low Priority chat is always muted, so Unmute is
        /// off. Mute stays on.
        public var isUnmuteBlocked: Bool {
            isMuted && isLowPriority
        }
    }

    /// The selected chat is muted: the item reads "Unmute Chat".
    public let isMuted: Bool
    /// The item reads "Unmute Chat" and is off, because the chat is in Low
    /// Priority (MATRIX-273).
    public let isUnmuteBlocked: Bool
    private let windowState: WindowState
    private let target: @MainActor (WindowState) -> Target?
    private let perform: @MainActor (Target, WindowState) -> Void

    /// Nil when the window has no chat to act on.
    ///
    /// - Parameters:
    ///   - windowState: the window.
    ///   - target: the chat the command acts on in a window, or nil. It is
    ///     read now for the title, and again each time the command runs.
    ///   - perform: mutes or unmutes a chat in the window.
    @MainActor
    public init?(
        windowState: WindowState,
        target: @escaping @MainActor (WindowState) -> Target?,
        perform: @escaping @MainActor (Target, WindowState) -> Void
    ) {
        guard let current = target(windowState) else { return nil }
        self.isMuted = current.isMuted
        self.isUnmuteBlocked = current.isUnmuteBlocked
        self.windowState = windowState
        self.target = target
        self.perform = perform
    }

    /// Mutes or unmutes the chat the window selects now. Does nothing when
    /// the window has no chat to act on, or when the chat is a muted Low
    /// Priority chat.
    @MainActor
    public func toggle() {
        guard let current = target(windowState), !current.isUnmuteBlocked else { return }
        perform(current, windowState)
    }

    public static func == (lhs: MuteCommand, rhs: MuteCommand) -> Bool {
        lhs.isMuted == rhs.isMuted && lhs.isUnmuteBlocked == rhs.isUnmuteBlocked && lhs.windowState === rhs.windowState
    }
}
