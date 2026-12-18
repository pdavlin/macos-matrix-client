import Models
import SwiftUI

/// Runs the list's actions, and holds what the list tells about them
/// (MATRIX-305): a light haptic when the chat changed, and the error haptic
/// and a message when it did not. With no network an action fails at once. A
/// merged chat with one failed member shows the message too: the chat did
/// not change as the user asked.
///
/// MATRIX-306: the note with Undo after Archive and Snooze. It has its own
/// place: the message of another chat that failed stays.
@MainActor @Observable
final class RoomListActionRunner {
    /// The end of one action. Each end is a new value, also for the same
    /// action.
    struct Outcome: Equatable {
        let number: Int
        let hasFailed: Bool
    }

    /// A note about one chat. It goes after some seconds.
    struct Message: Equatable {
        let notice: InboxNotice
        let roomIDs: Set<String>
    }

    private(set) var outcome: Outcome?
    /// The newest failure. It also goes when an action on the same chat
    /// works.
    private(set) var failure: Message?
    /// The newest note with Undo. It also goes when the chat's inbox state
    /// changes again.
    private(set) var undoNote: Message?

    /// Waits while a message shows.
    private let wait: @MainActor () async -> Void
    @ObservationIgnored private(set) var failureTask: Task<Void, Never>?
    @ObservationIgnored private(set) var undoTask: Task<Void, Never>?

    /// The default wait is the Mac's, and longer with VoiceOver.
    init(wait: @escaping @MainActor () async -> Void = {
        let isLong = unsafe UIAccessibility.isVoiceOverRunning
        try? await Task.sleep(for: isLong ? InAppMessageTiming.duration(voiceOver: true) : InboxNotice.duration)
    }) {
        self.wait = wait
    }

    /// - Parameter name: the chat's name, for the message.
    func perform(_ request: RoomListActionRequest, chat name: String, service: RoomListChatService) async {
        let notice = await service.perform(request, name)
        if case .inbox = request.action, notice?.isFailure != true {
            removeUndoNote(of: request.roomIDs)
        }
        end(notice, roomIDs: Set(request.roomIDs))
    }

    /// Marks the chats of a rail entry as read (MATRIX-321).
    func markAsRead(_ group: ChatListUnreadGroup, with markAsRead: @MainActor (ChatListUnreadGroup) async -> InboxNotice?) async {
        await end(markAsRead(group), roomIDs: Set(group.roomIds))
    }

    /// The Undo button of the note.
    func undo(service: RoomListChatService) async {
        guard let message = undoNote, let undo = message.notice.undo else { return }
        removeUndoNote(of: message.roomIDs)
        await end(service.undo(undo), roomIDs: message.roomIDs)
    }

    private func end(_ notice: InboxNotice?, roomIDs: Set<String>) {
        let hasFailed = notice?.isFailure == true
        outcome = Outcome(number: (outcome?.number ?? 0) + 1, hasFailed: hasFailed)
        if hasFailed || failure?.roomIDs.isDisjoint(with: roomIDs) == false {
            failureTask?.cancel()
            failure = nil
        }
        guard let notice else { return }
        AccessibilityNotification.Announcement(notice.message).post()
        let message = Message(notice: notice, roomIDs: roomIDs)
        if hasFailed {
            failure = message
            failureTask = Task {
                await wait()
                if !Task.isCancelled { failure = nil }
            }
        } else {
            undoTask?.cancel()
            undoNote = message
            undoTask = Task {
                await wait()
                if !Task.isCancelled { undoNote = nil }
            }
        }
    }

    private func removeUndoNote(of roomIDs: some Sequence<String>) {
        guard undoNote?.roomIDs.isDisjoint(with: roomIDs) == false else { return }
        undoTask?.cancel()
        undoNote = nil
    }
}
