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
/// another client can set or remove the tag. MATRIX-305: Favorite on iOS
/// takes a chat out of Low Priority and removes its entry. MATRIX-306: each
/// kind of device writes its own event, and the record is the merge of all
/// of them (`LowPriorityMuteReplicas`).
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
    private let device: DeviceKind
    /// Whether the store has the newest mode and record
    /// (`MatrixClient.waitForCurrentStore(timeout:)`).
    private let waitForCurrentStore: @MainActor () async -> Bool
    /// Waits for a change of the other device to come with sync.
    private let waitForSync: @MainActor () async -> Void
    /// The records of all devices, with this device's last write until the
    /// local store returns it.
    private var replicas: LowPriorityMuteReplicas
    /// The events of the last read.
    private var lastRead: [String: String]?
    /// Why this build cannot change the record, when a stored event could not
    /// be read or came from a newer schema.
    private var problem: DeviceEventProblem?
    private var queue: Task<[String], Never>?
    private weak var tracker: UnreadChatsTracker?
    private var watchGeneration = 0
    /// The tag and mute of each room when the reconcile last looked at it.
    private var seen: [String: SeenState] = [:]
    private var didReconcileAll = false

    init(
        client: ClientProtocol,
        device: DeviceKind = .current,
        waitForCurrentStore: @escaping @MainActor () async -> Bool = { true },
        waitForSync: @escaping @MainActor () async -> Void = { try? await Task.sleep(for: .milliseconds(500)) }
    ) {
        self.client = client
        self.device = device
        self.waitForSync = waitForSync
        self.waitForCurrentStore = waitForCurrentStore
        replicas = LowPriorityMuteReplicas(device: device)
    }

    /// The reason for the user when the last read of the record found an event
    /// that this build cannot change (MATRIX-306).
    public var refusalReason: String? {
        problem?.reason(on: device)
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

    /// Removes the entry of a room that the user mutes by hand. The mute is
    /// then the user's own, and neither the reconcile nor a later Favorite
    /// ends it. An entry can be there when the room left Low Priority and no
    /// Mac ran since then. Not for a room in Low Priority.
    ///
    /// - Returns: The queued job. False: the entry is still there, so the
    ///   mute must not be set.
    func forgetEntry(roomId: String) -> Task<Bool, Never> {
        let job = enqueue(roomIds: [roomId]) { controller in
            // With an unreadable event no device ends a mute, so the mute of
            // the user is safe.
            guard await (try? controller.currentRecord()) != nil else { return [] }
            do {
                try await controller.setEntry(nil, roomId: roomId)
                return []
            } catch {
                Logger.notification.error(
                    "low priority mute: entry of \(roomId, privacy: .public) not removed: \(String(describing: error), privacy: .public)"
                )
                return [roomId]
            }
        }
        return Task { await job.value.isEmpty }
    }

    /// False when a step failed.
    private func applyLowPriority(_ isLowPriority: Bool, roomId: String) async -> Bool {
        do {
            guard let room = try client.getRoom(roomId: roomId) else { return true }
            guard await waitForCurrentStore() else { throw SyncDoesNotRun() }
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
    /// catch-up after launch, and once more after a check that had no sync.
    /// Other calls (the room list reaches `running` again for each sync) and
    /// calls before `startReconciling(_:)` do nothing.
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
        guard !candidates.isEmpty else { return }
        // MATRIX-306: while sync does not run the store can be old. The room
        // can have left Low Priority, and the user can have muted it since
        // then. `reconcileAll()` checks the rooms again when sync runs.
        guard await waitForCurrentStore() else {
            didReconcileAll = false
            return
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
            try await setEntry(previous, roomId: roomId)
            try await settings.setRoomNotificationMode(roomId: roomId, mode: .mute)
        case let .restore(previous):
            try await restore(previous, room: room, settings: settings)
            try await setEntry(nil, roomId: roomId)
        case .forget:
            try await setEntry(nil, roomId: roomId)
        }
        Logger.notification.info("low priority mute: \(String(describing: action), privacy: .public) for \(roomId, privacy: .public)")
    }

    /// Gives the room its earlier mode back.
    ///
    /// MATRIX-306: the phone's Favorite and the Mac's reconcile can do this
    /// at the same time. The second one then fails, because the server has no
    /// mute rule to remove. So after a failure this looks at the mode again,
    /// when sync had time to bring the change of the other device.
    private func restore(
        _ previous: LowPriorityMuteRecord.PreviousMode,
        room: MatrixRustSDK.Room,
        settings: NotificationSettings
    ) async throws {
        do {
            try await setMode(previous, room: room, settings: settings)
        } catch {
            for _ in 0 ..< 3 {
                await waitForSync()
                let mode = try await settings.getUserDefinedRoomNotificationMode(roomId: room.id())
                if mode != .mute { return }
            }
            throw error
        }
    }

    private func setMode(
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

    /// The newest record. Throws when an event is unreadable: an empty
    /// record would make a mute of Low Priority look like the user's own.
    private func currentRecord() async throws -> LowPriorityMuteRecord {
        let read = try await client.accountData(
            eventTypes: DeviceKind.allCases.map(LowPriorityMuteEvent.eventType(of:)) + [LowPriorityMuteRecord.eventType],
            last: lastRead
        )
        lastRead = read.events
        var events: [DeviceKind: String] = [:]
        for kind in DeviceKind.allCases {
            events[kind] = read.events[LowPriorityMuteEvent.eventType(of: kind)]
        }
        do throws(DeviceEventProblem) {
            try replicas.read(events, old: read.events[LowPriorityMuteRecord.eventType], isOneState: read.isOneState)
            problem = nil
        } catch {
            problem = error
            throw error
        }
        return replicas.record
    }

    /// Sets or removes the entry of one room in this device's event. Runs
    /// inside a job. A change that leaves the record as it was writes nothing.
    private func setEntry(_ previousMode: LowPriorityMuteRecord.PreviousMode?, roomId: String) async throws {
        guard try await currentRecord().rooms[roomId]?.previousMode != previousMode else { return }
        guard await waitForCurrentStore() else { throw SyncDoesNotRun() }
        _ = try await currentRecord()
        guard let event = replicas.event(settingPreviousMode: previousMode, of: roomId, now: .now) else { return }
        try await client.setAccountData(eventType: LowPriorityMuteEvent.eventType(of: device), content: event.jsonString())
        replicas.didWrite(event)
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
