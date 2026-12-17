import Foundation
import MatrixRustSDK
import Models
import Observation
import OSLog

/// The account's inbox states (MATRIX-206 Archive, MATRIX-207 Snooze and
/// Remind me later), kept in global account data under
/// `InboxStateDocument.eventType`.
///
/// The same design as `MergedChatsModel` (MATRIX-140): the SDK has no change
/// listener for a custom account data type, so `MatrixClient` re-reads the
/// local store when sync starts, when a window becomes active, and when the
/// room list reports `running`, which it does again for each sync response.
/// Writes are read-modify-write, one at a time, and start from `stored`.
///
/// MATRIX-306: each kind of device writes its own event, and the model shows
/// the merge of all of them (`InboxStateReplicas`). The store returns a write
/// only after its sync echo, so the replicas keep the write until then.
///
/// The model also applies the activity rule
/// (`InboxStateDocument.applyActivity(_:in:merges:)`): a message from
/// another person moves an archived chat back to the Inbox. It reads each
/// room's latest event through the SDK (`Room.latestEvent()`) when the
/// room's unread state changes in `UnreadChatsTracker`, and for every room
/// with a state after each re-read of the store.
///
/// MATRIX-306: on the iPhone and the iPad, `document` is not `stored`. A chat
/// returns on the screen at once (`InboxStateDocument.shown(messages:at:)`),
/// also when the write of the activity rule fails, and a change of the user
/// shows before the server has it. The end of a snooze and a due reminder only
/// show there: the Mac writes them, because it also notifies.
@MainActor @Observable
public final class InboxStateModel {
    /// The inbox states to show. Empty until the first read, and when the
    /// stored event cannot be read.
    public private(set) var document = InboxStateDocument()

    /// The merged states of all devices.
    private(set) var stored = InboxStateDocument()

    /// Set when a stored event could not be read or came from a newer schema:
    /// every write is refused.
    public private(set) var problem: DeviceEventProblem?

    private typealias Change = (inout InboxStateDocument) -> Void

    @ObservationIgnored private let client: ClientProtocol
    @ObservationIgnored private let mergedChats: @MainActor () -> MergedChatDocument
    @ObservationIgnored let device: DeviceKind
    /// Whether the store can be the start of a write.
    @ObservationIgnored private let waitForFirstSync: @MainActor () async -> Bool
    @ObservationIgnored private var replicas: InboxStateReplicas
    /// The last read. Most reads return the same events.
    @ObservationIgnored private var lastRead: AccountDataRead?
    @ObservationIgnored private var startedReads = 0
    /// The start number of the read in `lastRead`.
    @ObservationIgnored private var newestRead = 0
    @ObservationIgnored private var writeQueue: Task<Bool, Never>?
    /// The changes of the user that the server does not have yet, in order.
    /// Empty on the Mac.
    @ObservationIgnored private var pending: [(number: Int, change: Change?)] = []
    @ObservationIgnored private var pendingCount = 0

    /// The newest message from another person in each room with a state. It
    /// stays when the user answers it, so a write that failed is tried again
    /// and the chat stays on the screen.
    @ObservationIgnored private var messages: [String: InboxActivity] = [:]
    /// The unread state of each room with an inbox state when the activity
    /// rule last looked at it.
    @ObservationIgnored private var seenStates: [String: UnreadChatState] = [:]
    @ObservationIgnored private weak var tracker: UnreadChatsTracker?
    @ObservationIgnored private var watchGeneration = 0

    // MATRIX-207: the due timer, in `InboxStateModel+Due.swift`.
    @ObservationIgnored var dueTimer: Task<Void, Never>?
    /// The time that the timer of the iPhone and the iPad waits for.
    @ObservationIgnored var shownDueDate: Date?
    /// The clock of the due timers and the shown states. A test sets its own.
    @ObservationIgnored var shownTime: @MainActor () -> Date = { .now }
    @ObservationIgnored var dueGeneration = 0
    /// How new the states are, for a timer that fires late (MATRIX-313).
    @ObservationIgnored var syncedThrough = SyncedThrough()
    @ObservationIgnored var dueNotify: (@MainActor (_ title: String, _ body: String, _ roomId: String) -> Void)?
    @ObservationIgnored var wakeObserver: (any NSObjectProtocol)?

    /// - Parameters:
    ///   - client: the SDK client.
    ///   - mergedChats: the account's merged chats, so an action on one
    ///     member applies to the whole merged chat.
    ///   - device: whose event this model writes.
    ///   - waitForFirstSync: false when the store is not current
    ///     (`MatrixClient.waitForFirstSync(timeout:)`). The write then fails.
    init(
        client: ClientProtocol,
        device: DeviceKind = .current,
        waitForFirstSync: @escaping @MainActor () async -> Bool = { true },
        mergedChats: @escaping @MainActor () -> MergedChatDocument
    ) {
        self.client = client
        self.device = device
        self.waitForFirstSync = waitForFirstSync
        replicas = InboxStateReplicas(device: device)
        self.mergedChats = mergedChats
    }

    /// The SDK client, for the due-time actions.
    var sdkClient: ClientProtocol {
        client
    }

    /// The account's merged chats now.
    var merges: MergedChatDocument {
        mergedChats()
    }

    // MARK: Reading

    /// Re-reads the inbox states from the SDK's local store, then applies
    /// the activity rule to every room with a state.
    public func refresh() async {
        guard await read() else { return }
        await checkActivity()
    }

    /// Re-reads the inbox states from the SDK's local store. It waits for no
    /// server request (MATRIX-304).
    ///
    /// - Returns: false when the read failed.
    @discardableResult
    func read() async -> Bool {
        startedReads += 1
        let number = startedReads
        let read: AccountDataRead
        do {
            read = try await client.accountData(
                eventTypes: DeviceKind.allCases.map(InboxStateDocument.eventType(of:)),
                last: lastRead?.events
            )
        } catch {
            Logger.inbox.error("failed to read inbox states: \(String(describing: error), privacy: .public)")
            return false
        }
        // Reads can overlap. One that started before the newest one can hold
        // older events.
        guard number > newestRead else { return true }
        newestRead = number
        if read != lastRead {
            lastRead = read
            var results: [DeviceKind: InboxStateReadResult] = [:]
            for kind in DeviceKind.allCases {
                let result = InboxStateDocument.read(read.events[InboxStateDocument.eventType(of: kind)])
                log(result, of: kind)
                results[kind] = result
            }
            replicas.read(results, isOneState: read.isOneState)
        }
        publish()
        return true
    }

    /// Applies the activity rule to every room with a state. It can write to
    /// the server, after the writes that wait before it.
    func checkActivity() async {
        await checkActivity(roomIds: Array(stored.rooms.keys))
    }

    private func log(_ result: InboxStateReadResult, of kind: DeviceKind) {
        let name = kind.rawValue
        if case let .unreadable(raw, reason) = result {
            Logger.inbox.error(
                """
                inbox states of \(name, privacy: .public) are unreadable; writes are off. \
                reason=\(reason, privacy: .public) raw=\(raw, privacy: .private)
                """
            )
        } else if case let .parsed(stored) = result, !stored.isWritable {
            Logger.inbox.error(
                "inbox states of \(name, privacy: .public) have version \(stored.version, privacy: .public); writes are off"
            )
        }
    }

    /// Shows the states.
    func publish() {
        if replicas.document != stored {
            stored = replicas.document
            messages = messages.filter { stored.rooms[$0.key] != nil }
        }
        if replicas.problem != problem {
            problem = replicas.problem
        }
        let shown = device == .mac ? stored : expected.shown(messages: messages, at: shownTime())
        if shown != document {
            document = shown
        }
        armShownTimer()
    }

    /// The stored states with the changes of the user that wait for the
    /// server.
    var expected: InboxStateDocument {
        pending.reduce(into: stored) { $1.change?(&$0) }
    }

    // MARK: Derived state

    /// The list `roomId` shows in. A merged chat is one chat.
    public func placement(of roomId: String) -> InboxPlacement {
        document.placement(of: roomId, merges: mergedChats())
    }

    /// The rooms that show in `placement` (empty for the Inbox).
    public func roomIds(in placement: InboxPlacement) -> Set<String> {
        document.roomIds(in: placement, merges: mergedChats())
    }

    /// The archived and snoozed rooms: the Inbox, the rail filters, and the
    /// badges leave them out.
    public var hiddenRoomIds: Set<String> {
        document.hiddenRoomIds(merges: mergedChats())
    }

    // MARK: Activity rule

    /// Watches the tracker's unread states. When a room with an inbox state
    /// changes, its latest event is read and the activity rule applied.
    public func startWatching(_ tracker: UnreadChatsTracker) {
        self.tracker = tracker
        seenStates = [:]
        watch()
    }

    private func watch() {
        guard let tracker else { return }
        watchGeneration += 1
        let generation = watchGeneration
        let (chats, watched) = withObservationTracking {
            (tracker.chats, Set(stored.rooms.keys))
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self, generation == self.watchGeneration else { return }
                self.watch()
            }
        }
        var changed: [String] = []
        for roomId in watched {
            guard let state = chats[roomId], state != seenStates[roomId] else { continue }
            seenStates[roomId] = state
            changed.append(roomId)
        }
        seenStates = seenStates.filter { watched.contains($0.key) }
        guard !changed.isEmpty else { return }
        Task { [weak self] in
            await self?.checkActivity(roomIds: changed)
        }
    }

    /// Reads the latest event of each room with a state and applies the
    /// activity rule. Writes only when a rule fires, and tries again a write
    /// that failed before.
    public func checkActivity(roomIds: [String]) async {
        for roomId in roomIds where stored.rooms[roomId] != nil {
            guard let activity = await activity(of: roomId), !activity.isOwn else { continue }
            if let known = messages[roomId], known.timestamp >= activity.timestamp { continue }
            messages[roomId] = activity
        }
        publish()
        guard problem == nil else { return }

        let merges = mergedChats()
        var preview = stored
        var found: [(roomId: String, activity: InboxActivity)] = []
        for roomId in roomIds {
            guard let activity = messages[roomId] else { continue }
            if preview.applyActivity(activity, in: roomId, merges: merges) {
                found.append((roomId, activity))
            }
        }
        guard !found.isEmpty else { return }
        Logger.inbox.info("activity changed the inbox state of \(found.count, privacy: .public) chat(s)")
        _ = await mutate(kind: .automatic) { document in
            for (roomId, activity) in found {
                document.applyActivity(activity, in: roomId, merges: merges)
            }
        }.value
    }

    /// The latest event of `roomId`, or nil when the client does not know
    /// the room or the room has none.
    func activity(of roomId: String) async -> InboxActivity? {
        let room: MatrixRustSDK.Room?
        do {
            room = try client.getRoom(roomId: roomId)
        } catch {
            Logger.inbox.error("failed to get room \(roomId, privacy: .public): \(String(describing: error), privacy: .public)")
            return nil
        }
        return await room?.latestEvent().inboxActivity
    }

    // MARK: Writing

    /// Applies `change` to the newest inbox states and writes this device's
    /// event. Changes run in order, one at a time. A change that leaves the
    /// states as they were writes nothing. The write is refused when a
    /// stored event is unreadable or newer than this build.
    ///
    /// - Returns: the queued write. False: the states did not change.
    @discardableResult
    public func mutate(
        kind: StampedChangeKind = .action,
        _ change: @escaping (inout InboxStateDocument) -> Void
    ) -> Task<Bool, Never> {
        enqueue(kind: kind, seen: nil) { document, _ in change(&document) }
    }

    /// Changes the states of `roomIds` with the time of the newest event that
    /// the device knows in each room. The change has its place in the queue
    /// before the app reads these times, so two actions on one chat keep the
    /// order of the taps.
    private func mutateSeen(
        _ roomIds: [String],
        _ change: @escaping (inout InboxStateDocument, [String: Date]) -> Void
    ) -> Task<Bool, Never> {
        // It starts now and not when the write starts: a message that comes
        // while the write waits is not seen.
        enqueue(kind: .action, seen: Task { await seenTimes(roomIds: roomIds) }, change)
    }

    /// - Parameter seen: the times that the change needs. Nil: none.
    private func enqueue(
        kind: StampedChangeKind,
        seen: Task<[String: Date], Never>?,
        _ change: @escaping (inout InboxStateDocument, [String: Date]) -> Void
    ) -> Task<Bool, Never> {
        let previous = writeQueue
        let now = Date.now
        pendingCount += 1
        let number = pendingCount
        if device != .mac, kind == .action {
            pending.append((number, seen == nil ? { change(&$0, [:]) } : nil))
            publish()
        }
        let task = Task { [weak self] in
            let times = await seen?.value ?? [:]
            if seen != nil, let self, let index = pending.firstIndex(where: { $0.number == number }) {
                pending[index].change = { change(&$0, times) }
                publish()
            }
            _ = await previous?.value
            guard let self else { return false }
            let isDone = await write(kind: kind, now: now) { change(&$0, times) }
            if pending.contains(where: { $0.number == number }) {
                pending.removeAll { $0.number == number }
                publish()
            }
            return isDone
        }
        writeQueue = task
        return task
    }

    /// - Parameter now: the time of the action, and not of the write.
    private func write(kind: StampedChangeKind, now: Date, _ change: (inout InboxStateDocument) -> Void) async -> Bool {
        guard await waitForFirstSync() else {
            Logger.inbox.error("no write of inbox states: sync did not run yet")
            return false
        }
        guard await read() else { return false }
        guard replicas.problem == nil else {
            Logger.inbox.error("refusing to write inbox states: a stored document cannot be written by this build")
            return false
        }
        guard let event = replicas.event(kind: kind, now: now, after: change) else { return true }
        do {
            try await client.setAccountData(eventType: InboxStateDocument.eventType(of: device), content: event.jsonString())
        } catch {
            Logger.inbox.error("failed to write inbox states: \(String(describing: error), privacy: .public)")
            return false
        }
        replicas.didWrite(event)
        publish()
        return true
    }
}

// MARK: Actions

public extension InboxStateModel {
    /// Archives the chats of `roomIds`. A room in a merged chat archives
    /// the whole merged chat.
    ///
    /// - Returns: the queued write. False: the server did not take it, and
    ///   the chats are where they were.
    @discardableResult
    func archive(roomIds: [String]) -> Task<Bool, Never> {
        let now = Date.now
        let ids = InboxStateDocument.chatRoomIds(for: roomIds, merges: mergedChats())
        return mutateSeen(ids) { document, times in
            for (roomId, time) in times {
                document.archive([roomId], at: time)
            }
            document.markPlaced(ids, at: now)
        }
    }

    /// Moves the chats of `roomIds` back to the Inbox.
    @discardableResult
    func unarchive(roomIds: [String]) -> Task<Bool, Never> {
        let ids = InboxStateDocument.chatRoomIds(for: roomIds, merges: mergedChats())
        return mutate { $0.unarchive(ids) }
    }

    /// Snoozes the chats of `roomIds` until `until` (MATRIX-207). An
    /// archived chat leaves the Archived list.
    @discardableResult
    func snooze(roomIds: [String], until: Date) -> Task<Bool, Never> {
        let ids = InboxStateDocument.chatRoomIds(for: roomIds, merges: mergedChats())
        return mutateSeen(ids) { document, times in
            for (roomId, time) in times {
                document.snooze([roomId], until: until, at: time)
            }
        }
    }

    /// Ends the snooze of the chats of `roomIds` now.
    @discardableResult
    func unsnooze(roomIds: [String]) -> Task<Bool, Never> {
        let ids = InboxStateDocument.chatRoomIds(for: roomIds, merges: mergedChats())
        return mutate { $0.unsnooze(ids) }
    }

    /// Sets a reminder on the chats of `roomIds` for `remindAt` (MATRIX-207).
    @discardableResult
    func remind(roomIds: [String], at remindAt: Date) -> Task<Bool, Never> {
        let ids = InboxStateDocument.chatRoomIds(for: roomIds, merges: mergedChats())
        return mutateSeen(ids) { document, times in
            for (roomId, time) in times {
                document.remind([roomId], at: remindAt, setAt: time)
            }
        }
    }

    /// Drops the reminder of the chats of `roomIds`.
    @discardableResult
    func cancelReminder(roomIds: [String]) -> Task<Bool, Never> {
        let ids = InboxStateDocument.chatRoomIds(for: roomIds, merges: mergedChats())
        return mutate { $0.cancelReminder(ids) }
    }

    /// The snooze end of the chat that holds `roomId`, if it is snoozed.
    func snoozedUntil(of roomId: String) -> Date? {
        document.snoozedUntil(of: roomId, merges: mergedChats())
    }

    /// The ⌘K mark of the chat that holds `roomId`: "Archived", "Snoozed
    /// until …", or nil in the Inbox (`InboxStateDocument.searchMark`).
    func searchMark(of roomId: String, now: Date = .now) -> String? {
        document.searchMark(of: roomId, merges: mergedChats(), now: now)
    }

    /// The reminder time of the chat that holds `roomId`, if it has one.
    func remindAt(of roomId: String) -> Date? {
        document.remindAt(of: roomId, merges: mergedChats())
    }

    /// The time that an action stores for each room
    /// (`InboxStateDocument.seenTime(latestActivity:now:)`). Each room has
    /// its own: the newest message of one chat says nothing about what the
    /// user saw in another one.
    private func seenTimes(roomIds: [String]) async -> [String: Date] {
        let now = Date.now
        var times: [String: Date] = [:]
        for roomId in roomIds {
            // The newest message can be gone from the room (a redaction), and
            // it must not end the new archive.
            let latest = await [activity(of: roomId)?.timestamp, messages[roomId]?.timestamp].compactMap(\.self).max()
            times[roomId] = InboxStateDocument.seenTime(latestActivity: latest, now: now)
        }
        return times
    }
}

extension MatrixRustSDK.LatestEventValue {
    /// The latest event as the inbox rules read it. A local echo is the
    /// account's own event; an invite comes from another person.
    var inboxActivity: InboxActivity? {
        switch self {
        case .none:
            nil
        case let .remote(timestamp: timestamp, sender: _, isOwn: isOwn, profile: _, content: _):
            InboxActivity(timestamp: Self.date(timestamp), isOwn: isOwn)
        case let .remoteInvite(timestamp: timestamp, inviter: _, inviterProfile: _):
            InboxActivity(timestamp: Self.date(timestamp), isOwn: false)
        case let .local(timestamp: timestamp, sender: _, profile: _, content: _, state: _):
            InboxActivity(timestamp: Self.date(timestamp), isOwn: true)
        }
    }
}
