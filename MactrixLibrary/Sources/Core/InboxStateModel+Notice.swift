import Foundation
import Models

// MATRIX-306: the inbox actions with the note that tells their end. The Mac's
// chat list, ⌘K, and File menu and the phone's chat list call these.

public extension InboxStateModel {
    /// Runs an item of a chat's inbox menu.
    ///
    /// - Parameters:
    ///   - roomIds: the chat's rooms.
    ///   - name: the chat's name, for the note.
    /// - Returns: the note to show when the server answered. Nil when the
    ///   action needs none. "Custom…" only returns why the states cannot
    ///   change: the caller shows the time sheet.
    func perform(_ action: InboxMenuAction, roomIds: [String], name: String) async -> InboxNotice? {
        guard !roomIds.isEmpty else { return nil }
        let previous = states(of: roomIds)
        return await finish(action.words(chat: name), with: note(of: action, name: name, undoStates: previous)) {
            switch action {
            case .archive: self.archive(roomIds: roomIds)
            case .unarchive: self.unarchive(roomIds: roomIds)
            case let .snooze(until): self.snooze(roomIds: roomIds, until: until)
            case .unsnooze: self.unsnooze(roomIds: roomIds)
            case let .remind(at): self.remind(roomIds: roomIds, at: at)
            case .cancelReminder: self.cancelReminder(roomIds: roomIds)
            case .pickDate: nil
            }
        }
    }

    private func note(of action: InboxMenuAction, name: String, undoStates: [String: InboxRoomState]) -> InboxNotice? {
        switch action {
        case .archive: .archived(name, undoStates: undoStates)
        case let .snooze(until): .snoozed(name, until: InboxTimeText.when(until, now: .now), undoStates: undoStates)
        case let .remind(at): .reminderSet(name, at: InboxTimeText.when(at, now: .now), undoStates: undoStates)
        case .unarchive, .unsnooze, .cancelReminder, .pickDate: nil
        }
    }

    /// Archives the read chats of the list in one write (MATRIX-222).
    ///
    /// - Parameter count: the number of chats, for the note.
    func archiveRead(roomIds: [String], count: Int) async -> InboxNotice? {
        let previous = states(of: roomIds)
        return await finish("archive the read chats", with: .archivedAll(count: count, undoStates: previous)) {
            self.archive(roomIds: roomIds)
        }
    }

    /// The states of `roomIds` and their merged-chat siblings now, for an
    /// undo (`restore(_:)`). An archive that a message or a due reminder
    /// ended on the screen is the Inbox. A snooze that ended stays, and the
    /// Mac still notifies for it.
    func states(of roomIds: some Sequence<String>) -> [String: InboxRoomState] {
        let ids = InboxStateDocument.chatRoomIds(for: roomIds, merges: merges)
        let states = expected
        return Dictionary(uniqueKeysWithValues: ids.map { roomId in
            var state = states.state(of: roomId)
            if document.placement(of: roomId) == .inbox {
                state.archivedAt = nil
            }
            return (roomId, state)
        })
    }

    /// Puts back what an action replaced (the Undo of a toast).
    @discardableResult
    func restore(_ undo: InboxUndo) -> Task<Bool, Never> {
        mutate { $0.restore(undo) }
    }

    /// Puts back what the action of a note changed.
    ///
    /// - Returns: the note to show when that did not work.
    func undo(_ undo: InboxUndo) async -> InboxNotice? {
        await finish("undo the change") { self.restore(undo) }
    }

    /// The note for writes that are off, with the reason. Nil: this build can
    /// write the states.
    func refusal(to action: String) -> InboxNotice? {
        problem.map { .failed(action, because: $0.reason(on: device)) }
    }

    /// - Parameters:
    ///   - action: the words after "Could not".
    ///   - note: the note when the action worked.
    private func finish(
        _ action: String,
        with note: InboxNotice? = nil,
        _ write: () -> Task<Bool, Never>?
    ) async -> InboxNotice? {
        if let refusal = refusal(to: action) { return refusal }
        guard let write = write() else { return nil }
        if await write.value { return note }
        // The write reads the events again, and can find the problem then.
        return refusal(to: action) ?? .failed(action)
    }
}
