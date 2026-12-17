#if os(macOS)
    import AppKit
#endif
import Foundation
import MatrixRustSDK
import Models
import Observation
import OSLog

// MATRIX-207: the due times of Snooze and Remind me later. One timer waits
// for the next snooze end or reminder (`InboxStateDocument.nextDueDate`).
// It is armed again when the inbox states change and when the Mac wakes
// from sleep. The first arm resolves every item that came due while the app
// was closed.
//
// MATRIX-313: a timer that fires late (the Mac slept, or was busy) does not
// act on old data: the user can have changed the chat on the phone before the
// due time. The room list starts the timer again after each sync answer, at
// least every 30 seconds while sync runs, and the due time is handled when
// the answer is new enough (`syncedThrough`).

/// The time for the due timers.
struct DueClock {
    var now: @MainActor () -> Date = { .now }
    /// The wait of the due timer. It ends early when the timer is canceled.
    var sleep: @MainActor (_ seconds: TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }
    /// For the tests: gets each due timer with its due time. A timer that
    /// another one replaced can still be in `resolveDue`, and `dueTimer` does
    /// not have it.
    var timerDidStart: @MainActor (_ timer: Task<Void, Never>, _ due: Date) -> Void = { _, _ in }
}

public extension InboxStateModel {
    /// Starts the due timer.
    ///
    /// - Parameter notify: posts a local notification: a title, a body, and
    ///   the room a click opens.
    func startDueTimer(notify: @escaping @MainActor (_ title: String, _ body: String, _ roomId: String) -> Void) {
        dueNotify = notify
        #if os(macOS)
            if wakeObserver == nil {
                wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                    forName: NSWorkspace.didWakeNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.armDueTimer()
                    }
                }
            }
        #endif
        armDueTimer()
    }

    /// Stops the due timer (sign-out).
    func stopDueTimer() {
        dueGeneration += 1
        dueTimer?.cancel()
        dueTimer = nil
        dueNotify = nil
        #if os(macOS)
            if let wakeObserver {
                NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            }
        #endif
        wakeObserver = nil
    }
}

extension InboxStateModel {
    /// A timer that fires this many seconds after its due time is late.
    private static let lateAfter: TimeInterval = 5

    /// `refresh()` after a sync answer.
    ///
    /// - Parameter requestedAt: when the request of the answer started
    ///   (`SyncRequestTime`). It counts only when the read is good.
    func refresh(requestedAt: Date?) async {
        guard await read() else { return }
        syncedThrough.note(requestedAt: requestedAt, now: dueClock.now())
        await checkActivity()
    }

    /// MATRIX-306: on the iPhone and the iPad a chat shows again when its
    /// snooze ends or its reminder is due, with no write. `resolveDue` does
    /// the rest on the Mac: the write, the unread mark, and the notification.
    func armShownTimer() {
        guard device != .mac, document.nextDueDate != shownDueDate else { return }
        dueTimer?.cancel()
        shownDueDate = document.nextDueDate
        dueTimer = shownDueDate.map { next in
            Task { [weak self, dueClock] in
                try? await Task.sleep(for: .seconds(max(0, next.timeIntervalSince(dueClock.now()))))
                guard !Task.isCancelled, let self else { return }
                shownDueDate = nil
                publish()
            }
        }
    }

    /// Arms the timer for the next due time. Reads the document inside
    /// Observation tracking, so a change arms it again.
    ///
    /// The cancel ends only the wait. A run of `resolveDue` that started goes
    /// on to its notifications.
    func armDueTimer() {
        guard dueNotify != nil else { return }
        dueGeneration += 1
        let generation = dueGeneration
        dueTimer?.cancel()
        let next = withObservationTracking {
            document.nextDueDate
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, generation == self.dueGeneration else { return }
                self.armDueTimer()
            }
        }
        guard let next else {
            dueTimer = nil
            return
        }
        let timer = Task { [weak self, dueClock] in
            let delay = next.timeIntervalSince(dueClock.now())
            if delay > 0 {
                await dueClock.sleep(delay)
            }
            guard !Task.isCancelled, let self else { return }
            var now = dueClock.now()
            if now.timeIntervalSince(next) > Self.lateAfter {
                guard let synced = syncedThrough.date(at: now), next <= synced else {
                    Logger.inbox.info("due: late, waits for a newer sync answer")
                    return
                }
                now = synced
            }
            await resolveDue(now: now)
        }
        dueTimer = timer
        dueClock.timerDidStart(timer, next)
    }

    /// Fires what came due at `now`.
    ///
    /// 1. The activity rule runs first on the due chats: a reply that came
    ///    while the app was closed drops a reminder, and a message from
    ///    another person ends a snooze early.
    /// 2. The still-due fields are cleared in one write.
    /// 3. Each chat that this write changed is marked unread through the SDK
    ///    (`Room.setUnreadFlag`) and gets one local notification. The write
    ///    starts from the newest states, so a chat that another run or
    ///    another device changed first gets none (MATRIX-313). After a write
    ///    that failed, a chat that is no longer due gets one too.
    func resolveDue(now: Date) async {
        guard problem == nil else { return }
        let candidates = document.dueChats(at: now, merges: merges)
        guard !candidates.isEmpty else { return }
        await checkActivity(roomIds: candidates.flatMap(\.roomIds))

        let merges = merges
        let due = Set(document.dueChats(at: now, merges: merges).map(\.id))
        guard !due.isEmpty else { return }
        var resolved: [InboxDueChat] = []
        let isWritten = await mutate(kind: .automatic) { document in
            resolved = document.dueChats(at: now, merges: merges).filter { due.contains($0.id) }
            document.resolve(resolved, at: now)
        }.value
        // The server can have a write that failed here, for example after a
        // time-out. When sync brought it back, no later run sees the chat as
        // due. A lost reminder is worse than a false note.
        let stillDue = isWritten ? [] : Set(document.dueChats(at: now, merges: merges).map(\.id))
        for chat in resolved where !stillDue.contains(chat.id) {
            await markUnread(roomIds: chat.roomIds)
            let message = chat.notification(chatName: chat.mergedChatName ?? roomName(chat.defaultRoomId))
            Logger.inbox.info("due: \(chat.reminderFired ? "reminder" : "snooze end", privacy: .public) for \(chat.id, privacy: .public)")
            dueNotify?(message.title, message.body, chat.defaultRoomId)
        }
    }

    /// Sets the SDK's marked-unread flag on each room. A failure is logged
    /// and the other rooms still change.
    private func markUnread(roomIds: [String]) async {
        for roomId in roomIds {
            do {
                guard let room = try sdkClient.getRoom(roomId: roomId) else { continue }
                try await room.setUnreadFlag(newValue: true)
            } catch {
                Logger.inbox.error("failed to mark \(roomId, privacy: .public) unread: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// The room's display name, or "a chat" when the client does not know it.
    private func roomName(_ roomId: String) -> String {
        ((try? sdkClient.getRoom(roomId: roomId)) ?? nil)?.displayName() ?? "a chat"
    }
}
