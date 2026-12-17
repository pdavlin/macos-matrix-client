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
        let isLong = UIAccessibility.isVoiceOverRunning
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

/// The messages under the list: the note with Undo over the sync line, which
/// also shows a failure.
struct RoomListMessages: View {
    let runner: RoomListActionRunner
    let service: RoomListChatService
    let sync: RoomListSync?

    var body: some View {
        VStack(spacing: 0) {
            if let note = runner.undoNote {
                RoomListUndoNote(message: note.notice.message) {
                    Task { await runner.undo(service: service) }
                }
                .transition(.opacity)
            }
            if let sync {
                RoomListSyncLine(sync: sync, actionFailure: runner.failure?.notice.message)
            }
        }
        .animation(.easeOut(duration: 0.2), value: runner.undoNote?.notice.id)
    }
}

/// The note after Archive or Snooze, with Undo (MATRIX-306): the Mac's
/// `InboxNoticeToast`, with text that scales.
///
/// It is on a material, not on glass: the list scrolls under it (CLAUDE.md
/// hard rule 2).
struct RoomListUndoNote: View {
    let message: String
    let undo: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    private static let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Text(message)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button("Undo", action: undo)
                .fontWeight(.semibold)
                // The touch area, with the same height for the note.
                .padding(12)
                .contentShape(.rect)
                .padding(-12)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("undoButton")
        }
        .font(.subheadline)
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(.regularMaterial, in: Self.shape)
        .overlay(Self.shape.strokeBorder(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("undoNote")
    }
}
