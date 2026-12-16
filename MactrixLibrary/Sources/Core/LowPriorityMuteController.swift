import Foundation
import MatrixRustSDK
import Models
import Observation
import OSLog

/// Keeps the server mute of Low Priority rooms (MATRIX-273).
///
/// A push rule cannot read the `m.lowpriority` tag, so the client gate
/// (`NotificationDecision`) alone cannot stop a push. A Low Priority room
/// therefore also gets the `.mute` notification mode, and
/// `LowPriorityMuteRecord` keeps the mode it had before, so the room gets
/// that mode back when it leaves Low Priority. The rule for one room is
/// `LowPriorityMuteRule`.
///
/// One serial owner: every job (the Move to Low Priority action and each
/// reconcile pass) runs after the job before it, on the main actor. So the
/// record's read-modify-write never overlaps, a room is never reconciled
/// twice at once, and the reconcile never runs in the middle of the action.
///
/// The reconcile runs on the Mac only (`startReconciling(_:)`), because
/// another client can set or remove the tag. MATRIX-305: the record has two
/// writers. Favorite on iOS takes a chat out of Low Priority and removes its
/// entry. The record is one account data event, so a write from an old copy
/// can remove an entry of the other device. To make that rare, iOS writes
/// only while sync runs (`canWrite`), and each write starts from the newest
/// local record. MATRIX-306 merges the two writers.
///
/// The reconcile watches the Dock badge tracker
/// (`UnreadChatsTracker`), which already holds each room's tag and mute, and
/// checks a room when either value changes. Its own writes change the mute,
/// so they come back as changes; the rule is a fixed point for them, so they
/// cause no further write.
@MainActor
public final class LowPriorityMuteController {
    private struct SeenState: Equatable {
        let isLowPriority: Bool
        let isMuted: Bool
    }

    /// The room stays as it is until sync runs again.
    struct SyncDoesNotRun: Error {}

    private let client: ClientProtocol
    /// Whether the record can be written now. Always on the Mac; on iOS,
    /// while sync runs.
    private let canWrite: @MainActor () -> Bool
    /// Holds a written record until the local store returns it.
    private var echoGate = AccountDataEchoGate<LowPriorityMuteRecord>()
    private var queue: Task<[String], Never>?
    private weak var tracker: UnreadChatsTracker?
    private var watchGeneration = 0
    /// The tag and mute of each room when the reconcile last looked at it.
    private var seen: [String: SeenState] = [:]
    private var didReconcileAll = false

    init(client: ClientProtocol, canWrite: @escaping @MainActor () -> Bool = { true }) {
        self.client = client
        self.canWrite = canWrite
    }

    // MARK: Move to Low Priority

    /// Sets or removes the low priority tag on rooms, then mutes them or
    /// gives them back their earlier mode. Rooms the client does not know
    /// are skipped. A failure is logged and the other rooms still change.
    ///
    /// - Returns: The queued job, with the rooms that failed: the tag, the
    ///   mode, or the record is not as asked.
    @discardableResult
    public func setLowPriority(_ isLowPriority: Bool, roomIds: [String]) -> Task<[String], Never> {
        enqueue(roomIds: roomIds) { controller in
            var failed: [String] = []
            for roomId in roomIds where await !controller.applyLowPriority(isLowPriority, roomId: roomId) {
                failed.append(roomId)
            }
            return failed
        }
    }

    /// Whether the record has an entry for the room: Low Priority muted it.
    /// A room out of Low Priority keeps its entry when the change of its mode
    /// failed. `setLowPriority(false, roomIds:)` then completes it.
    public func hasEntry(roomId: String) async throws -> Bool {
        try await currentRecord().rooms[roomId] != nil
    }

    /// False when a step failed.
    private func applyLowPriority(_ isLowPriority: Bool, roomId: String) async -> Bool {
        do {
            guard let room = try client.getRoom(roomId: roomId) else { return true }
            guard canWrite() else { throw SyncDoesNotRun() }
            Logger.notification.info("low priority=\(isLowPriority, privacy: .public) for \(roomId, privacy: .public)")
            try await room.setIsLowPriority(isLowPriority: isLowPriority, tagOrder: nil)
            try await reconcile(room: room, isLowPriority: isLowPriority)
            return true
        } catch {
            let reason = String(describing: error)
            Logger.notification.error(
                "failed to set low priority=\(isLowPriority, privacy: .public) on \(roomId, privacy: .public): \(reason, privacy: .public)"
            )
            return false
        }
    }

    // MARK: Reconcile

    /// Starts the reconcile: every room the tracker lists is checked once,
    /// then again each time its tag or mute changes. Mac only.
    public func startReconciling(_ tracker: UnreadChatsTracker) {
        self.tracker = tracker
        seen = [:]
        watch()
    }

    /// Checks every listed room again, once, for the room list's first
    /// catch-up after launch. Later calls (the room list can reach
    /// `running` again) and calls before `startReconciling(_:)` do nothing.
    public func reconcileAll() {
        guard tracker != nil, !didReconcileAll else { return }
        didReconcileAll = true
        seen = [:]
        watch()
    }

    private func watch() {
        guard let tracker else { return }
        watchGeneration += 1
        let generation = watchGeneration
        let chats = withObservationTracking {
            tracker.chats
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, generation == self.watchGeneration else { return }
                self.watch()
            }
        }
        var changed: [String: SeenState] = [:]
        for (roomId, chat) in chats {
            let state = SeenState(isLowPriority: chat.isLowPriority, isMuted: chat.isMuted)
            guard seen[roomId] != state else { continue }
            seen[roomId] = state
            changed[roomId] = state
        }
        seen = seen.filter { chats[$0.key] != nil }
        guard !changed.isEmpty else { return }
        enqueue {
            await $0.reconcile(changed)
            return []
        }
    }

    private func reconcile(_ states: [String: SeenState]) async {
        let record: LowPriorityMuteRecord
        do {
            record = try await currentRecord()
        } catch {
            Logger.notification.error("low priority mute: record read failed: \(String(describing: error), privacy: .public)")
            return
        }
        let candidates = states.filter { roomId, state in
            LowPriorityMuteRule.needsCheck(
                isLowPriority: state.isLowPriority,
                isMuted: state.isMuted,
                hasEntry: record.rooms[roomId] != nil
            )
        }
        for roomId in candidates.keys.sorted() {
            do {
                guard let room = try client.getRoom(roomId: roomId) else { continue }
                // The job can run after newer room info: take the tag as it
                // is now.
                let isLowPriority = try await room.roomInfo().isLowPriority
                try await reconcile(room: room, isLowPriority: isLowPriority)
            } catch {
                let reason = String(describing: error)
                Logger.notification.error(
                    "low priority mute: reconcile failed for \(roomId, privacy: .public): \(reason, privacy: .public)"
                )
            }
        }
    }

    /// Applies `LowPriorityMuteRule` to one room. Runs inside a job.
    ///
    /// Entering: the record entry is written first, then the mute. A failed
    /// record write leaves the room unmuted for the next check, never muted
    /// without its entry (which would read as the user's own mute).
    /// Leaving: the earlier mode first, then the entry goes. A failed entry
    /// removal is cleaned up by the next check (`.forget`).
    private func reconcile(room: MatrixRustSDK.Room, isLowPriority: Bool) async throws {
        let roomId = room.id()
        let settings = await client.getNotificationSettings()
        let mode = try await settings.getUserDefinedRoomNotificationMode(roomId: roomId).map(LowPriorityMuteRule.Mode.init)
        let entry = try await currentRecord().rooms[roomId]
        let action = LowPriorityMuteRule.action(isLowPriority: isLowPriority, userDefinedMode: mode, entry: entry)
        switch action {
        case .none:
            return
        case let .mute(previous):
            try await writeRecord { $0.rooms[roomId] = LowPriorityMuteRecord.Entry(previousMode: previous) }
            try await settings.setRoomNotificationMode(roomId: roomId, mode: .mute)
        case let .restore(previous):
            try await restore(previous, room: room, settings: settings)
            try await writeRecord { $0.rooms[roomId] = nil }
        case .forget:
            try await writeRecord { $0.rooms[roomId] = nil }
        }
        Logger.notification.info("low priority mute: \(String(describing: action), privacy: .public) for \(roomId, privacy: .public)")
    }

    private func restore(
        _ previous: LowPriorityMuteRecord.PreviousMode,
        room: MatrixRustSDK.Room,
        settings: NotificationSettings
    ) async throws {
        let roomId = room.id()
        switch previous {
        case .all:
            try await settings.setRoomNotificationMode(roomId: roomId, mode: .allMessages)
        case .mentions:
            try await settings.setRoomNotificationMode(roomId: roomId, mode: .mentionsAndKeywordsOnly)
        case .default:
            let info = try await room.roomInfo()
            try await settings.unmuteRoom(
                roomId: roomId,
                isEncrypted: room.isEncrypted(),
                isOneToOne: info.activeMembersCount == 2
            )
        }
    }

    // MARK: Record

    /// The newest record: the last write while its echo is pending, else
    /// the local store. A missing or unreadable event is an empty record.
    ///
    /// The echo ends the pending write, so a later change of the other device
    /// is not hidden behind it.
    private func currentRecord() async throws -> LowPriorityMuteRecord {
        do {
            let stored = try await LowPriorityMuteRecord.read(client.accountData(eventType: LowPriorityMuteRecord.eventType))
            if echoGate.accept(stored) { return stored }
            return echoGate.pendingDocument() ?? stored
        } catch {
            if let pending = echoGate.pendingDocument() { return pending }
            throw error
        }
    }

    /// Read-modify-write of the record. Runs inside a job. A change that
    /// leaves the record as it was writes nothing.
    private func writeRecord(_ change: (inout LowPriorityMuteRecord) -> Void) async throws {
        let base = try await currentRecord()
        var updated = base
        change(&updated)
        guard updated != base else { return }
        guard canWrite() else { throw SyncDoesNotRun() }
        try await client.setAccountData(eventType: LowPriorityMuteRecord.eventType, content: updated.jsonString())
        echoGate.didWrite(updated)
    }

    // MARK: Queue

    /// Runs `job` after every earlier job. The job returns the rooms that
    /// failed. `roomIds` are the result when the sign-out came first.
    @discardableResult
    private func enqueue(
        roomIds: [String] = [],
        _ job: @escaping @MainActor (LowPriorityMuteController) async -> [String]
    ) -> Task<[String], Never> {
        let previous = queue
        let task = Task { [weak self] in
            _ = await previous?.value
            guard let self else { return roomIds }
            return await job(self)
        }
        queue = task
        return task
    }
}

extension LowPriorityMuteRule.Mode {
    init(_ mode: RoomNotificationMode) {
        switch mode {
        case .allMessages: self = .allMessages
        case .mentionsAndKeywordsOnly: self = .mentionsAndKeywordsOnly
        case .mute: self = .mute
        }
    }
}
