import Foundation
import MatrixRustSDK
import OSLog

/// Brings an archived or snoozed chat back when something follows the new
/// message while the app has no sync (MATRIX-314).
///
/// The room list asks the server for the newest event of each room only. When
/// a reaction or a name change follows the new message, the SDK does not get
/// the message, so `Room.latestEvent()` does not change and the activity rule
/// of `InboxStateModel` sees nothing. `RoomListService.setRoomSubscriptions`
/// makes the server send the last 20 events of a room.
///
/// - `begin()` runs before each sync start. The first request of a start does
///   not wait on the server, so its answer has the events. A room that is set
///   while sync runs gets them at the next event of the account, or after the
///   30 seconds of the poll.
/// - The SDK sends each subscription in each request. So the rooms are
///   removed when the room list is `running`.
/// - Then the next rooms follow, until each room was asked for one time: the
///   rooms after the first ones, and the ones that another device archived
///   while this app was closed. Their states come with the first answer.
///
/// This is the only user of the room subscriptions: a set replaces all of
/// them.
@MainActor
final class InboxCatchUp {
    /// The rooms of the first request. They delay the first answer, also for
    /// the chats of the Inbox. When each room gets 20 events, the delay is 0.3
    /// to 0.6 seconds on a free Mac, and 1 to 2 seconds on a busy one. At
    /// 30 KB/s it is 11 seconds. It grows with the number of rooms.
    static let firstCount = 50

    /// The rooms of each later request. The user reads chats then, so the delay
    /// must be small: 20 rooms with 20 events each took 0.1 to 0.2 seconds.
    static let laterCount = 25

    private let inbox: InboxStateModel
    private let service: RoomListService
    private let pause: Duration

    /// The rooms of this start that the server was asked for.
    private var asked: Set<String> = []
    /// Whether the rooms are set and the next `running` is their answer.
    private(set) var waitsForAnswer = false
    /// Whether the next `running` can be from before the last `begin()`.
    private var nextRunningCanBeOld = false
    private var state: RoomListServiceState?
    private var starts = 0
    private var lastWrite: Task<Void, Never>?

    /// - Parameter pause: the time between an answer and the next rooms. The
    ///   SDK finds the latest events and the inbox states of the answer in it.
    init(inbox: InboxStateModel, service: RoomListService, pause: Duration = .seconds(1)) {
        self.inbox = inbox
        self.service = service
        self.pause = pause
    }

    /// Asks for the first rooms. Call it before each start of sync, and when
    /// the SDK waits for the network: it then starts sync again by itself.
    /// The SDK also goes there when the server does not know the sync position
    /// (`M_UNKNOWN_POS`), and it removes all subscriptions then.
    ///
    /// It makes no request and reads no store.
    func begin() async {
        starts += 1
        asked = []
        waitsForAnswer = false
        nextRunningCanBeOld = state == .running
        await ask(for: nextRooms(Self.firstCount))
    }

    /// Notes a state of the room list. The SDK sends `running` after the
    /// second answer of a start, and again after each later one.
    func note(_ state: RoomListServiceState) {
        self.state = state
        let isOld = nextRunningCanBeOld
        nextRunningCanBeOld = false
        guard state == .running, !isOld, waitsForAnswer else { return }
        waitsForAnswer = false
        let start = starts
        Task { [weak self] in await self?.goOn(with: start) }
    }

    /// Removes the rooms that have their answer, and asks for the next ones.
    private func goOn(with start: Int) async {
        guard start == starts else { return }
        await subscribe(to: [])

        try? await Task.sleep(for: pause)
        guard start == starts, state == .running else { return }
        // The answer can have a message that changes no unread state, and
        // states from other devices.
        await inbox.refresh()
        guard start == starts, state == .running else { return }
        let next = nextRooms(Self.laterCount)
        guard !next.isEmpty else { return }
        await ask(for: next)
    }

    /// From the stored states: a chat that only shows in the Inbox still needs
    /// its write.
    private func nextRooms(_ count: Int) -> [String] {
        Array(inbox.expected.hiddenRoomIdsByTime.lazy.filter { !self.asked.contains($0) }.prefix(count))
    }

    private func ask(for roomIds: [String]) async {
        let start = starts
        asked.formUnion(roomIds)
        Logger.inbox.info("catch-up: asks for the events of \(roomIds.count, privacy: .public) hidden room(s)")
        await subscribe(to: roomIds)
        // Not before: a `running` that comes during the set is not the answer.
        guard start == starts else { return }
        waitsForAnswer = true
    }

    /// Sets the rooms, after the sets before it.
    private func subscribe(to roomIds: [String]) async {
        let previous = lastWrite
        let task = Task { [service] in
            await previous?.value
            do {
                try await service.setRoomSubscriptions(roomIds: roomIds)
            } catch {
                Logger.inbox.error("catch-up: failed to set the rooms: \(String(describing: error), privacy: .public)")
            }
        }
        lastWrite = task
        await task.value
    }
}
