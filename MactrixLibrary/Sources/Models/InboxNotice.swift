import Foundation

/// The short note a window shows after an inbox action, with its Undo
/// (MATRIX-206): "Archived Alice · Undo". When the action failed, the note
/// says so and has no Undo (MATRIX-306).
public struct InboxNotice: Identifiable, Equatable, Sendable {
    /// How long the note stays.
    public static let duration: Duration = .seconds(6)

    /// New for each action, so a second action restarts the timer.
    public let id: UUID
    /// The note's text.
    public var message: String
    /// What Undo writes back. Nil: the action changed nothing.
    public var undo: InboxUndo?

    /// The action did not work.
    public var isFailure: Bool {
        undo == nil
    }

    public init(id: UUID = UUID(), message: String, undo: InboxUndo?) {
        self.id = id
        self.message = message
        self.undo = undo
    }

    /// The note after archiving the chat named `chatName`.
    public static func archived(_ chatName: String, undoStates: [String: InboxRoomState]) -> InboxNotice {
        InboxNotice(message: "Archived \(chatName)", undo: InboxUndo(part: .placement, states: undoStates))
    }

    /// The note when the action did not work (MATRIX-306): "Could not archive
    /// Alice".
    ///
    /// - Parameters:
    ///   - action: the words after "Could not".
    ///   - reason: the sentences after that, when the app knows the cause
    ///     (`DeviceEventProblem.reason(on:)`).
    public static func failed(_ action: String, because reason: String? = nil) -> InboxNotice {
        InboxNotice(message: (["Could not \(action)"] + [reason].compactMap(\.self)).joined(separator: ". "), undo: nil)
    }

    /// The note after snoozing a chat (MATRIX-207). `when` is
    /// `InboxTimeText.when(_:now:)`.
    public static func snoozed(_ chatName: String, until when: String, undoStates: [String: InboxRoomState]) -> InboxNotice {
        InboxNotice(message: "Snoozed \(chatName) until \(when)", undo: InboxUndo(part: .placement, states: undoStates))
    }

    /// The note after setting a reminder (MATRIX-207).
    public static func reminderSet(_ chatName: String, at when: String, undoStates: [String: InboxRoomState]) -> InboxNotice {
        InboxNotice(message: "Reminder for \(chatName) at \(when)", undo: InboxUndo(part: .reminder, states: undoStates))
    }
}

/// The part of the inbox states that an action changed, as it was before.
public struct InboxUndo: Equatable, Sendable {
    public var part: InboxRegister
    /// The states from before the action, by room ID.
    public var states: [String: InboxRoomState]

    public init(part: InboxRegister, states: [String: InboxRoomState]) {
        self.part = part
        self.states = states
    }
}

/// Which time a date picker or a time menu sets (MATRIX-207).
public enum InboxTimeKind: String, Sendable, Hashable {
    case snooze
    case remind
}

/// One item of a chat's inbox menu (MATRIX-206, MATRIX-207): the row
/// menus and ⌘K share the menu and send these.
public enum InboxMenuAction: Equatable, Sendable {
    case archive
    case unarchive
    case snooze(until: Date)
    case unsnooze
    case remind(at: Date)
    case cancelReminder
    /// "Custom…": opens the time sheet.
    case pickDate(InboxTimeKind)

    /// The words after "Could not" (`InboxNotice.failed(_:because:)`).
    public func words(chat name: String) -> String {
        switch self {
        case .archive: "archive \(name)"
        case .unarchive: "unarchive \(name)"
        case .snooze, .pickDate(.snooze): "snooze \(name)"
        case .unsnooze: "end the snooze of \(name)"
        case .remind, .pickDate(.remind): "set a reminder for \(name)"
        case .cancelReminder: "cancel the reminder for \(name)"
        }
    }
}

/// The date picker for a chosen snooze end or reminder (MATRIX-207).
public struct InboxDatePickerRequest: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public var kind: InboxTimeKind
    public var roomIds: [String]
    public var chatName: String

    public init(kind: InboxTimeKind, roomIds: [String], chatName: String) {
        self.kind = kind
        self.roomIds = roomIds
        self.chatName = chatName
    }
}
