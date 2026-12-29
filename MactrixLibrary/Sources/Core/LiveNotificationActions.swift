import Foundation
import Models
import OSLog

/// The live layer of the notification actions (MATRIX-221). Each action
/// uses the SDK client and the account's models, not a view or a window,
/// so it works while Mactrix is in the background.
///
/// - Reply: `MatrixClient.sendText(_:toRoom:threadRoot:)`, the broadcast's
///   text path: the composer's `messageEventContentFromMarkdown(md:)` and
///   `Timeline.send(msg:)` on a send-only timeline. A reply in a thread
///   goes out through a timeline with the focus on that thread.
/// - Mark as Read: `MatrixClient.markAsRead(roomIds:)`, the chat list's Mark
///   as Read: a main-thread receipt on the latest main-timeline event, and
///   the marked-unread flag cleared (MATRIX-326). Then a receipt on the
///   notified event (`MatrixClient.markNotifiedEventAsRead(_:inRoom:threadRoot:)`):
///   a threaded one for a message in a thread (Mac and iOS), and on iOS a
///   main one for an event that a timeline of the room does not have
///   (MATRIX-255).
/// - Remind in 1 Hour: `InboxStateModel.remind(roomIds:at:)` (MATRIX-207).
@MainActor
final class LiveNotificationActions: NotificationActionPerformer {
    private weak var client: MatrixClient?

    init(client: MatrixClient) {
        self.client = client
    }

    /// MATRIX-255: whether a reply waits until the send queue sent it. iOS
    /// can suspend the app when the action returns, also in a background
    /// launch, so the iOS reply waits. The Mac reply returns when the queue
    /// has it.
    #if os(macOS)
        private static let waitsUntilSent = false
    #else
        private static let waitsUntilSent = true
    #endif

    /// The reply reaches the send queue, or a notification says that it
    /// did not. A failure after that shows on the local echo in the chat.
    ///
    /// MATRIX-255: on iOS the reply waits until the queue sent it. A failed
    /// send also posts "Reply not sent". When the background time ends
    /// first (the task is cancelled), the reply stays in the send queue,
    /// which sends it in the next run of the app, and nothing posts.
    func sendReply(_ text: String, toRoom roomId: String, threadRoot: String?) async {
        guard let client else {
            // MATRIX-255: the session ended; the typed text is not lost.
            await MatrixNotifications.postReplyNotSent(text, roomId: roomId)
            return
        }
        do {
            try await client.sendText(text, toRoom: roomId, threadRoot: threadRoot, waitsUntilSent: Self.waitsUntilSent)
            let result = Self.waitsUntilSent ? "sent" : "queued"
            Logger.notification.info("notification reply \(result, privacy: .public) for \(roomId) in thread \(threadRoot ?? "<none>")")
        } catch is CancellationError {
            Logger.notification.error("notification reply to \(roomId): the background time ended; the reply stays in the send queue")
        } catch {
            Logger.notification.error("notification reply to \(roomId) not sent: \(String(describing: error), privacy: .public)")
            await client.notifications.postLocalNotification(title: "Reply not sent", body: text, roomId: roomId)
        }
    }

    func markAsRead(roomIds: [String]) async {
        await client?.markAsRead(roomIds: roomIds, source: .notification)
    }

    /// MATRIX-255, MATRIX-326: the receipt on the notified event, after
    /// `markAsRead(roomIds:)`.
    func markNotifiedEventAsRead(_ eventId: String, inRoom roomId: String, threadRoot: String?) async {
        await client?.markNotifiedEventAsRead(eventId, inRoom: roomId, threadRoot: threadRoot)
    }

    /// A notification says why when the reminder is not set (MATRIX-306).
    func remind(roomIds: [String], at date: Date) async {
        guard let client, let roomId = roomIds.first,
              let note = await client.inbox?.perform(.remind(at: date), roomIds: roomIds, name: "this chat"),
              note.isFailure
        else { return }
        Logger.notification.error("no reminder for \(roomIds): \(note.message, privacy: .public)")
        await client.notifications.postLocalNotification(title: "Reminder not set", body: note.message, roomId: roomId)
    }

    func removeDeliveredNotifications(roomIds: [String]) async {
        await client?.notifications.removeDeliveredMessageNotifications(roomIds: roomIds)
    }
}
